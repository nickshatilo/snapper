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
    /// Whether key presses go to the thumbnails.
    private(set) var hasKeyboard = false
    /// Someone asked for that, whether or not they navigate by keyboard
    /// everywhere, so a thumbnail has to accept it.
    private(set) var isKeyboardInvited = false
    private(set) static var isShowingThumbnails = false {
        didSet { NotificationCenter.default.post(name: .thumbnailsShownOrHidden, object: nil) }
    }

    private struct PendingSave {
        /// What the user asked for meanwhile.
        var actions: [(SavedFile?) -> Void] = []
        /// The capture, if it was dismissed or pinned meanwhile.
        var dismissed: QuickAccessCapture?
    }
    private var panel: QuickAccessPanel?
    private let appState: AppState
    @ObservationIgnored private var observerTokens: [NSObjectProtocol] = []
    /// Captures whose file or history copy is being written, by record. An
    /// entry exists exactly as long as that save runs, and a capture never has
    /// two saves running.
    @ObservationIgnored private var pendingSaves: [UUID: PendingSave] = [:]
    @ObservationIgnored private var saveAllCompletion: (() -> Void)?
    /// Runs only while a thumbnail is waiting to close.
    @ObservationIgnored private(set) var autoCloseTimer: Timer?
    /// When each thumbnail closes, unless it is used before.
    @ObservationIgnored private var closeTimes: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var uses: Set<Use> = []
    /// Drags out whose temporary file an app may still read.
    @ObservationIgnored private var drags: [CaptureDrag] = []
    @ObservationIgnored private var startingDrag: (drag: CaptureDrag, item: NSPasteboardItem)?
    /// Long enough to finish and send a form or a message.
    private static let dragLifetime: TimeInterval = 60 * 60
    /// Stands still while the Mac sleeps.
    @ObservationIgnored private let now: () -> TimeInterval
    private let thumbnailWidth: CGFloat = 240
    private let thumbnailMaxHeight: CGFloat = 170
    private let thumbnailHorizontalInset: CGFloat = 8
    private let thumbnailVerticalInset: CGFloat = 4
    private let panelMaxHeight: CGFloat = 560
    private let panelMinHeight: CGFloat = 120
    private let maxCaptures = 20
    static let noticeHeight: CGFloat = 64

    init(appState: AppState, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.appState = appState
        self.now = now
        observeCaptures()
        observeLayoutChanges()
    }

    deinit {
        autoCloseTimer?.invalidate()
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

        let autoCloseToken = NotificationCenter.default.addObserver(
            forName: .thumbnailAutoCloseChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.restartAutoClose()
        }
        observerTokens.append(autoCloseToken)

        observerTokens.append(NotificationCenter.default.addObserver(
            forName: .goToThumbnail, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let panel = self.panel else { return }
            self.isKeyboardInvited = true
            panel.makeKeyAndOrderFront(nil)
        })

        for (name, isOpen) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            observerTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.setUse(.menu, isOpen)
            })
        }
    }

    /// What keeps thumbnails open. When the last one ends, all of them wait the
    /// full time again: closing another would move the one just used.
    enum Use: Hashable {
        case hover(UUID), focus(UUID), drag, menu, savePanel, saveAll
    }

    func setUse(_ use: Use, _ isOn: Bool) {
        // A thumbnail on its way out can still see the mouse.
        if isOn, case .hover(let id) = use, !captures.contains(where: { $0.id == id }) { return }
        guard isOn ? uses.insert(use).inserted : uses.remove(use) != nil else { return }
        if uses.isEmpty { restartAutoClose() } else { scheduleAutoClose() }
    }

    private func restartAutoClose() {
        closeTimes = [:]
        captures.forEach(startAutoClose(of:))
        scheduleAutoClose()
    }

    /// Does nothing for a capture that is still being saved or is the only
    /// copy. Being saved later starts its wait.
    private func startAutoClose(of capture: QuickAccessCapture) {
        let seconds = appState.thumbnailAutoCloseSeconds
        guard seconds > 0, canClose(capture) else { return }
        closeTimes[capture.id] = now() + TimeInterval(seconds)
    }

    private func canClose(_ capture: QuickAccessCapture) -> Bool {
        pendingSaves[capture.recordID] == nil && !capture.isOnlyCopy
    }

    private func scheduleAutoClose() {
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil
        closeTimes = closeTimes.filter { id, _ in captures.contains { $0.id == id } }
        guard uses.isEmpty, let next = closeTimes.values.min() else { return }
        autoCloseTimer = .scheduledTimer(withTimeInterval: max(0, next - now()), repeats: false) { [weak self] _ in
            self?.closeDueThumbnails()
        }
    }

    func closeDueThumbnails() {
        guard uses.isEmpty else { return }
        let due = captures.filter { closeTimes[$0.id] ?? .infinity <= now() }
        for capture in due {
            closeTimes[capture.id] = nil
            // Its file may have gone since the wait began.
            if canClose(capture) { removeCapture(capture.id) }
        }
        scheduleAutoClose()
    }

    // MARK: Dragging out

    /// Gets a drag of the capture ready. Returns false if there is nothing
    /// left to drag.
    func prepareDrag(_ capture: QuickAccessCapture) -> Bool {
        drags.removeAll(where: \.isExpired)
        // The view may still hold the capture as it was before its save ended.
        let capture = captures.first { $0.id == capture.id } ?? capture
        let format = appState.imageFormat
        let drag = drags.first { $0.recordID == capture.recordID && $0.format == format }
            ?? CaptureDrag(capture, format: format, quality: appState.jpegQuality) { [weak self] in
                self?.captures.first { $0.id == capture.id }
            }
        guard let item = drag.pasteboardItem() else {
            startingDrag = nil
            return false
        }
        startingDrag = (drag, item)
        return true
    }

    private func startDrag() {
        setUse(.drag, true)
        guard let drag = startingDrag?.drag else { return }
        if !drags.contains(where: { $0 === drag }) { drags.append(drag) }
        // Nothing is on disk yet, so whoever asks would wait for all of it.
        if pendingSaves[drag.recordID] != nil { drag.startWriting() }
    }

    private func endDrag(_ operation: NSDragOperation) {
        setUse(.drag, false)
        guard let drag = startingDrag?.drag else { return }
        startingDrag = nil
        if !operation.isEmpty {
            drag.expire(after: Self.dragLifetime)
        } else if !drag.wasDropped {
            drag.expire()
        }
    }

    /// Call before quitting.
    func expireDrags() {
        drags.forEach { $0.expire() }
        try? FileManager.default.removeItem(at: CaptureDrag.folder)
    }

    private func expireDrags(of recordID: UUID) {
        for drag in drags where drag.recordID == recordID { drag.expire() }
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
            width: info.result.width,
            height: info.result.height,
            scale: info.result.scale,
            isSaving: info.isSaving
        )
        pendingSaves[info.recordID] = PendingSave()
        captures.insert(capture, at: 0)
        trimCaptures()
        showPanel()
    }

    /// The automatic save of a capture ended, with or without a file. `info`
    /// has a copy only if history has stored its record too.
    func finishSave(_ info: CaptureSavedInfo) {
        guard let save = pendingSaves.removeValue(forKey: info.recordID) else { return }
        if let index = captures.firstIndex(where: { $0.recordID == info.recordID }) {
            captures[index].finishSave(info)
            startAutoClose(of: captures[index])
            trimCaptures()
            updatePanelLayout(animated: true)
        } else if var capture = save.dismissed, info.size == 0 {
            // Neither a file nor a copy in history: this is all there is.
            capture.finishSave(info)
            captures.insert(capture, at: 0)
            trimCaptures()
            showPanel()
        }
        for action in save.actions { action(info.file) }
    }

    /// Runs `action` with the capture as it is once its save has ended, which
    /// is right away unless one is still running.
    private func whenSaved(_ capture: QuickAccessCapture, perform action: @escaping (QuickAccessCapture) -> Void) {
        if pendingSaves[capture.recordID] != nil {
            pendingSaves[capture.recordID]?.actions.append { file in
                var capture = capture
                capture.file = file ?? capture.file
                action(capture)
            }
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
        unsavedNoticeCount = captures.count > maxCaptures ? onlyCopyCount : 0
        scheduleAutoClose()
    }

    /// How many captures would be lost by dropping them, or by quitting.
    var onlyCopyCount: Int { captures.filter(\.isOnlyCopy).count }

    func removeCapture(_ id: UUID) {
        if let capture = captures.first(where: { $0.id == id }) {
            capture.invalidateCachedImage()
            pendingSaves[capture.recordID]?.dismissed = capture
        }
        captures.removeAll { $0.id == id }
        // A thumbnail that is gone no longer says the mouse left it.
        setUse(.hover(id), false)
        setUse(.focus(id), false)
        if captures.isEmpty {
            unsavedNoticeCount = 0
            scheduleAutoClose()
            hidePanel()
        } else {
            trimCaptures()
            updatePanelLayout(animated: true)
        }
    }

    func discardOldestUnsaved() {
        guard !isSavingAll, let oldest = captures.last(where: \.isOnlyCopy) else { return }
        removeCapture(oldest.id)
        pendingSaves[oldest.recordID]?.dismissed = nil
        expireDrags(of: oldest.recordID)
        NotificationCenter.default.post(name: .deleteHistoryRecord, object: oldest.recordID)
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
            self?.expireDrags(of: capture.recordID)
            NotificationCenter.default.post(name: .deleteHistoryRecord, object: capture.recordID)
        }
    }

    /// Records that a capture which had no file has been written to one, so
    /// the overlay's file actions (reveal, drag, delete) now apply to it. The
    /// in-memory image is kept: the file may be a lossy copy of it.
    func markSaved(id: UUID, as file: SavedFile) {
        guard let index = captures.firstIndex(where: { $0.id == id }) else { return }
        captures[index].file = file
        startAutoClose(of: captures[index])
        trimCaptures()
        updatePanelLayout(animated: true)
    }

    /// Asks where to save one capture; the format follows the chosen extension.
    func saveToFile(_ capture: QuickAccessCapture) {
        guard let image = capture.resolvedImage() else { return }
        // The overlay is a non-activating panel; without activating the app
        // the save panel can open behind the frontmost app's windows.
        NSApp.activate(ignoringOtherApps: true)
        setUse(.savePanel, true)
        defer { setUse(.savePanel, false) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = ImageFormat.allCases.map(\.contentType)
        panel.nameFieldStringValue = capture.defaultSaveName
        guard panel.runModal() == .OK, let url = panel.url else { return }

        guard let file = Self.write(image, to: url, scale: capture.scale, quality: appState.jpegQuality) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Save Failed"
            alert.informativeText = "Couldn't save the image to \(url.path)."
            alert.runModal()
            return
        }
        recordSave(of: capture, as: file)
    }

    /// Saves every capture that is unsaved right now to the save folder. One
    /// that can't be written stays in the list, still unsaved.
    @MainActor
    func saveAllUnsaved() async {
        guard !isSavingAll else { return }
        isSavingAll = true
        setUse(.saveAll, true)
        let directory = appState.saveDirectory
        let quality = appState.jpegQuality
        var failures = 0
        for (id, recordID) in captures.reversed().filter(\.isOnlyCopy).map({ ($0.id, $0.recordID) }) {
            // Its history copy may still be being written.
            if pendingSaves[recordID] != nil {
                await withCheckedContinuation { continuation in
                    pendingSaves[recordID]?.actions.append { _ in continuation.resume() }
                }
            }
            // It may have been removed or saved meanwhile.
            guard let capture = captures.first(where: { $0.id == id }),
                  capture.file?.isIntact != true, let image = capture.inMemoryImage else { continue }
            let proposedURL = directory.appendingPathComponent(capture.defaultSaveName)
            pendingSaves[recordID] = PendingSave()
            let file = await Task.detached(priority: .userInitiated) { () -> SavedFile? in
                guard let url = FileManager.default.reserveUniqueURL(for: proposedURL) else { return nil }
                guard let file = Self.write(image, to: url, scale: capture.scale, quality: quality) else {
                    // Don't leave the empty placeholder behind.
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                return file
            }.value
            let actions = pendingSaves.removeValue(forKey: recordID)?.actions ?? []
            if let file {
                recordSave(of: capture, as: file)
            } else if captures.contains(where: { $0.id == id }) {
                failures += 1
            }
            for action in actions { action(file) }
        }
        isSavingAll = false
        trimCaptures()
        setUse(.saveAll, false)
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
        saveAllCompletion?()
        saveAllCompletion = nil
    }

    /// Runs `completion` once Save All ends. Returns false, without keeping
    /// it, when it isn't running.
    func waitForSaveAll(then completion: @escaping () -> Void) -> Bool {
        guard isSavingAll else { return false }
        saveAllCompletion = completion
        return true
    }

    /// Returns nil if the file couldn't be written.
    private static func write(_ image: CGImage, to url: URL, scale: CGFloat, quality: Double) -> SavedFile? {
        let format = ImageFormat(pathExtension: url.pathExtension)
        guard ImageUtils.save(image, to: url, format: format, jpegQuality: quality, scale: scale) else { return nil }
        return SavedFile(url)
    }

    private func recordSave(of capture: QuickAccessCapture, as file: SavedFile) {
        markSaved(id: capture.id, as: file)
        NotificationCenter.default.post(
            name: .historyRecordFileSaved,
            object: HistoryFileUpdate(recordID: capture.recordID, url: file.url, fileSize: file.size)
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
            let hostingView = QuickAccessHostingView(rootView: contentView)
            hostingView.dragItem = { [weak self] in self?.startingDrag?.item }
            hostingView.onDragStart = { [weak self] in self?.startDrag() }
            hostingView.onDragEnd = { [weak self] in self?.endDrag($0) }
            panel.contentView = hostingView
            panel.onKeyChange = { [weak self] isKey in
                self?.hasKeyboard = isKey
                if !isKey { self?.isKeyboardInvited = false }
            }
            self.panel = panel
            Self.isShowingThumbnails = true
        }

        let shouldAnimate = panel?.isVisible == true
        updatePanelLayout(animated: shouldAnimate)
        panel?.orderFront(nil)
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        panel = nil
        hasKeyboard = false
        isKeyboardInvited = false
        Self.isShowingThumbnails = false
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

extension Notification.Name {
    static let thumbnailAutoCloseChanged = Notification.Name("thumbnailAutoCloseChanged")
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

/// A file Snapper wrote, identified right after writing it.
struct SavedFile {
    let url: URL
    let version: CaptureFileVersion

    init?(_ url: URL) {
        guard let version = CaptureFileVersion(url) else { return nil }
        self.url = url
        self.version = version
    }

    var size: Int { Int(version.size) }
    /// False once it is changed, replaced, deleted or out of reach.
    var isIntact: Bool { CaptureFileVersion(url) == version }
}

struct QuickAccessCapture: Identifiable {
    let id: UUID
    let recordID: UUID
    var inMemoryImage: CGImage?
    let thumbnail: CGImage
    let mode: CaptureMode
    let timestamp: Date
    let width: Int
    let height: Int
    let scale: CGFloat
    var file: SavedFile?
    /// The copy in history, for a capture that got no file.
    var copy: SavedFile?
    /// Its screenshot file is still being written.
    var isSaving = false

    var savedURL: URL? { file?.url }

    /// Whether the file actions (reveal, trash, dismiss) apply.
    var hasFile: Bool { savedURL != nil || isSaving }

    /// Whether dropping this capture would lose its full image: it is held in
    /// memory, and neither its file nor a copy in history is there as written.
    var isOnlyCopy: Bool {
        inMemoryImage != nil && !isSaving && file?.isIntact != true && copy?.isIntact != true
    }

    /// Named after when the capture was taken, not when it is saved, in the
    /// same shape as the default automatic file name.
    var defaultSaveName: String { Self.saveName(for: timestamp) + ".png" }

    static func saveName(for timestamp: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Snapper \(formatter.string(from: timestamp))"
    }

    /// Never trash a newer capture (or another document) at a reused path.
    /// The user can still inspect the file in Finder or dismiss this thumbnail.
    func removeSavedFile(toTrash: Bool = true) throws {
        guard let file, FileManager.default.fileExists(atPath: file.url.path) else { return }
        guard file.isIntact else { throw TrashError.fileChanged }
        if toTrash {
            try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
        } else {
            try FileManager.default.removeItem(at: file.url)
        }
    }

    enum TrashError: Error { case fileChanged }

    /// Its automatic save ended. While there is a file, the full image is read
    /// from it when needed instead of being held here.
    mutating func finishSave(_ info: CaptureSavedInfo) {
        isSaving = false
        file = info.file ?? file
        copy = info.copy
        if info.file?.isIntact == true { inMemoryImage = nil }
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
