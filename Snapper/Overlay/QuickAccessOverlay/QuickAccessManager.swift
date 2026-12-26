import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

@Observable
final class QuickAccessManager {
    var captures: [QuickAccessCapture] = []
    /// Unsaved captures to report while they keep the list over its limit; 0
    /// hides the notice. Stored because working it out checks files on disk.
    private(set) var unsavedNoticeCount = 0
    private(set) var isSavingAll = false
    var screen: NSScreen? { panel?.screen }

    private struct PendingSave {
        /// What the user asked for meanwhile.
        var actions: [(CaptureSavedInfo) -> Void] = []
        /// The capture, if it was dismissed or pinned meanwhile.
        var dismissed: QuickAccessCapture?
    }
    private var panel: QuickAccessPanel?
    private let appState: AppState
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []
    /// Captures whose file is being written, by record. An entry exists
    /// exactly as long as that save runs.
    @ObservationIgnored private var pendingSaves: [UUID: PendingSave] = [:]
    private let thumbnailWidth: CGFloat = 240
    private let thumbnailMaxHeight: CGFloat = 170
    private let thumbnailHorizontalInset: CGFloat = 8
    private let thumbnailVerticalInset: CGFloat = 4
    private let panelMaxHeight: CGFloat = 560
    private let panelMinHeight: CGFloat = 120
    private let maxCaptures = 20
    static let noticeHeight: CGFloat = 64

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

