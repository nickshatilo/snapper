import AppKit
import QuartzCore
import SwiftUI

@Observable
final class QuickAccessManager {
    var captures: [QuickAccessCapture] = []
    var screen: NSScreen? { panel?.screen }
    private var panel: QuickAccessPanel?
    private let appState: AppState
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []
    private let thumbnailWidth: CGFloat = 240
    private let thumbnailMaxHeight: CGFloat = 170
    private let thumbnailHorizontalInset: CGFloat = 8
    private let thumbnailVerticalInset: CGFloat = 4
    private let panelMaxHeight: CGFloat = 560
    private let panelMinHeight: CGFloat = 120
    private let maxCaptures = 20

    init(appState: AppState) {
        self.appState = appState
        observeCaptures()
        observeLayoutChanges()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func observeCaptures() {
        let token = NotificationCenter.default.addObserver(
            forName: .captureCompleted,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.object as? CaptureCompletedInfo else { return }
            self?.addCapture(info)
        }
        observerTokens.append(token)
    }

    private func observeLayoutChanges() {
        let cornerToken = NotificationCenter.default.addObserver(
            forName: .overlayCornerChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updatePanelLayout(animated: true)
        }
        observerTokens.append(cornerToken)

        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updatePanelLayout(animated: true)
        }
        observerTokens.append(screenToken)
    }

    func addCapture(_ info: CaptureCompletedInfo) {
        let thumbnail = info.thumbnail ?? info.result.image
        let capture = QuickAccessCapture(
            id: UUID(),
            recordID: info.recordID,
            inMemoryImage: info.savedURL == nil ? info.result.image : nil,
            thumbnail: thumbnail,
            mode: info.result.mode,
            timestamp: info.result.timestamp,
            savedURL: info.savedURL,
            width: info.result.width,
            height: info.result.height,
            fileSize: info.fileSize,
            scale: info.result.scale,
            originalFile: info.savedURL.flatMap(CaptureFileVersion.init)
        )
        captures.insert(capture, at: 0)
        if captures.count > maxCaptures {
            captures.removeLast(captures.count - maxCaptures)
        }
        showPanel()
    }

    func removeCapture(_ id: UUID) {
        captures.first { $0.id == id }?.invalidateCachedImage()
        captures.removeAll { $0.id == id }
        if captures.isEmpty {
            hidePanel()
        } else {
            updatePanelLayout(animated: true)
        }
    }

    func openInEditor(_ capture: QuickAccessCapture) {
        guard let image = capture.resolvedImage() else {
            PasteboardHelper.showStatus("Couldn’t open screenshot", systemImage: "exclamationmark.triangle", on: screen)
            return
        }
        NotificationCenter.default.post(name: .openEditor, object: ImageWrapper(image, scale: capture.scale))
        // An unchanged editor closes without a save prompt. For unsaved
        // captures the overlay may be the only way to recover the original.
        if capture.savedURL != nil { removeCapture(capture.id) }
    }

    /// Records that a capture which had no file has been written to `url`, so
    /// the overlay's file actions (reveal, drag, delete) now apply to it.
    func markSaved(id: UUID, url: URL, fileSize: Int) {
        guard let index = captures.firstIndex(where: { $0.id == id }) else { return }
        captures[index] = captures[index].saved(to: url, fileSize: fileSize)
    }

