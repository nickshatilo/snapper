import AppKit

struct AreaSelectionResult {
    let rect: CGRect
    let frozenImage: CGImage?
    /// The windows `frozenImage` shows, front to back.
    let frozenWindows: [ScreenWindow]
    /// Focus to hand back once the capture is done (the selector activated Snapper).
    let focusRestorer: FocusRestorer?
}

struct FrozenScreenSnapshot {
    struct Display {
        let frame: CGRect
        let image: CGImage

        var scaleX: CGFloat { CGFloat(image.width) / frame.width }
        var scaleY: CGFloat { CGFloat(image.height) / frame.height }
    }

    let displays: [Display]

    func image(for rect: CGRect, retinaScale: Bool) -> CGImage? {
        let intersecting = displays.filter { !$0.frame.intersection(rect).isEmpty }
        guard !intersecting.isEmpty, rect.width > 0, rect.height > 0 else { return nil }

        let outputScale = retinaScale
            ? max(1, intersecting.map { max($0.scaleX, $0.scaleY) }.max() ?? 1)
            : 1
        let outputWidth = max(1, Int((rect.width * outputScale).rounded(.up)))
        let outputHeight = max(1, Int((rect.height * outputScale).rounded(.up)))

        guard let context = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: ImageUtils.outputColorSpace(for: intersecting.map(\.image)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .high

        for display in intersecting {
            let intersection = display.frame.intersection(rect)
            guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { continue }

            let sourceRect = CGRect(
                x: (intersection.minX - display.frame.minX) * display.scaleX,
                y: (display.frame.maxY - intersection.maxY) * display.scaleY,
                width: intersection.width * display.scaleX,
                height: intersection.height * display.scaleY
            ).integral
            guard let cropped = display.image.cropping(to: sourceRect) else { continue }

            let destinationRect = CGRect(
                x: (intersection.minX - rect.minX) * outputScale,
                y: (intersection.minY - rect.minY) * outputScale,
                width: intersection.width * outputScale,
                height: intersection.height * outputScale
            ).integral
            context.draw(cropped, in: destinationRect)
        }

        return context.makeImage()
    }
}

/// Keep drag direction across a move, even when the pointer hits a screen edge.
struct AreaDrag {
    private var anchor: CGPoint
    private var corner: CGPoint
    private var lastPointer: CGPoint
    var moving = false

    init(start: CGPoint) {
        anchor = start
        corner = start
        lastPointer = start
    }

    var rect: CGRect {
        CGRect(x: anchor.x, y: anchor.y, width: corner.x - anchor.x, height: corner.y - anchor.y).standardized
    }

    mutating func update(to point: CGPoint, within bounds: CGRect) {
        let dx = point.x - lastPointer.x
        let dy = point.y - lastPointer.y
        lastPointer = point
        if moving {
            let x = min(max(dx, bounds.minX - rect.minX), bounds.maxX - rect.maxX)
            let y = min(max(dy, bounds.minY - rect.minY), bounds.maxY - rect.maxY)
            anchor.x += x
            anchor.y += y
            corner.x += x
            corner.y += y
        } else {
            corner.x = min(max(corner.x + dx, bounds.minX), bounds.maxX)
            corner.y = min(max(corner.y + dy, bounds.minY), bounds.maxY)
        }
    }
}

final class AreaSelectorWindowController {
    /// A mouse press on the open area. Every move counts from where it began,
    /// so an edge that hit its limit waits for the pointer to come back.
    private struct Grab {
        let grip: AreaFrame.Grip
        let start: CGPoint
        let original: AreaFrame
    }