        let savedToken = NotificationCenter.default.addObserver(
            forName: .captureSaved,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.object as? CaptureSavedInfo else { return }
            self?.finishSave(info)
        }
        observerTokens.append(savedToken)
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
            inMemoryImage: info.result.image,
            thumbnail: thumbnail,
            mode: info.result.mode,
            timestamp: info.result.timestamp,
            savedURL: nil,
            width: info.result.width,
            height: info.result.height,
            fileSize: 0,
            scale: info.result.scale,
            isSaving: info.isSaving
        )
        if info.isSaving { pendingSaves[info.recordID] = PendingSave() }
        captures.insert(capture, at: 0)
        trimCaptures()
        showPanel()
    }

    /// The automatic save of a capture ended, with or without a file.
    func finishSave(_ info: CaptureSavedInfo) {
        guard let save = pendingSaves.removeValue(forKey: info.recordID) else { return }
        if let index = captures.firstIndex(where: { $0.recordID == info.recordID }) {
            captures[index] = captures[index].finishingSave(info)
            trimCaptures()
            updatePanelLayout(animated: true)
        } else if let capture = save.dismissed, info.savedURL == nil, info.fileSize == 0 {
            // Neither a file nor a copy in history: this is all there is.
            captures.insert(capture.finishingSave(info), at: 0)
            trimCaptures()
            showPanel()
        }
        for action in save.actions { action(info) }
    }

    /// Runs `action` with the capture as it is once its save has ended, which
    /// is right away unless its file is still being written.
    private func whenSaved(_ capture: QuickAccessCapture, perform action: @escaping (QuickAccessCapture) -> Void) {
        if pendingSaves[capture.recordID] != nil {
            pendingSaves[capture.recordID]?.actions.append { action(capture.finishingSave($0)) }
        } else {
            // The view may still hold the capture as it was before its save ended.
            action(captures.first { $0.id == capture.id } ?? capture)
        }
    }

    /// Drops the oldest captures that are safely on disk while the list is over
    /// its limit. The newest capture and only copies always stay, so the list
    /// can remain over the limit; the notice then asks the user what to do.
    private func trimCaptures() {
        // "Save All" trims once at the end, so the list doesn't shift under it.
        if !isSavingAll {
            for index in captures.indices.dropFirst().reversed()
            where captures.count > maxCaptures && !captures[index].isOnlyCopy && !captures[index].isSaving {
                captures.remove(at: index)
            }
        }
        unsavedNoticeCount = captures.count > maxCaptures ? captures.filter(\.isOnlyCopy).count : 0
    }

    func removeCapture(_ id: UUID) {
        if let capture = captures.first(where: { $0.id == id }) {
            capture.invalidateCachedImage()
            pendingSaves[capture.recordID]?.dismissed = capture
        }
        captures.removeAll { $0.id == id }
        if captures.isEmpty {
            unsavedNoticeCount = 0
            hidePanel()
        } else {
            trimCaptures()
            updatePanelLayout(animated: true)
        }
    }

    func discardOldestUnsaved() {
        guard !isSavingAll, let oldest = captures.last(where: \.isOnlyCopy) else { return }
        removeCapture(oldest.id)
        NotificationCenter.default.post(name: .deleteHistoryRecord, object: oldest.recordID)
    }

    /// How many captures would be gone after quitting: they have no file, and
    /// history has no copy either.
    func capturesOnlyInMemory(besides hasOriginal: (UUID) -> Bool) -> Int {
        captures.filter { $0.savedURL == nil && $0.inMemoryImage != nil && !hasOriginal($0.recordID) }.count
    }

    func openInEditor(_ capture: QuickAccessCapture) {
        guard let image = capture.resolvedImage() else {
            PasteboardHelper.showStatus("Couldn’t open screenshot", systemImage: "exclamationmark.triangle", on: screen)
            return
        }
        NotificationCenter.default.post(name: .openEditor, object: ImageWrapper(image, scale: capture.scale))
        // An unchanged editor closes without a save prompt. For unsaved
        // captures the overlay may be the only way to recover the original.
        whenSaved(capture) { [weak self] capture in
            if capture.savedURL != nil { self?.removeCapture(capture.id) }
        }
    }

    func showInFinder(_ capture: QuickAccessCapture) {
        whenSaved(capture) { capture in
            guard let url = capture.savedURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// Moves the capture's file, if it has one, to the Trash and removes the
    /// capture from the overlay and history. An unsaved capture that Save All
    /// is writing just then leaves nothing, in the Trash or elsewhere.
    func discard(_ capture: QuickAccessCapture) {
        // The thumbnail goes at once; a file still being written follows.
        var toTrash = true
        if pendingSaves[capture.recordID] != nil {
            toTrash = capture.hasFile
            removeCapture(capture.id)
            pendingSaves[capture.recordID]?.dismissed = nil
        }
        whenSaved(capture) { [weak self] capture in
            do {
                try capture.removeSavedFile(toTrash: toTrash)
            } catch QuickAccessCapture.TrashError.fileChanged {
                PasteboardHelper.showStatus("File changed. Check Finder before deleting.", systemImage: "exclamationmark.triangle", on: self?.screen)
                return
            } catch {
                PasteboardHelper.showStatus("Couldn’t move to Trash", systemImage: "exclamationmark.triangle", on: self?.screen)
                return
            }
            self?.removeCapture(capture.id)
            NotificationCenter.default.post(name: .deleteHistoryRecord, object: capture.recordID)
        }
    }

    /// Records that a capture which had no file has been written to `url`, so
    /// the overlay's file actions (reveal, drag, delete) now apply to it.
    func markSaved(id: UUID, url: URL, fileSize: Int, version: CaptureFileVersion?) {
        guard let index = captures.firstIndex(where: { $0.id == id }) else { return }
        captures[index] = captures[index].saved(to: url, fileSize: fileSize, version: version)
        trimCaptures()
        updatePanelLayout(animated: true)
    }

    /// Asks where to save one capture; the format follows the chosen extension.
    func saveToFile(_ capture: QuickAccessCapture) {
        guard let image = capture.resolvedImage() else { return }
        // The overlay is a non-activating panel; without activating the app
        // the save panel can open behind the frontmost app's windows.
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = capture.defaultSaveName
        guard panel.runModal() == .OK, let url = panel.url else { return }

        guard let version = Self.write(image, to: url, scale: capture.scale) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Save Failed"
            alert.informativeText = "Couldn't save the image to \(url.path)."
            alert.runModal()
            return
        }
        recordSave(of: capture, to: url, version: version)
    }

    /// Saves every capture that is unsaved right now to the save folder. One
    /// that can't be written stays in the list, still unsaved.
    @MainActor
    func saveAllUnsaved() async {
        guard !isSavingAll else { return }
        isSavingAll = true
        let directory = appState.saveDirectory
        var failures = 0
        for id in captures.reversed().filter(\.isOnlyCopy).map(\.id) {
            // It may have been removed or saved while an earlier one was written.
            guard let capture = captures.first(where: { $0.id == id }),
                  capture.isOnlyCopy, let image = capture.inMemoryImage else { continue }
            let proposedURL = directory.appendingPathComponent(capture.defaultSaveName)
            pendingSaves[capture.recordID] = PendingSave()
            let saved = await Task.detached(priority: .userInitiated) { () -> (url: URL, version: CaptureFileVersion)? in
                guard let url = FileManager.default.reserveUniqueURL(for: proposedURL) else { return nil }
                guard let version = Self.write(image, to: url, scale: capture.scale) else {
                    // Don't leave the empty placeholder behind.
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                return (url, version)
            }.value
            let actions = pendingSaves.removeValue(forKey: capture.recordID)?.actions ?? []
            if let saved {
                recordSave(of: capture, to: saved.url, version: saved.version)
            } else if captures.contains(where: { $0.id == id }) {
                failures += 1
            }
            let info = CaptureSavedInfo(
                recordID: capture.recordID, image: image, savedURL: saved?.url,
                fileSize: Int(saved?.version.size ?? 0), thumbnailURL: nil, version: saved?.version
            )
            for action in actions { action(info) }
        }
        isSavingAll = false
        trimCaptures()
        updatePanelLayout(animated: true)
        if failures > 0 {
            // Not an alert: a modal one here would block the main queue, and
            // with it new captures, until it is dismissed.
            PasteboardHelper.showStatus(
                "Couldn’t save \(failures) capture\(failures == 1 ? "" : "s")",
                systemImage: "exclamationmark.triangle",
                on: screen
            )
        }
    }

    /// Returns the written file's identity, or nil if it couldn't be written.
    private static func write(_ image: CGImage, to url: URL, scale: CGFloat) -> CaptureFileVersion? {
        let format = EditorExporter.format(forPathExtension: url.pathExtension)
        guard ImageUtils.save(image, to: url, format: format, scale: scale) else { return nil }
        return CaptureFileVersion(url)
    }

    private func recordSave(of capture: QuickAccessCapture, to url: URL, version: CaptureFileVersion) {
        let fileSize = Int(version.size)
        markSaved(id: capture.id, url: url, fileSize: fileSize, version: version)
        NotificationCenter.default.post(
            name: .historyRecordFileSaved,
            object: HistoryFileUpdate(recordID: capture.recordID, url: url, fileSize: fileSize)
        )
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
        let targetSize = NSSize(width: thumbnailWidth, height: min(targetPanelHeight(), screenFrame.height - margin * 2))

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

    func targetPanelHeight() -> CGFloat {
        let spacing: CGFloat = 8
        let padding: CGFloat = 16
        let captureHeights = captures.reduce(CGFloat.zero) { partial, capture in
            partial + estimatedThumbnailHeight(for: capture)
        }
        let contentHeight = captureHeights + max(0, CGFloat(captures.count - 1)) * spacing + padding
        let listHeight = min(panelMaxHeight, max(panelMinHeight, contentHeight))
        return listHeight + (unsavedNoticeCount > 0 ? Self.noticeHeight : 0)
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
    var inMemoryImage: CGImage?
    let thumbnail: CGImage
    let mode: CaptureMode
    let timestamp: Date
    var savedURL: URL?
    let width: Int
    let height: Int
    var fileSize: Int
    let scale: CGFloat
    var originalFile: CaptureFileVersion? = nil
    /// Its screenshot file is still being written.
    var isSaving = false

    /// Whether the file actions (reveal, trash, dismiss) apply.
    var hasFile: Bool { savedURL != nil || isSaving }

    /// Whether dropping this capture would lose its full image: it is held in
    /// memory, and no file of it exists or that file was deleted or replaced.
    var isOnlyCopy: Bool {
        guard inMemoryImage != nil, !isSaving else { return false }
        guard let savedURL, let originalFile else { return true }
        return CaptureFileVersion(savedURL) != originalFile
    }

    /// Named after when the capture was taken, not when it is saved, in the
    /// same shape as the default automatic file name.
    var defaultSaveName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Snapper \(formatter.string(from: timestamp)).png"
    }

    /// Never trash a newer capture (or another document) at a reused path.
    /// The user can still inspect the file in Finder or dismiss this thumbnail.
    func removeSavedFile(toTrash: Bool = true) throws {
        guard let savedURL, FileManager.default.fileExists(atPath: savedURL.path) else { return }
        guard let originalFile, CaptureFileVersion(savedURL) == originalFile else {
            throw TrashError.fileChanged
        }
        if toTrash {
            try FileManager.default.trashItem(at: savedURL, resultingItemURL: nil)
        } else {
            try FileManager.default.removeItem(at: savedURL)
        }
    }

    enum TrashError: Error { case fileChanged }

    /// The same capture, now backed by a file. The in-memory image is kept:
    /// the file may be a lossy copy of it.
    func saved(to url: URL, fileSize: Int, version: CaptureFileVersion?) -> QuickAccessCapture {
        var capture = self
        capture.savedURL = url
        capture.fileSize = fileSize
        capture.originalFile = version
        return capture
    }

    /// The same capture after its automatic save. While its file is there the
    /// full image is read from it when needed instead of being held here.
    func finishingSave(_ info: CaptureSavedInfo) -> QuickAccessCapture {
        var capture = info.savedURL.map { saved(to: $0, fileSize: info.fileSize, version: info.version) } ?? self
        capture.isSaving = false
        if let savedURL = info.savedURL, let version = info.version, CaptureFileVersion(savedURL) == version {
            capture.inMemoryImage = nil
        }
        return capture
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
