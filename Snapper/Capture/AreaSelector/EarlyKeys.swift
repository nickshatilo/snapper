import AppKit
import Carbon.HIToolbox

/// Holds Return and Escape for Snapper while the screen freezes. Until the
/// selector has the keyboard they would go to the app in front, where Return
/// could send a half-written message.
///
/// They are taken from every app, so never for long: until `release()`, just
/// after Snapper becomes active or `limit`, whichever comes first.
final class EarlyKeys {
    enum Key: Int {
        case enter = 36
        case escape = 53
    }

    static let limit: TimeInterval = 1.5

    private let hold: (Key, @escaping () -> Void) -> () -> Void
    private let pressed: (Key) -> Void
    private var releases: [() -> Void] = []
    private var timers: [Timer] = []
    private var activation: NSObjectProtocol?

    /// `hold` takes a key and returns what gives it back. `keyUps` counts the
    /// keys let go so far, in any app.
    init(
        limit: TimeInterval = EarlyKeys.limit,
        isEnterDown: () -> Bool = { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(Key.enter.rawValue)) },
        keyUps: @escaping () -> UInt32 = { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp) },
        hold: @escaping (Key, @escaping () -> Void) -> () -> Void = HeldKey.hold,
        pressed: @escaping (Key) -> Void
    ) {
        self.hold = hold
        self.pressed = pressed
        take(.escape) { true }
        // Return may still be down from choosing Area in the palette. That press
        // isn't meant for this, but the next one is, however soon it comes.
        let keyUpsBefore = isEnterDown() ? keyUps() : nil
        take(.enter) { keyUps() != keyUpsBefore }
        schedule(after: limit) { [weak self] in self?.release() }
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // A key pressed just before is still on its way here as a held one,
            // and would be lost if it were given back at once.
            self?.schedule(after: 0.25) { self?.release() }
        }
    }

    deinit { release() }

    func release() {
        timers.forEach { $0.invalidate() }
        timers = []
        releases.forEach { $0() }
        releases = []
        if let activation { NotificationCenter.default.removeObserver(activation) }
        activation = nil
    }

    private func take(_ key: Key, when isNewPress: @escaping () -> Bool) {
        releases.append(hold(key) { [weak self] in
            if isNewPress() { self?.pressed(key) }
        })
    }

    private func schedule(after interval: TimeInterval, _ action: @escaping () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in action() }
        // Also while a menu is open or a window is dragged.
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }
}

/// One key taken from every app until it is released or freed.
private final class HeldKey {
    /// Not the one HotkeyManager uses.
    private static let signature = OSType(0x534E_4B59) // "SNKY"
    private let id: UInt32
    private let action: () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    static func hold(_ key: EarlyKeys.Key, action: @escaping () -> Void) -> () -> Void {
        let held = HeldKey(key, action: action)
        return { held.release() }
    }

    private init(_ key: EarlyKeys.Key, action: @escaping () -> Void) {
        id = UInt32(key.rawValue)
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let key = Unmanaged<HeldKey>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            // Everything else belongs to the shortcuts people set.
            guard id.signature == HeldKey.signature, id.id == key.id else { return OSStatus(eventNotHandledErr) }
            key.action()
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        RegisterEventHotKey(id, 0, EventHotKeyID(signature: Self.signature, id: id), GetEventDispatcherTarget(), 0, &hotKey)
    }

    deinit { release() }

    private func release() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
