import AppKit

/// A panel that takes the keyboard only when someone asks for it, by clicking
/// it or through `takeKeyboard()`, and only until it loses it again.
///
/// When any of Snapper's windows closes, AppKit gives the keyboard to another
/// one that can have it. A panel that always could would take every key from
/// the app in front, without anyone having asked for it.
class FloatingPanel: NSPanel {
    private var isInvited = false

    override var canBecomeKey: Bool { isInvited }
    override var canBecomeMain: Bool { false }

    func takeKeyboard() {
        isInvited = true
        makeKeyAndOrderFront(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown else { return super.sendEvent(event) }
        isInvited = true
        super.sendEvent(event)
        // Not every click gives a window the keyboard.
        isInvited = isKeyWindow
    }

    override func resignKey() {
        super.resignKey()
        isInvited = false
    }
}