    private var overlayWindows: [NSWindow] = []
    private var overlayViews: [AreaSelectorOverlayView] = []
    private var overlayScreenFrames: [ObjectIdentifier: CGRect] = [:]
    private var overlayScreenScales: [ObjectIdentifier: CGFloat] = [:]
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var didFinish = false
    /// Set by `close()` so a snapshot still in flight never presents overlays
    /// for a selector that has already been torn down.
    private var didClose = false
    private var drag: AreaDrag?
    /// The area held open by Option, until it is captured or cancelled.
    private var area: AreaFrame?
    private var grab: Grab?
    /// What Return captures while nothing is drawn.
    private var lastArea: CGRect?
    private var earlyKeys: EarlyKeys?
    private var isTakingSnapshot = false
    /// Set when Return came while the snapshot was still being taken: how
    /// often anything had been pressed by then.
    private var pressesAtReturn: [UInt32]?
    /// How long after the shortcut such a Return still counts. Longer than the
    /// keys are held, because Snapper has taken it and it must do something.
    private static let patience: TimeInterval = 5
    private var displayBounds = CGRect.null
    private let completion: (AreaSelectionResult?) -> Void
    /// Screen contents captured before the overlays appear: drawn as the frozen
    /// backdrop when freezing, and the magnifier's pixel source either way.
    private var frozenSnapshot: FrozenScreenSnapshot?
    private var frozenWindows: [ScreenWindow] = []
    private var freezeScreen = false
    private var retinaScale = true
    private var focusRestorer: FocusRestorer?
    private let captureService = ScreenCaptureService()

    init(completion: @escaping (AreaSelectionResult?) -> Void) {
        self.completion = completion
    }

    /// `showsCursor` keeps the cursor of this moment in a frozen screen.
    /// `offersLastArea` lets Return capture the last area again.
    func show(
        freezeScreen: Bool,
        showMagnifier: Bool = false,
        retinaScale: Bool = true,
        showsCursor: Bool = false,
        offersLastArea: Bool = false
    ) {
        didFinish = false
        didClose = false
        self.freezeScreen = freezeScreen
        self.retinaScale = retinaScale
        focusRestorer = FocusRestorer.captureCurrentFocus()
        frozenSnapshot = nil
        installKeyMonitor()
        lastArea = offersLastArea ? LastArea.load()?.rect(on: LastArea.Screen.connected) : nil
        pressesAtReturn = nil

        guard freezeScreen || showMagnifier else {
            presentOverlays(showMagnifier: showMagnifier)
            return
        }

        isTakingSnapshot = true
        let start = ProcessInfo.processInfo.systemUptime
        // Whether or not Snapper seems active: it does while the palette has the
        // keyboard, which then goes back to the app in front.
        earlyKeys = EarlyKeys { [weak self] key in
            switch key {
            case .enter: self?.pressReturn()
            case .escape: self?.cancel()
            }
        }
        // Snapshot first, present after: once Snapper activates, the user's
        // window is drawn in its inactive state, and that is what the frozen
        // frame would show.
        Task { @MainActor [weak self] in
            guard let captureService = self?.captureService else { return }
            // Off the main thread, which has to stay free to release the keys.
            let windows = await Task.detached(priority: .userInitiated) { ScreenWindow.onScreen() }.value
            self?.frozenWindows = windows
            // Without a snapshot (e.g. no Screen Recording permission) the
            // selector still works, just unfrozen and without a magnifier.
            let snapshots = try? await captureService.captureDisplaySnapshots(showsCursor: showsCursor && freezeScreen)
            guard let self, !self.didFinish, !self.didClose else { return }
            self.isTakingSnapshot = false
            self.frozenSnapshot = snapshots.flatMap { self.makeFrozenSnapshot(from: $0) }
            // Anything pressed since says that they have moved on.
            if self.pressesAtReturn == Self.presses(), ProcessInfo.processInfo.systemUptime - start < Self.patience {
                self.repeatLastArea()
            } else {
                self.presentOverlays(showMagnifier: showMagnifier)
            }
        }
    }

