import AppKit

/// Makes a locked pin grabbable while Command is held over it.
///
/// Nothing runs unless a pin is locked. Then macOS only reports modifier keys,
/// which it does with the Accessibility permission Snapper's shortcuts use.
/// Without it, their state is looked up ten times a second, which needs none.
final class LockedPinGrabber {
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
        guard monitors.isEmpty, timer == nil else { return }
        guard PermissionChecker.isAccessibilityGranted() else { return poll(every: 0.1) }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] _ in self?.check() },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.check()
                return event
            },
        ].compactMap { $0 }
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        timer?.invalidate()
        timer = nil
        heldSince = nil
    }

    private func poll(every interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = interval / 4
        // Also while a pin is dragged or its menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        let isHeld = NSEvent.modifierFlags.contains(.command)
        // A drag keeps the pin it started on, and one from another app
        // doesn't get caught by a pin on its way.
        if NSEvent.pressedMouseButtons == 0 {
            heldSince = isHeld ? heldSince ?? Date() : nil
            // Not for the moment that ⌘C takes.
            let showsLock = heldSince.map { Date().timeIntervalSince($0) > 0.2 } ?? false
            let mouse = NSEvent.mouseLocation
            for pin in pins() where pin.isLocked {
                pin.isGrabbed = isHeld && pin.frame.contains(mouse)
                pin.showsLock = pin.isGrabbed && showsLock
            }
        }
        // The mouse can reach a pin after Command was pressed, and the
        // release can go unreported, so look for both until it is over.
        guard !monitors.isEmpty else { return }
        if !isHeld, heldSince == nil {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            poll(every: 0.05)
        }
    }
}
