import AppKit

final class PinnedScreenshotPanel: NSPanel {
    /// A locked pin stays where it is and lets clicks through to the app below.
    var isLocked = false {
        didSet {
            isGrabbed = false
            showsLock = false
            applyLockedState()
        }
    }
    /// A locked pin that takes clicks for now, because Command is held over it.
    var isGrabbed = false {
        didSet { if isGrabbed != oldValue { applyLockedState() } }
    }
    /// Shows a button to unlock the pin in its corner.
    var showsLock = false {
        didSet { lockBadge.isHidden = !showsLock }
    }
    private let lockBadge = PinLockBadge()
    var currentOpacity: CGFloat = 1.0 {
        didSet {
            alphaValue = currentOpacity
            onStateChange?()
        }
    }
    let imageID: UUID
    let sourceImage: CGImage
    let sourceScale: CGFloat
    /// Called when the pin's frame or opacity changes, so it can be persisted.
    var onStateChange: (() -> Void)?
    private var geometryObservers: [NSObjectProtocol] = []

    deinit {
        for observer in geometryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    init(image: CGImage, scale: CGFloat = 1, frame: NSRect, id: UUID = UUID()) {
        self.imageID = id
        self.sourceImage = image
        self.sourceScale = scale
        super.init(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .resizable, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )

        self.level = .floating
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.titlebarAppearsTransparent = true
        self.titleVisibility = .hidden
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.hasShadow = true
        self.minSize = NSSize(width: 100, height: 100)

        let pointScale = max(1, scale)
        let nsImage = NSImage(
            cgImage: image,
            size: NSSize(
                width: CGFloat(image.width) / pointScale,
                height: CGFloat(image.height) / pointScale
            )
        )
        let imageView = PinnedImageView(image: nsImage)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        imageView.frame = NSRect(origin: .zero, size: frame.size)
        contentView = imageView
        imageView.setAccessibilityLabel("Pinned screenshot")
        lockBadge.button.target = self
        lockBadge.button.action = #selector(toggleLock)
        lockBadge.setFrameOrigin(NSPoint(
            x: imageView.bounds.maxX - lockBadge.frame.width - 8, y: imageView.bounds.maxY - lockBadge.frame.height - 8
        ))
        imageView.addSubview(lockBadge)
        updateAccessibilityActions()

        // Drags, arrow-key nudges and resizes all end up here.
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            geometryObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: self, queue: .main) { [weak self] _ in
                    self?.onStateChange?()
                }
            )
        }
    }

    /// Default on-screen size for a new pin: half the capture's point size,
    /// scaled down uniformly to fit 400×300 so the aspect ratio is kept.
    static func defaultSize(forPixelWidth width: Int, pixelHeight height: Int, scale: CGFloat) -> NSSize {
        let pointScale = max(1, scale)
        let halfWidth = CGFloat(width) / pointScale / 2
        let halfHeight = CGFloat(height) / pointScale / 2
        guard halfWidth > 0, halfHeight > 0 else { return NSSize(width: 100, height: 100) }
        let factor = min(1, 400 / halfWidth, 300 / halfHeight)
        return NSSize(width: halfWidth * factor, height: halfHeight * factor)
    }

    override var canBecomeKey: Bool { !isLocked }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        // The lock button lies under the invisible title bar, which can keep
        // clicks to itself.
        if showsLock, event.type == .leftMouseDown, let contentView,
           lockBadge.frame.contains(contentView.convert(event.locationInWindow, from: nil)) {
            return toggleLock()
        }
        super.sendEvent(event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * 0.01
        currentOpacity = max(0.1, min(1.0, currentOpacity + delta))
    }

    override func keyDown(with event: NSEvent) {
        // A panel that was key when locked can still receive arrow keys.
        if isLocked && (123...126).contains(event.keyCode) { return }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: // Left arrow
            setFrameOrigin(NSPoint(x: frame.origin.x - step, y: frame.origin.y))
        case 124: // Right arrow
            setFrameOrigin(NSPoint(x: frame.origin.x + step, y: frame.origin.y))
        case 125: // Down arrow
            setFrameOrigin(NSPoint(x: frame.origin.x, y: frame.origin.y - step))
        case 126: // Up arrow
            setFrameOrigin(NSPoint(x: frame.origin.x, y: frame.origin.y + step))
        default:
            super.keyDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyImage), keyEquivalent: "c")
        menu.addItem(withTitle: "Save As...", action: #selector(saveImage), keyEquivalent: "s")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Annotate", action: #selector(annotateImage), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: isLocked ? "Unlock" : "Lock", action: #selector(toggleLock), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Close", action: #selector(closePanel), keyEquivalent: "w")

        for item in menu.items {
            item.target = self
        }

        NSMenu.popUpContextMenu(menu, with: event, for: contentView!)
    }

    @objc private func copyImage() {
        PasteboardHelper.copyImage(
            sourceImage,
            scale: sourceScale,
            showsConfirmation: true,
            confirmationScreen: screen
        )
    }

    @objc private func saveImage() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = "Pinned Screenshot.png"
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }
        // Write the captured pixels with their scale rather than re-encoding
        // the view's image, which drops the DPI and saves a retina pin at 2x.
        guard !ImageUtils.save(sourceImage, to: url, format: .png, scale: sourceScale) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save Failed"
        alert.informativeText = "Couldn't save the image to \(url.path)."
        alert.runModal()
    }

    @objc private func annotateImage() {
        NotificationCenter.default.post(name: .openEditor, object: ImageWrapper(sourceImage, scale: sourceScale))
        closePanel()
    }

    @objc private func toggleLock() {
        setLocked(!isLocked)
    }

    /// Locks or unlocks the pin as its owner does, saving that and saying how
    /// to get a locked pin back.
    func setLocked(_ locked: Bool) {
        guard locked != isLocked else { return }
        isLocked = locked
        NotificationCenter.default.post(name: .pinnedLockChanged, object: imageID)
        if locked {
            PinLockHint.show(on: self)
        } else {
            PinLockHint.dismiss(from: self)
        }
    }

    @objc private func closePanel() {
        NotificationCenter.default.post(name: .pinnedScreenshotClosed, object: imageID)
        orderOut(nil)
    }
}

