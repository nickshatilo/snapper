import AppKit

/// Unlocks every pin from the menu bar, for people who can't hold Command over
/// one, such as VoiceOver users. Only there while a pin is locked.
final class UnlockPinsMenuItem: NSMenuItem {
    private var observer: NSObjectProtocol?

    init() {
        super.init(title: "", action: #selector(unlock), keyEquivalent: "")
        target = self
        observer = NotificationCenter.default.addObserver(
            forName: .lockedPinsChanged, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
        refresh()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func refresh() {
        title = PinnedScreenshotManager.lockedPinCount > 1 ? "Unlock All Pins" : "Unlock Pin"
        isHidden = PinnedScreenshotManager.lockedPinCount == 0
    }

    @objc private func unlock() {
        NotificationCenter.default.post(name: .unlockPins, object: nil)
    }
}
