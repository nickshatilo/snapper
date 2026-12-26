import AppKit
import UniformTypeIdentifiers

/// What dragging a capture out offers: one item that is a file first, for
/// Finder, browsers, chats and Terminal, and also a picture, for apps that only
/// take those. Pictures, and a file in another format than PNG, are only made
/// for an app that asks.
///
/// A capture without a file gets a temporary one with the name and format a
/// save would give it. Apps can read a dropped file long after the drop, when a
/// form is sent for example, so it stays until `expire()`. Main thread only.
final class CaptureDrag: NSObject, NSPasteboardItemDataProvider {
    /// Emptied when Snapper starts and quits, in case it couldn't at the end.
    static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "Snapper").drags", isDirectory: true)

    let recordID: UUID
    let format: ImageFormat
    /// Whether an app took it, which may still need the file.
    var wasDropped: Bool { timer != nil }
    var isExpired: Bool { capture == nil }
    /// Nil once expired, so a late request can't bring anything back.
    private var capture: QuickAccessCapture?
    /// The capture as it is by now: it may have been saved during the drag.
    private let latest: () -> QuickAccessCapture?
    private let quality: Double
    private let temporaryFolder: URL
    private var writing: (done: DispatchGroup, file: URL)?
    private var timer: Timer?

    init(
        _ capture: QuickAccessCapture, format: ImageFormat, quality: Double,
        folder: URL = CaptureDrag.folder, latest: @escaping () -> QuickAccessCapture?
    ) {
        self.capture = capture
        recordID = capture.recordID
        self.format = format
        self.quality = quality
        self.latest = latest
        temporaryFolder = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// Nil when there is nothing left to drag, e.g. its file was deleted.
    func pasteboardItem() -> NSPasteboardItem? {
        guard let capture = current, capture.ownFile != nil || capture.inMemoryImage != nil else { return nil }
        let item = NSPasteboardItem()
        // Known without any encoding, so written at once.
        if let file = capture.ownFile ?? (canCloneCopy(of: capture) ? temporaryFile() : nil) {
            item.setString(file.absoluteString, forType: .fileURL)
            item.setDataProvider(self, forTypes: [.png, .tiff])
        } else {
            item.setDataProvider(self, forTypes: [.fileURL, .png, .tiff])
        }
        return item
    }

    /// Starts on the file before anyone asks, without waiting for it.
    func startWriting() {
        guard writing == nil, let capture = current else { return }
        let file = temporaryFolder.appendingPathComponent(QuickAccessCapture.saveName(for: capture.timestamp))
            .appendingPathExtension(format.fileExtension)
        let copy = canCloneCopy(of: capture) ? capture.copy?.url : nil
        let done = DispatchGroup()
        writing = (done, file)
        DispatchQueue.global(qos: .userInitiated).async(group: done) { [format, quality, temporaryFolder] in
            try? FileManager.default.createDirectory(
                at: temporaryFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            if let copy, (try? FileManager.default.copyItem(at: copy, to: file)) != nil { return }
            guard let image = capture.inMemoryImage else { return }
            _ = ImageUtils.save(image, to: file, format: format, jpegQuality: quality, scale: capture.scale)
        }
    }

    func expire(after seconds: TimeInterval) {
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.expire() }
    }

    /// Deletes the temporary file and lets go of the picture, which the drag
    /// pasteboard would otherwise keep until the next drag.
    func expire() {
        timer?.invalidate()
        capture = nil
        guard let writing else { return }
        self.writing = nil
        writing.done.notify(queue: .global(qos: .utility)) { [temporaryFolder] in
            try? FileManager.default.removeItem(at: temporaryFolder)
        }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard let capture = current else { return }
        switch type {
        case .fileURL:
            guard let file = capture.ownFile ?? temporaryFile() else { return }
            item.setString(file.absoluteString, forType: type)
        case .png, .tiff:
            let format = type == .png ? ImageFormat.png : .tiff
            if let file = capture.ownFile, ImageFormat(pathExtension: file.pathExtension) == format,
               let data = try? Data(contentsOf: file) {
                item.setData(data, forType: type)
            } else if let image = capture.resolvedImage(),
                      let data = ImageUtils.encodedData(image, format: format, scale: capture.scale) {
                item.setData(data, forType: type)
            }
        default: break
        }
    }

    private var current: QuickAccessCapture? { capture == nil ? nil : latest() ?? capture }

    private func canCloneCopy(of capture: QuickAccessCapture) -> Bool {
        format == .png && capture.copy?.isIntact == true
    }

    /// The app that was dropped on is waiting for this, so it has to be too.
    private func temporaryFile() -> URL? {
        startWriting()
        guard let writing else { return nil }
        writing.done.wait()
        guard FileManager.default.fileExists(atPath: writing.file.path) else {
            // The disk may have room the next time.
            self.writing = nil
            return nil
        }
        return writing.file
    }
}

private extension QuickAccessCapture {
    /// Its file, unless another one has taken its place while the capture is
    /// still in memory.
    var ownFile: URL? {
        guard let file, file.isIntact || (inMemoryImage == nil && FileManager.default.fileExists(atPath: file.url.path)) else { return nil }
        return file.url
    }
}
