import AppKit

/// Makes a locked pin grabbable while Command is held over it.
///
/// Nothing runs unless a pin is locked. Then every mouse movement says whether
/// Command is held, which needs no permission, so the answer is there before a
/// button goes down. A mouse at rest says nothing: macOS reports modifier keys
/// if Snapper has Accessibility, and otherwise their state is looked up, but
/// only while the mouse is on a locked pin.
final class LockedPinGrabber {
    private static let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseUp, .rightMouseUp, .flagsChanged]

    private let pins: () -> [PinnedScreenshotPanel]
    private var monitors: [Any] = []
    private var timer: Timer?
    private var heldSince: Date?

    init(pins: @escaping () -> [PinnedScreenshotPanel]) {
        self.pins = pins
    }

    deinit { stop() }

    /// Call when a pin is added, closed, locked or unlocked.
    func update() {
        guard pins().contains(where: \.isLocked) else { return stop() }
        if monitors.isEmpty {
            monitors = [
                NSEvent.addGlobalMonitorForEvents(matching: Self.events) { [weak self] _ in self?.check() },
                NSEvent.addLocalMonitorForEvents(matching: Self.events) { [weak self] event in
                    self?.check()
                    return event
                },
            ].compactMap { $0 }
        }
        check()
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        stopTimer()
        heldSince = nil
    }

    private func check() {
        let isHeld = NSEvent.modifierFlags.contains(.command)
        let mouse = NSEvent.mouseLocation
        let locked = pins().filter(\.isLocked)
        // A drag keeps the pin it started on, and one from another app
        // doesn't get caught by a pin on its way.
        if NSEvent.pressedMouseButtons == 0 {
            heldSince = isHeld ? heldSince ?? Date() : nil
            // Not for the moment that ⌘C takes.
            let showsLock = heldSince.map { Date().timeIntervalSince($0) > 0.2 } ?? false
            for pin in locked {
                pin.isGrabbed = isHeld && pin.frame.contains(mouse)
                pin.showsLock = pin.isGrabbed && showsLock
            }
        }
        // A grabbed pin gets the mouse itself, and the release of Command can
        // go unreported, so look until it is over.
        let isUnsure = isHeld || heldSince != nil
            || locked.contains { $0.frame.contains(mouse) } && !PermissionChecker.isAccessibilityGranted()
        isUnsure ? startTimer() : stopTimer()
    }

    private func startTimer() {
        guard timer == nil else { return }
        // Quicker than letting go of a key and clicking.
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 0.005
        // Also while a pin is dragged or its menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