    private func showPanel() {
        if panel == nil {
            let panel = QuickAccessPanel(
                contentRect: NSRect(x: 0, y: 0, width: thumbnailWidth, height: panelMinHeight),
                styleMask: [],
                backing: .buffered,
                defer: true
            )

            let contentView = QuickAccessOverlayView(manager: self, thumbnailWidth: thumbnailWidth)
            let hostingView = NSHostingView(rootView: contentView)
            panel.contentView = hostingView
            self.panel = panel
        }

        let shouldAnimate = panel?.isVisible == true
        updatePanelLayout(animated: shouldAnimate)
        panel?.orderFront(nil)
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func updatePanelLayout(animated: Bool) {
        guard let panel else { return }
        let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let margin: CGFloat = 16
        let screenFrame = screen.visibleFrame
        let targetSize = NSSize(width: thumbnailWidth, height: targetPanelHeight())

        let origin: NSPoint
        switch appState.overlayCorner {
        case .topLeft:
            origin = NSPoint(
                x: screenFrame.minX + margin,
                y: screenFrame.maxY - targetSize.height - margin
            )
        case .topRight:
            origin = NSPoint(
                x: screenFrame.maxX - targetSize.width - margin,
                y: screenFrame.maxY - targetSize.height - margin
            )
        case .bottomLeft:
            origin = NSPoint(
                x: screenFrame.minX + margin,
                y: screenFrame.minY + margin
            )
        case .bottomRight:
            origin = NSPoint(
                x: screenFrame.maxX - targetSize.width - margin,
                y: screenFrame.minY + margin
            )
        }

        let targetFrame = NSRect(origin: origin, size: targetSize)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func targetPanelHeight() -> CGFloat {
        let spacing: CGFloat = 8
        let padding: CGFloat = 16
        let captureHeights = captures.reduce(CGFloat.zero) { partial, capture in
            partial + estimatedThumbnailHeight(for: capture)
        }
        let contentHeight = captureHeights + max(0, CGFloat(captures.count - 1)) * spacing + padding
        return min(panelMaxHeight, max(panelMinHeight, contentHeight))
    }

    private func estimatedThumbnailHeight(for capture: QuickAccessCapture) -> CGFloat {
        let width = max(1, thumbnailWidth - thumbnailHorizontalInset)
        let ratio = CGFloat(capture.height) / max(1, CGFloat(capture.width))
        let rawHeight = width * ratio
        let imageHeight = min(thumbnailMaxHeight, max(56, rawHeight))
        return imageHeight + thumbnailVerticalInset
    }
}

/// The path can be reused while a Quick Access thumbnail is still visible.
/// Include file identity because copies can preserve modification times.
struct CaptureFileVersion: Equatable {
    let device: UInt64
    let inode: UInt64
    let size: UInt64
    let modificationDate: Date

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date else { return nil }
        self.device = device.uint64Value
        self.inode = inode.uint64Value
        self.size = size.uint64Value
        modificationDate = date
    }
}

struct QuickAccessCapture: Identifiable {
    let id: UUID
    let recordID: UUID
    let inMemoryImage: CGImage?
    let thumbnail: CGImage
    let mode: CaptureMode
    let timestamp: Date
    let savedURL: URL?
    let width: Int
    let height: Int
    let fileSize: Int
    let scale: CGFloat
    var originalFile: CaptureFileVersion? = nil

    /// Never trash a newer capture (or another document) at a reused path.
    /// The user can still inspect the file in Finder or dismiss this thumbnail.
    func trashSavedFile() throws {
        guard let savedURL, FileManager.default.fileExists(atPath: savedURL.path) else { return }
        guard let originalFile, CaptureFileVersion(savedURL) == originalFile else {
            throw TrashError.fileChanged
        }
        try FileManager.default.trashItem(at: savedURL, resultingItemURL: nil)
    }

    enum TrashError: Error { case fileChanged }

    /// The same capture, now backed by a file. The in-memory image is kept:
    /// the file may be a lossy copy of it.
    func saved(to url: URL, fileSize: Int) -> QuickAccessCapture {
        QuickAccessCapture(
            id: id,
            recordID: recordID,
            inMemoryImage: inMemoryImage,
            thumbnail: thumbnail,
            mode: mode,
            timestamp: timestamp,
            savedURL: url,
            width: width,
            height: height,
            fileSize: fileSize,
            scale: scale,
            originalFile: CaptureFileVersion(url)
        )
    }

    func resolvedImage() -> CGImage? {
        if let inMemoryImage {
            return inMemoryImage
        }

        guard let savedURL else { return nil }
        let cacheKey = savedURL.path as NSString
        // The file can be deleted, replaced, or its name reused by a later
        // capture; only trust the cache while the file is unchanged.
        guard let version = CaptureFileVersion(savedURL) else {
            Self.loadedImageCache.removeObject(forKey: cacheKey)
            return nil
        }
        if let cached = Self.loadedImageCache.object(forKey: cacheKey),
           cached.version == version {
            return cached.image
        }

        guard let cgImage = ImageUtils.loadImage(at: savedURL)?.image else {
            Self.loadedImageCache.removeObject(forKey: cacheKey)
            return nil
        }
        Self.loadedImageCache.setObject(
            CachedImage(image: cgImage, version: version),
            forKey: cacheKey,
            // The image also keeps its file's bytes in memory.
            cost: cgImage.bytesPerRow * cgImage.height + Int(version.size)
        )
        return cgImage
    }

    /// Drops any cached full-size image for this capture's file.
    func invalidateCachedImage() {
        guard let savedURL else { return }
        Self.loadedImageCache.removeObject(forKey: savedURL.path as NSString)
    }

    private final class CachedImage {
        let image: CGImage
        let version: CaptureFileVersion

        init(image: CGImage, version: CaptureFileVersion) {
            self.image = image
            self.version = version
        }
    }

    private static let loadedImageCache: NSCache<NSString, CachedImage> = {
        let cache = NSCache<NSString, CachedImage>()
        cache.countLimit = 6
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()
}
