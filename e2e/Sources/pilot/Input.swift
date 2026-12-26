import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// The real mouse and keyboard, as every app sees them. Points count down from
/// the top left of the main display.
enum Input {
    private static let source = CGEventSource(stateID: .hidSystemState)

    static func press(_ key: Int, _ modifiers: CGEventFlags = []) { hold(key, modifiers, seconds: 0.03) }

    /// Holds a key down, repeating as a keyboard does after half a second.
    static func hold(_ key: Int, _ modifiers: CGEventFlags = [], seconds: Double) {
        let held: [(CGEventFlags, Int)] = [
            (.maskControl, kVK_Control), (.maskAlternate, kVK_Option), (.maskShift, kVK_Shift), (.maskCommand, kVK_Command),
        ].filter { modifiers.contains($0.0) }
        var flags: CGEventFlags = []
        for (flag, code) in held {
            flags.insert(flag)
            post(code, down: true, flags)
        }
        post(key, down: true, flags)
        let end = Date().addingTimeInterval(seconds)
        pause(min(seconds, 0.5))
        while Date() < end {
            post(key, down: true, flags, isRepeat: true)
            pause(0.07)
        }
        post(key, down: false, flags)
        for (flag, code) in held.reversed() {
            flags.remove(flag)
            post(code, down: false, flags)
        }
    }

    static func type(_ text: String) {
        for character in text {
            var units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                event?.post(tap: .cghidEventTap)
            }
            pause(0.02)
        }
    }

    static func move(to point: CGPoint) { mouse(.mouseMoved, point) }

    static func click(_ point: CGPoint, count: Int = 1) {
        move(to: point)
        pause(0.05)
        for index in 1...count {
            mouse(.leftMouseDown, point, clicks: index)
            pause(0.03)
            mouse(.leftMouseUp, point, clicks: index)
            pause(0.05)
        }
    }

    static func rightClick(_ point: CGPoint) {
        move(to: point)
        pause(0.05)
        mouse(.rightMouseDown, point, button: .right)
        pause(0.03)
        mouse(.rightMouseUp, point, button: .right)
    }

    /// Turns the wheel where the mouse is. Below zero shows what is further down.
    static func scroll(_ points: Int32) {
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    /// Drags in steps, as a hand does; `hold` waits before letting go, which
    /// drops into other apps need. `option` holds that key while letting go.
    /// Returns when the button was released.
    @discardableResult
    static func drag(from start: CGPoint, to end: CGPoint, steps: Int = 20, hold: Double = 0.05, option: Bool = false) -> Date {
        move(to: start)
        pause(0.1)
        mouse(.leftMouseDown, start)
        pause(0.05)
        for step in 1...steps {
            let part = CGFloat(step) / CGFloat(steps)
            // Whole points only: the last one has to be exactly `end`.
            mouse(.leftMouseDragged, CGPoint(
                x: (start.x + (end.x - start.x) * part).rounded(), y: (start.y + (end.y - start.y) * part).rounded()
            ))
            pause(0.012)
        }
        if option { post(kVK_Option, down: true, .maskAlternate) }
        pause(hold)
        mouse(.leftMouseUp, end, flags: option ? .maskAlternate : [])
        let released = Date()
        if option { post(kVK_Option, down: false, []) }
        return released
    }

    /// Drags so fast that the last stretch comes only with letting go.
    static func flick(from start: CGPoint, to end: CGPoint) {
        move(to: start)
        pause(0.1)
        mouse(.leftMouseDown, start)
        pause(0.05)
        mouse(.leftMouseDragged, CGPoint(x: ((start.x + end.x) / 2).rounded(), y: ((start.y + end.y) / 2).rounded()))
        mouse(.leftMouseUp, end)
        pause(0.05)
    }

    static func pause(_ seconds: Double) { usleep(useconds_t(seconds * 1_000_000)) }

    private static func post(_ key: Int, down: Bool, _ flags: CGEventFlags, isRepeat: Bool = false) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
        if isRepeat { event?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        pause(0.01)
    }

    private static func mouse(
        _ type: CGEventType, _ point: CGPoint, clicks: Int = 1, button: CGMouseButton = .left, flags: CGEventFlags = []
    ) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event?.flags.formUnion(flags)
        event?.post(tap: .cghidEventTap)
    }
}