    private func presentOverlays(showMagnifier: Bool) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            finish(with: nil)
            return
        }
        // Delay activation until the current event cycle finishes (for menu-triggered captures).
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.didFinish, !self.didClose else { return }
            self.focusRestorer?.takeFocus()
        }

        for screen in screens {
            let window = AreaSelectorWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false,
                screen: screen
            )
            // AppKit counts `contentRect` from the corner of `screen`, which puts it
            // off any display but the main one.
            window.setFrame(screen.frame, display: false)
            window.level = .init(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
            window.isOpaque = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = false
            window.acceptsMouseMovedEvents = true
            window.hasShadow = false
            // We manage the window lifetime via `overlayWindows`; avoid legacy release-on-close over-release.
            window.isReleasedWhenClosed = false

            let overlayView = AreaSelectorOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            overlayView.showsMagnifier = showMagnifier
            let screenSnapshot = frozenSnapshot?.displays.first(where: { $0.frame == screen.frame })
            overlayView.frozenImage = freezeScreen ? screenSnapshot?.image : nil
            overlayView.magnifierSource = screenSnapshot
            let overlayID = ObjectIdentifier(overlayView)
            displayBounds = displayBounds.union(screen.frame)
            overlayScreenFrames[overlayID] = screen.frame
            overlayScreenScales[overlayID] = max(1.0, screen.backingScaleFactor)

            window.contentView = overlayView
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(overlayView)
            overlayWindows.append(window)
            overlayViews.append(overlayView)
        }

        updateSelectionAcrossOverlays()
        installMouseMonitor()
    }

    func close() {
        didClose = true
        earlyKeys = nil
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        for window in overlayWindows {
            window.close()
        }
        // The crosshair must not outlive the selector, or a capture that
        // includes the cursor could show it.
        if !overlayWindows.isEmpty { NSCursor.arrow.set() }
        overlayWindows.removeAll()
        overlayViews.removeAll()
        overlayScreenFrames.removeAll()
        overlayScreenScales.removeAll()
        drag = nil
        area = nil
        grab = nil
        displayBounds = .null
        frozenSnapshot = nil
    }

    private func installKeyMonitor() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, !self.didFinish else { return event }
            if event.keyCode == 49, self.drag != nil { // Space
                self.drag?.moving = event.type == .keyDown
                return nil
            }
            if event.type == .keyDown, event.keyCode == 53 { // Escape
                self.cancel()
                return nil
            }
            if event.type == .keyDown, [36, 76].contains(event.keyCode), self.area != nil || self.lastArea != nil {
                if !event.isARepeat { self.pressReturn() }
                return nil
            }
            if event.type == .keyDown, self.area != nil {
                return self.adjust(with: event) ? nil : event
            }
            return event
        }
    }

    /// Escape drops an unfinished drag first, and otherwise closes the selector.
    private func cancel() {
        if drag != nil, area == nil {
            drag = nil
            updateSelectionAcrossOverlays()
        } else {
            finish(with: nil)
        }
    }

    /// Return captures the open area, or the last one with nothing drawn.
    private func pressReturn() {
        guard drag == nil, grab == nil else { return }
        if let area { select(area.rect) } else { repeatLastArea() }
    }

    /// Arrow keys move the open area and Option with an arrow key resizes it.
    /// Returns whether the key was one of these.
    private func adjust(with event: NSEvent) -> Bool {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let offset: CGPoint
        switch event.keyCode {
        case 123: offset = CGPoint(x: -step, y: 0)
        case 124: offset = CGPoint(x: step, y: 0)
        case 125: offset = CGPoint(x: 0, y: -step)
        case 126: offset = CGPoint(x: 0, y: step)
        default: return false
        }
        guard drag == nil, grab == nil else { return true }
        // Resizing keeps the top left corner where it is.
        let grip = event.modifierFlags.contains(.option) ? AreaFrame.Grip(x: 1, y: -1) : AreaFrame.Grip()
        area = area?.dragged(grip, by: offset, within: screens)
        updateSelectionAcrossOverlays()
        return true
    }

    private var screens: [CGRect] { Array(overlayScreenFrames.values) }

    private func repeatLastArea() {
        guard let lastArea, !didFinish else { return }
        guard !isTakingSnapshot else {
            pressesAtReturn = Self.presses()
            return
        }
        UserDefaults.standard.set(true, forKey: Constants.Keys.hasRepeatedArea)
        select(lastArea)
    }

    /// How often a key or mouse button has been pressed, in any app.
    private static func presses() -> [UInt32] {
        [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map {
            CGEventSource.counterForEventType(.combinedSessionState, eventType: $0)
        }
    }

    private func installMouseMonitor() {
        guard localMouseMonitor == nil else { return }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved]
        ) { [weak self] event in
            guard let self else { return event }
            if self.handleMouseEvent(event) {
                return nil
            }
            return event
        }
    }

    private func handleMouseEvent(_ event: NSEvent) -> Bool {
        guard isOverlayEvent(event), !didFinish else { return false }
        let screenPoint = screenPoint(for: event)

        switch event.type {
        case .leftMouseDown:
            if let area, let grip = area.grip(at: screenPoint) {
                grab = Grab(grip: grip, start: screenPoint, original: area)
                updateCursor(at: screenPoint)
                return true
            }
            drag = AreaDrag(start: screenPoint)
            updateSelectionAcrossOverlays()
            updateMagnifierAcrossOverlays(at: screenPoint)
            return true
        case .leftMouseDragged:
            if let grab {
                adjust(grab, to: screenPoint)
                updateMagnifierAcrossOverlays(at: grab.grip.resizes ? screenPoint : nil)
                return true
            }
            guard drag != nil else { return true }
            drag?.update(to: screenPoint, within: displayBounds)
            updateSelectionAcrossOverlays()
            updateMagnifierAcrossOverlays(at: screenPoint)
            return true
        case .leftMouseUp:
            if let grab {
                // A quick flick ends past the last drag event.
                adjust(grab, to: screenPoint)
                self.grab = nil
                updateMagnifierAcrossOverlays(at: nil)
                updateCursor(at: screenPoint)
                if event.clickCount == 2, let area, area == grab.original { select(area.rect) }
                return true
            }
            guard var completed = drag else { return true }
            completed.update(to: screenPoint, within: displayBounds)
            drag = nil

            if let part = AreaFrame.visiblePart(of: completed.rect, on: screens), AreaFrame.isLargeEnough(part) {
                // Drawing again while adjusting replaces the open area.
                if area == nil, !event.modifierFlags.contains(.option) {
                    select(completed.rect)
                    return true
                }
                area = AreaFrame(rect: completed.rect)
            }
            updateSelectionAcrossOverlays()
            if area != nil {
                updateMagnifierAcrossOverlays(at: nil)
                updateCursor(at: screenPoint)
            }
            return true
        case .mouseMoved:
            if area == nil {
                updateMagnifierAcrossOverlays(at: screenPoint)
            } else {
                updateCursor(at: screenPoint)
            }
            return true
        default:
            return false
        }
    }

    private func adjust(_ grab: Grab, to screenPoint: CGPoint) {
        let offset = CGPoint(x: screenPoint.x - grab.start.x, y: screenPoint.y - grab.start.y)
        area = grab.original.dragged(grab.grip, by: offset, within: screens)
        updateSelectionAcrossOverlays()
    }

    private func select(_ drawn: CGRect) {
        // Displays of different heights leave empty space beside each other.
        // An early Return comes before there are overlays to ask.
        let screens = overlayViews.isEmpty ? NSScreen.screens.map(\.frame) : self.screens
        guard let rect = AreaFrame.visiblePart(of: drawn, on: screens) else { return }
        overlayViews.forEach { $0.clear() }
        let frozenImage = freezeScreen ? frozenSnapshot?.image(for: rect, retinaScale: retinaScale) : nil
        finish(with: AreaSelectionResult(
            rect: rect,
            frozenImage: frozenImage,
            frozenWindows: frozenWindows,
            focusRestorer: focusRestorer
        ))
    }

    /// Shows what a press at `screenPoint` would do to the open area.
    private func updateCursor(at screenPoint: CGPoint) {
        guard let grip = grab?.grip ?? area?.grip(at: screenPoint) else { return NSCursor.crosshair.set() }
        guard grip.resizes else { return (grab == nil ? NSCursor.openHand : .closedHand).set() }
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition = switch (grip.x, grip.y) {
            case (-1, -1): .bottomLeft
            case (-1, 1): .topLeft
            case (1, -1): .bottomRight
            case (1, 1): .topRight
            case (-1, _): .left
            case (1, _): .right
            case (_, -1): .bottom
            default: .top
            }
            NSCursor.frameResize(position: position, directions: .all).set()
        } else {
            (grip.y == 0 ? NSCursor.resizeLeftRight : grip.x == 0 ? .resizeUpDown : .crosshair).set()
        }
    }

    private func isOverlayEvent(_ event: NSEvent) -> Bool {
        guard let window = event.window else { return false }
        return overlayWindows.contains { $0 === window }
    }

    private func screenPoint(for event: NSEvent) -> NSPoint {
        if let window = event.window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        return NSEvent.mouseLocation
    }

    private func updateSelectionAcrossOverlays() {
        // A click beside the open area leaves it as it is.
        let drawn = drag.map(\.rect).flatMap { area == nil || AreaFrame.isLargeEnough($0) ? $0 : nil }
        guard let globalRect = drawn ?? area?.rect else {
            clearSelectionAcrossOverlays()
            return
        }
        let hint = area != nil && drawn == nil ? "Arrow keys move it, Return captures" : nil
        let globalScale = retinaScale ? max(1.0, overlayViews.compactMap { overlayView in
            let overlayID = ObjectIdentifier(overlayView)
            guard let screenFrame = overlayScreenFrames[overlayID],
                  !screenFrame.intersection(globalRect).isEmpty,
                  let screenScale = overlayScreenScales[overlayID] else {
                return nil
            }
            return screenScale
        }.max() ?? 1.0) : 1
        let captured = AreaFrame.visiblePart(of: globalRect, on: screens) ?? globalRect
        let pixelSize = CGSize(width: captured.width * globalScale, height: captured.height * globalScale)

        for overlayView in overlayViews {
            guard let screenFrame = overlayScreenFrames[ObjectIdentifier(overlayView)] else { continue }
            let localRect = CGRect(
                x: globalRect.minX - screenFrame.minX,
                y: globalRect.minY - screenFrame.minY,
                width: globalRect.width,
                height: globalRect.height
            ).intersection(overlayView.bounds)
            overlayView.setSelectionRect(localRect.isNull ? nil : localRect, pixelSize: pixelSize, hint: hint)
        }
    }

    /// With nothing drawn, only the outline of the last area shows.
    private func clearSelectionAcrossOverlays() {
        let explains = !UserDefaults.standard.bool(forKey: Constants.Keys.hasRepeatedArea)
        for overlayView in overlayViews {
            overlayView.setSelectionRect(nil, pixelSize: nil)
            guard let lastArea, let screenFrame = overlayScreenFrames[ObjectIdentifier(overlayView)] else { continue }
            overlayView.showLastArea(
                lastArea.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY),
                hint: explains ? "Press Return to repeat this area" : nil
            )
        }
    }

    private func updateMagnifierAcrossOverlays(at screenPoint: NSPoint?) {
        for overlayView in overlayViews {
            guard let screenFrame = overlayScreenFrames[ObjectIdentifier(overlayView)] else { continue }
            overlayView.setMagnifierPointInScreen(screenPoint.flatMap { screenFrame.contains($0) ? $0 : nil })
        }
    }

    private func finish(with result: AreaSelectionResult?) {
        guard !didFinish else { return }
        didFinish = true
        earlyKeys?.release()
        // Avoid tearing down windows while AppKit is still dispatching the current mouse/key event.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.close()
            if result == nil {
                self.focusRestorer?.restore()
            }
            self.completion(result)
        }
    }

    /// Closes at once and answers as if Escape was pressed, even during a drag.
    func dismiss() {
        finish(with: nil)
    }

    /// Pairs each screen with its display's snapshot. Main thread only: reads
    /// `NSScreen` for the AppKit frames the overlays and magnifier work in.
    private func makeFrozenSnapshot(from snapshots: [ScreenCaptureService.DisplaySnapshot]) -> FrozenScreenSnapshot? {
        let displays = NSScreen.screens.compactMap { screen -> FrozenScreenSnapshot.Display? in
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let snapshot = snapshots.first(where: { $0.displayID == displayID }) else {
                return nil
            }
            return FrozenScreenSnapshot.Display(frame: screen.frame, image: snapshot.image)
        }
        return displays.isEmpty ? nil : FrozenScreenSnapshot(displays: displays)
    }
}

private final class AreaSelectorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
