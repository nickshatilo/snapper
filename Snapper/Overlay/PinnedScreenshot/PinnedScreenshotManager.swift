import AppKit

final class PinnedScreenshotManager {
    private var panels: [UUID: PinnedScreenshotPanel] = [:]
    private let appState: AppState
    private var observerTokens: [NSObjectProtocol] = []
    private var persistWorkItem: DispatchWorkItem?
    /// The pending save is the first one for a newly pinned image.
    private var isNewPinSavePending = false
    /// An image couldn't be written, e.g. to a full disk. The pin may be the
    /// only copy, so every later save and the one at quit try again.
    private var hasUnwrittenImage = false
    private let defaults: UserDefaults
    private let pinsDirectory: URL
    private var unrestored: [UUID: [String: Any]] = [:]
    private lazy var grabber = LockedPinGrabber { [weak self] in self.map { Array($0.panels.values) } ?? [] }
    /// For the menu bar, whose items are made anew when shortcuts change.
    private(set) static var lockedPinCount = 0

    init(
        appState: AppState,
        defaults: UserDefaults = .standard,
        pinsDirectory: URL = Constants.App.supportDirectory.appendingPathComponent("Pins", isDirectory: true)
    ) {
        self.appState = appState
        self.defaults = defaults
        self.pinsDirectory = pinsDirectory
        observeNotifications()
        restorePersistedState()
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func observeNotifications() {
        let pinToken = NotificationCenter.default.addObserver(
            forName: .pinScreenshot,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let wrapper = notification.object as? ImageWrapper else { return }
            self?.pinImage(wrapper.image, scale: wrapper.scale)
        }
        observerTokens.append(pinToken)

        let closeToken = NotificationCenter.default.addObserver(
            forName: .pinnedScreenshotClosed,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let id = notification.object as? UUID else { return }
            self?.panels.removeValue(forKey: id)
            self?.persistState()
            self?.lockedPinsDidChange()
        }
        observerTokens.append(closeToken)

        let lockToken = NotificationCenter.default.addObserver(
            forName: .pinnedLockChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.persistState()
            self?.lockedPinsDidChange()
        }
        observerTokens.append(lockToken)

        let unlockToken = NotificationCenter.default.addObserver(
            forName: .unlockPins,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.panels.values.forEach { $0.setLocked(false) }
        }
        observerTokens.append(unlockToken)
    }

    private func lockedPinsDidChange() {
        grabber.update()
        Self.lockedPinCount = panels.values.filter(\.isLocked).count
        NotificationCenter.default.post(name: .lockedPinsChanged, object: nil)
    }

    func pinImage(
        _ image: CGImage,
        scale: CGFloat = 1,
        frame: NSRect? = nil,
        id: UUID = UUID(),
        opacity: CGFloat? = nil,
        locked: Bool = false,
        persist: Bool = true
    ) {
        let pointScale = max(1, scale)
        let defaultSize = PinnedScreenshotPanel.defaultSize(
            forPixelWidth: image.width,
            pixelHeight: image.height,
            scale: pointScale
        )
        let panelFrame = frame ?? NSRect(
            x: (NSScreen.main?.frame.midX ?? 500) - defaultSize.width / 2,
            y: (NSScreen.main?.frame.midY ?? 400) - defaultSize.height / 2,
            width: defaultSize.width,
            height: defaultSize.height
        )

        let panel = PinnedScreenshotPanel(image: image, scale: pointScale, frame: panelFrame, id: id)
        panel.currentOpacity = opacity ?? CGFloat(appState.defaultPinnedOpacity)
        panel.isLocked = locked
        unrestored[id] = nil
        panels[panel.imageID] = panel
        // Pins that come back at launch weren't asked for just now.
        if persist {
            panel.takeKeyboard()
        } else {
            panel.orderFront(nil)
        }
        // Set after the initial frame/opacity so restoring doesn't persist
        // half-restored state.
        panel.onStateChange = { [weak self] in
            self?.schedulePersist()
        }
        if persist {
            // Encoding here would hold up the pin's first appearance.
            schedulePersist(forNewPin: true)
        }
    }

    /// Writes any pending pin state immediately (e.g. at quit).
    func flushPendingPersist() {
        guard persistWorkItem != nil || hasUnwrittenImage else { return }
        persistState()
    }

    /// Moves, resizes and opacity scrolls fire continuously; coalesce them.
    /// Until a new pin's first save it exists only in memory, so nothing may
    /// postpone that save. It writes every pin, so it covers later changes too.
    private func schedulePersist(forNewPin isNewPin: Bool = false) {
        guard !isNewPinSavePending else { return }
        isNewPinSavePending = isNewPin
        persistWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.persistState()
        }
        persistWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func persistState() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        isNewPinSavePending = false
        hasUnwrittenImage = false
        var states = Array(unrestored.values)
        try? FileManager.default.createDirectory(at: pinsDirectory, withIntermediateDirectories: true)
        for (id, panel) in panels {
            let imageURL = pinsDirectory.appendingPathComponent("\(id.uuidString).png")
            if !FileManager.default.fileExists(atPath: imageURL.path) {
                // A failed encode must not leave a partial file that blocks a retry.
                if !ImageUtils.save(panel.sourceImage, to: imageURL, format: .png, scale: panel.sourceScale) {
                    try? FileManager.default.removeItem(at: imageURL)
                    hasUnwrittenImage = true
                }
            }
            let state: [String: Any] = [
                "id": id.uuidString,
                "x": panel.frame.origin.x,
                "y": panel.frame.origin.y,
                "width": panel.frame.width,
                "height": panel.frame.height,
                "opacity": panel.currentOpacity,
                "locked": panel.isLocked,
                "scale": panel.sourceScale,
            ]
            states.append(state)
        }
        defaults.set(states, forKey: Constants.Keys.pinnedScreenshots)
        removeOrphanedPinImages(keeping: Set(panels.keys).union(unrestored.keys))
    }

    private func removeOrphanedPinImages(keeping ids: Set<UUID>) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: pinsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return }
        for file in files where file.pathExtension == "png" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  !ids.contains(id),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func restorePersistedState() {
        guard let states = defaults.array(forKey: Constants.Keys.pinnedScreenshots) as? [[String: Any]] else { return }

        for state in states {
            guard let idString = state["id"] as? String,
                  let id = UUID(uuidString: idString), panels[id] == nil else { continue }

            // A temporarily unreadable pin is not an orphan. Keep its file
            // and metadata through this session and retry on the next launch.
            unrestored[id] = state
            let imageURL = pinsDirectory.appendingPathComponent("\(id.uuidString).png")
            guard let x = (state["x"] as? NSNumber)?.doubleValue,
                  let y = (state["y"] as? NSNumber)?.doubleValue,
                  let width = (state["width"] as? NSNumber)?.doubleValue,
                  let height = (state["height"] as? NSNumber)?.doubleValue,
                  x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0,
                  let loaded = ImageUtils.loadImage(at: imageURL) else { continue }

            // Defer persistence until every pin is restored — persisting per pin
            // would run orphan cleanup with only the pins restored so far in
            // `panels`, deleting the image files of pins not yet restored.
            pinImage(
                loaded.image,
                scale: (state["scale"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? loaded.scale,
                frame: NSRect(x: x, y: y, width: width, height: height),
                id: id,
                opacity: (state["opacity"] as? NSNumber).map { CGFloat($0.doubleValue) },
                locked: (state["locked"] as? NSNumber)?.boolValue ?? false,
                persist: false
            )
        }

        // Reconcile after all the restorable panels exist.
        persistState()
        lockedPinsDidChange()
    }
}