extension Notification.Name {
    static let pinnedScreenshotClosed = Notification.Name("pinnedScreenshotClosed")
    static let pinnedLockChanged = Notification.Name("pinnedLockChanged")
    /// A pin was locked, unlocked, closed or restored. See `lockedPinCount`.
    static let lockedPinsChanged = Notification.Name("lockedPinsChanged")
    static let unlockPins = Notification.Name("unlockPins")
}

private extension PinnedScreenshotPanel {
    func applyLockedState() {
        let isFixed = isLocked && !isGrabbed
        isMovable = !isFixed
        isMovableByWindowBackground = !isFixed
        if isLocked {
            styleMask.remove(.resizable)
        } else {
            styleMask.insert(.resizable)
        }
        // Last, so that changing the style can't undo it.
        ignoresMouseEvents = isFixed
        updateAccessibilityActions()
    }

    /// The menu needs a right-click, which VoiceOver can't do on a locked pin.
    func updateAccessibilityActions() {
        contentView?.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: isLocked ? "Unlock" : "Lock", target: self, selector: #selector(accessibilityToggleLock)),
            NSAccessibilityCustomAction(name: "Close", target: self, selector: #selector(accessibilityClose)),
        ])
    }

    @objc func accessibilityToggleLock() -> Bool {
        setLocked(!isLocked)
        return true
    }

    @objc func accessibilityClose() -> Bool {
        closePanel()
        return true
    }
}

private final class PinnedImageView: NSImageView {
    /// Image views don't move their window by default, unlike other views.
    override var mouseDownCanMoveWindow: Bool { true }
}

/// Unlocks a pin with a click, in its top right corner.
private final class PinLockBadge: NSVisualEffectView {
    let button = LockButton()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        autoresizingMask = [.minXMargin, .minYMargin]
        material = .popover
        state = .active
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 9
        isHidden = true

        button.frame = bounds
        button.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        button.isBordered = false
        button.contentTintColor = .labelColor
        button.toolTip = "Unlock"
        button.setAccessibilityLabel("Unlock")
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    final class LockButton: NSButton {
        /// The pin never becomes the key window while it is locked.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
