import AppKit
import Carbon.HIToolbox

/// Catches Return while the area selector is opening. Until Snapper is the
/// active app the key would go to the app in front, where it could send a
/// half-written message.
final class EarlyReturnKey {
    /// Not the one HotkeyManager uses.
    private static let signature = OSType(0x534E_5254) // "SNRT"
    private let action: () -> Void
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var activation: NSObjectProtocol?

    /// Nil when Snapper already gets the keyboard, or when Return is still
    /// down from choosing Area in the palette and would repeat into this.
    init?(action: @escaping () -> Void) {
        guard !NSApp.isActive, !CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Return)) else { return nil }
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            // Everything else belongs to the shortcuts people set.
            guard let context, id.signature == EarlyReturnKey.signature else { return OSStatus(eventNotHandledErr) }
            Unmanaged<EarlyReturnKey>.fromOpaque(context).takeUnretainedValue().action()
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        RegisterEventHotKey(
            UInt32(kVK_Return), 0, EventHotKeyID(signature: Self.signature, id: 1), GetEventDispatcherTarget(), 0, &hotKey
        )
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.stop() }
    }

    deinit { stop() }

    private func stop() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        if let activation { NotificationCenter.default.removeObserver(activation) }
        hotKey = nil
        handler = nil
        activation = nil
    }
}
