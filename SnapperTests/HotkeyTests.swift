import Carbon.HIToolbox
import XCTest
@testable import Snapper

final class HotkeyTests: XCTestCase {
    func testOnlyEnabledSystemShortcutsCountAsTaken() {
        func entry(_ keyCode: Int, _ modifiers: Int, enabled: Bool) -> [String: Any] {
            [
                kHISymbolicHotKeyCode as String: keyCode,
                kHISymbolicHotKeyModifiers as String: modifiers,
                kHISymbolicHotKeyEnabled as String: enabled,
            ]
        }
        let taken = HotkeyManager.enabledShortcuts(in: [
            entry(kVK_ANSI_3, cmdKey | shiftKey, enabled: true),
            entry(kVK_ANSI_4, cmdKey | shiftKey, enabled: false),
            entry(kVK_ANSI_5, cmdKey | shiftKey | controlKey, enabled: true),
            entry(kVK_ANSI_R, controlKey | kEventKeyModifierFnMask, enabled: true),
            entry(kVK_F2, controlKey | kEventKeyModifierFnMask, enabled: true),
        ])
        XCTAssertEqual(taken, [
            HotkeyBinding(keyCode: kVK_ANSI_3, modifiers: [.maskCommand, .maskShift]),
            HotkeyBinding(keyCode: kVK_ANSI_5, modifiers: [.maskCommand, .maskShift, .maskControl]),
            HotkeyBinding(keyCode: kVK_F2, modifiers: [.maskControl]),
        ])
    }

    /// Hands events straight to the tap's logic; nothing is posted.
    func testTapSwallowsOnlyBoundShortcutsAndFiresOncePerPress() throws {
        var pressed: [HotkeyAction] = []
        let tap = HotkeyEventTap(
            bindings: HotkeyBinding.defaultBindings,
            onPress: { pressed.append($0) },
            onDisabled: {}
        )
        func swallows(_ keyCode: Int, _ flags: CGEventFlags, isRepeat: Bool = false) throws -> Bool {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true))
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
            return tap.handle(.keyDown, event)
        }

        XCTAssertFalse(try swallows(kVK_ANSI_4, []))
        XCTAssertFalse(try swallows(kVK_ANSI_4, [.maskCommand, .maskShift, .maskControl]))
        XCTAssertTrue(try swallows(kVK_ANSI_4, [.maskCommand, .maskShift]))
        XCTAssertTrue(try swallows(kVK_ANSI_4, [.maskCommand, .maskShift], isRepeat: true))
        XCTAssertEqual(pressed, [.captureArea])

        tap.setBindings([.ocrCapture: HotkeyBinding(keyCode: kVK_ANSI_2, modifiers: [.maskCommand])])
        XCTAssertFalse(try swallows(kVK_ANSI_4, [.maskCommand, .maskShift]))
        XCTAssertTrue(try swallows(kVK_ANSI_2, [.maskCommand]))
        XCTAssertEqual(pressed, [.captureArea, .ocrCapture])
    }
}
