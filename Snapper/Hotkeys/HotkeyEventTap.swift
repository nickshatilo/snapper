import CoreGraphics
import Foundation
import os

/// Swallows bound shortcuts before macOS or another app can act on them.
///
/// Every key typed in any app waits for this tap, so it runs on a thread of
/// its own where work on the main thread can't hold up typing.
final class HotkeyEventTap {
    private let bindings: OSAllocatedUnfairLock<[HotkeyAction: HotkeyBinding]>
    /// Both are called on the tap's thread.
    private let onPress: (HotkeyAction) -> Void
    private let onDisabled: () -> Void
    // Written once in start(), before the tap's thread runs.
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?

    init(
        bindings: [HotkeyAction: HotkeyBinding],
        onPress: @escaping (HotkeyAction) -> Void,
        onDisabled: @escaping () -> Void
    ) {
        self.bindings = OSAllocatedUnfairLock(initialState: bindings)
        self.onPress = onPress
        self.onDisabled = onDisabled
    }

    var isEnabled: Bool {
        port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    func setBindings(_ newBindings: [HotkeyAction: HotkeyBinding]) {
        bindings.withLock { $0 = newBindings }
    }

    /// Returns false when macOS refuses the tap.
    func start() -> Bool {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
            callback: hotkeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return false
        }
        self.port = port

        let ready = DispatchSemaphore(value: 0)
        // The thread keeps self alive for the callback until stop().
        let thread = Thread { [self] in
            CFRunLoopAddSource(
                CFRunLoopGetCurrent(),
                CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0),
                .commonModes
            )
            runLoop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopRun()
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        thread.name = "Snapper hotkeys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        guard let runLoop else { return }
        // A plain CFRunLoopStop is lost if the loop hasn't started yet.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(runLoop)
    }

    func enable() {
        guard let port, !CGEvent.tapIsEnabled(tap: port) else { return }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// Whether to swallow the event.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            enable()
            onDisabled()
            return false
        }
        guard type == .keyDown else { return false }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let action = bindings.withLock { bindings in
            bindings.first { $0.value.matches(keyCode: keyCode, flags: flags) }?.key
        }
        guard let action else { return false }
        // Repeats of a held shortcut are swallowed too, but must not fire it.
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            onPress(action)
        }
        return true
    }
}

private func hotkeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<HotkeyEventTap>.fromOpaque(userInfo).takeUnretainedValue()
    // Only the main thread's run loop drains autoreleased objects by itself.
    let swallow = autoreleasepool { tap.handle(type, event) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
