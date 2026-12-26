import AppKit
import Carbon.HIToolbox

final class HotkeyManager {
    private let appState: AppState
    private var eventTap: HotkeyEventTap?
    private var permissionRetryTimer: Timer?
    private var carbonHandlerRef: EventHandlerRef?
    private var carbonHotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var carbonHotkeyActionsByID: [UInt32: HotkeyAction] = [:]
    /// Shortcuts another app holds too, which Carbon may never deliver here.
    private var contestedActions: Set<HotkeyAction> = []
    private var fallbackGlobalMonitor: Any?
    private var fallbackLocalMonitor: Any?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    /// Kept because an observation ends with the defaults object it watches.
    private let systemShortcutDefaults = UserDefaults(suiteName: "com.apple.symbolichotkeys")
    private var systemShortcutsObservation: NSKeyValueObservation?
    /// Enabled macOS shortcuts. Cached because listing them takes several
    /// milliseconds.
    private var systemShortcuts: Set<HotkeyBinding> = []
    private var hasShownEventTapFailurePrompt = false
    private var permissionRetryCount = 0
    private let maxPermissionRetries = 40
    private let carbonSignature = OSType(0x534E5052) // "SNPR"

    /// Current user bindings, kept in sync with AppState.
    private var bindings: [HotkeyAction: HotkeyBinding] = [:]
    /// Guards against the same physical key press being delivered through two
    /// paths at once (event tap + Carbon, or Carbon + NSEvent fallback).
    private var lastDispatched: (action: HotkeyAction, at: Date)?

    /// Also called when permission or macOS's own shortcuts may have changed,
    /// because that too can leave the app without a working shortcut.
    var onBindingsReloaded: (() -> Void)?

    /// An installed tap with no capture bindings cannot replace the menu.
    /// Without a tap, count only the shortcuts Carbon actually registered and
    /// neither macOS nor another app takes first.
    var hasActiveGlobalHotkeys: Bool {
        if let eventTap {
            return eventTap.isEnabled && Self.hasCaptureShortcut(bindings.keys)
        }
        return Self.hasCaptureShortcut(carbonHotkeyActionsByID.values.filter {
            !isTakenBySystem($0) && !contestedActions.contains($0)
        })
    }

    static func hasCaptureShortcut(_ actions: some Sequence<HotkeyAction>) -> Bool {
        actions.contains { $0 == .allInOneHUD || $0.captureMode != nil }
    }

    init(appState: AppState) {
        self.appState = appState
        self.bindings = appState.hotkeyBindings
        observe(.default, .hotkeyBindingsChanged) { $0.reloadBindings() }
        // Nothing polls the tap while it works. These are the moments it can
        // be lost, or become needed, without the tap itself being told.
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { $0.recheckSoon() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification) { $0.recheckSoon() }
        // Undocumented; sent when any app's Accessibility permission changes.
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.accessibility.api")) { $0.recheckSoon() }
        systemShortcutsObservation = systemShortcutDefaults?.observe(\.AppleSymbolicHotKeys) { [weak self] _, _ in
            self?.recheckSoon()
        }
    }

    deinit {
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
        stop()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ handler: @escaping (HotkeyManager) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { handler(self) }
        }
        observers.append((center, token))
    }

    func start() {
        bindings = appState.hotkeyBindings
        if carbonHandlerRef == nil {
            systemShortcuts = Self.currentSystemShortcuts()
            installCarbonHotkeys()
        }
        updateEventTap()
    }

    func stop() {
        stopPermissionRetry()
        removeEventTap()
        removeFallbackMonitors()
        unregisterCarbonHotkeys()
    }

    private func reloadBindings() {
        bindings = appState.hotkeyBindings
        if carbonHandlerRef != nil {
            unregisterCarbonHotkeyRefs()
            registerCarbonHotkeys()
        }
        eventTap?.setBindings(bindings)
        updateEventTap()
        onBindingsReloaded?()
    }

    /// Waits a moment, because macOS announces permission and shortcut changes
    /// slightly before they can be read back.
    private func recheckSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.systemShortcuts = Self.currentSystemShortcuts()
            self.updateEventTap()
            self.onBindingsReloaded?()
        }
    }

    // MARK: - Dispatch

    /// Called from the main thread and the event tap's.
    private func press(_ action: HotkeyAction) {
        // Timed here: presses can pile up while the main thread is busy.
        let now = Date()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // While a shortcut is being recorded, hand bound combos to the
            // recorder (so it can report the conflict) instead of acting.
            if let recorder = HotkeyRecorderNSView.activeRecorder {
                if let binding = self.bindings[action] {
                    recorder.receiveInterceptedBinding(binding)
                }
                return
            }
            if let last = self.lastDispatched,
               last.action == action,
               now.timeIntervalSince(last.at) < 0.25 {
                return
            }
            self.lastDispatched = (action, now)

            switch action {
            case .allInOneHUD:
                NotificationCenter.default.post(name: .showAllInOneHUD, object: nil)
            case .toggleDesktopIcons:
                DesktopIconsHelper.toggle()
            default:
                if let mode = action.captureMode {
                    NotificationCenter.default.post(name: .startCapture, object: mode)
                }
            }
        }
    }

    // MARK: - Event tap (only for shortcuts Carbon can't deliver)

    private func isTakenBySystem(_ action: HotkeyAction) -> Bool {
        bindings[action].map(systemShortcuts.contains) ?? false
    }

    /// Carbon costs other apps nothing, but macOS's own shortcuts win over it
    /// and it can refuse a combination.
    private var needsEventTap: Bool {
        carbonHotKeyRefs.count < bindings.count || !contestedActions.isEmpty
            || bindings.keys.contains(where: isTakenBySystem)
    }

    private func updateEventTap() {
        guard needsEventTap else {
            removeEventTap()
            removeFallbackMonitors()
            stopPermissionRetry()
            return
        }

        let isAllowed = PermissionChecker.isAccessibilityGranted()
        if let eventTap {
            eventTap.enable()
            if !isAllowed || !eventTap.isEnabled {
                removeEventTap()
            }
        }
        if eventTap == nil, isAllowed {
            installEventTap()
        }

        if eventTap == nil {
            installFallbackMonitorsIfNeeded()
            startPermissionRetry()
        } else {
            removeFallbackMonitors()
            stopPermissionRetry()
        }
    }

    private func startPermissionRetry() {
        guard permissionRetryTimer == nil else { return }
        permissionRetryCount = 0
        permissionRetryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            self.permissionRetryCount += 1
            if self.permissionRetryCount >= self.maxPermissionRetries {
                timer.invalidate()
                self.permissionRetryTimer = nil
                return
            }
            self.updateEventTap()
        }
    }

    private func stopPermissionRetry() {
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
    }

    private func installEventTap() {
        let tap = HotkeyEventTap(
            bindings: bindings,
            onPress: { [weak self] in self?.press($0) },
            onDisabled: { [weak self] in self?.recheckSoon() }
        )
        if tap.start() {
            eventTap = tap
            return
        }

        print("Failed to create CGEvent tap")
        guard !hasShownEventTapFailurePrompt else { return }
        hasShownEventTapFailurePrompt = true
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Hotkeys Need Input Monitoring"
            alert.informativeText = "Snapper couldn't install global hotkeys. Enable Snapper in Privacy & Security > Input Monitoring, then relaunch Snapper."
            alert.addButton(withTitle: "Open Settings")
            alert.addButton(withTitle: "Cancel")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                PermissionChecker.openInputMonitoringSettings()
            }
        }
    }

    private func removeEventTap() {
        eventTap?.stop()
        eventTap = nil
    }

    private static func currentSystemShortcuts() -> Set<HotkeyBinding> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let entries = list?.takeRetainedValue() as? [[String: Any]] else {
            // Assume the usual screenshot keys, so the tap still guards them.
            return Set(HotkeyBinding.defaultBindings.values)
        }
        return enabledShortcuts(in: entries)
    }

    static func enabledShortcuts(in entries: [[String: Any]]) -> Set<HotkeyBinding> {
        Set(entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let keyCode = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else {
                return nil
            }
            // F keys and arrows always carry the Fn bit. On any other key it
            // means Fn is held, which a Snapper shortcut never asks for.
            let alwaysHasFn = keyCode >= kVK_F5 || [kVK_F17, kVK_F18, kVK_F19, kVK_F20].contains(keyCode)
            guard alwaysHasFn || modifiers & kEventKeyModifierFnMask == 0 else { return nil }
            return HotkeyBinding(keyCode: keyCode, modifiers: cgEventFlags(fromCarbon: modifiers))
        })
    }

    private static func cgEventFlags(fromCarbon modifiers: Int) -> CGEventFlags {
        var result = CGEventFlags()
        if modifiers & cmdKey != 0 { result.insert(.maskCommand) }
        if modifiers & shiftKey != 0 { result.insert(.maskShift) }
        if modifiers & optionKey != 0 { result.insert(.maskAlternate) }
        if modifiers & controlKey != 0 { result.insert(.maskControl) }
        return result
    }

    // MARK: - Carbon hotkeys

    private func installCarbonHotkeys() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: OSType(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetEventDispatcherTarget(),
            carbonHotkeyCallback,
            1,
            &eventType,
            selfPtr,
            &carbonHandlerRef
        )

        guard installStatus == noErr else {
            print("Failed to install Carbon hotkey handler: \(installStatus)")
            carbonHandlerRef = nil
            return
        }

        registerCarbonHotkeys()
    }

    private func registerCarbonHotkeys() {
        var nextID: UInt32 = 1
        for (action, binding) in bindings.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: carbonSignature, id: nextID)
            func register(_ options: OptionBits) -> OSStatus {
                RegisterEventHotKey(
                    UInt32(binding.keyCode),
                    carbonModifiers(from: binding.modifiers),
                    hotKeyID,
                    GetEventDispatcherTarget(),
                    options,
                    &hotKeyRef
                )
            }
            // A shared registration succeeds even when another app owns the
            // keys and Snapper would never hear them. Only an exclusive one
            // says so.
            var status = register(OptionBits(kEventHotKeyExclusive))
            if status != noErr {
                contestedActions.insert(action)
                status = register(0)
            }

            if status == noErr, let hotKeyRef {
                carbonHotKeyRefs[nextID] = hotKeyRef
                carbonHotkeyActionsByID[nextID] = action
            } else {
                print("Failed to register Carbon hotkey for \(action): \(status)")
            }
            nextID += 1
        }
    }

    private func carbonModifiers(from flags: CGEventFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.maskCommand) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.maskShift) { modifiers |= UInt32(shiftKey) }
        if flags.contains(.maskAlternate) { modifiers |= UInt32(optionKey) }
        if flags.contains(.maskControl) { modifiers |= UInt32(controlKey) }
        return modifiers
    }

    private func unregisterCarbonHotkeyRefs() {
        for (_, hotKeyRef) in carbonHotKeyRefs {
            UnregisterEventHotKey(hotKeyRef)
        }
        carbonHotKeyRefs.removeAll()
        carbonHotkeyActionsByID.removeAll()
        contestedActions.removeAll()
    }

    private func unregisterCarbonHotkeys() {
        unregisterCarbonHotkeyRefs()

        if let carbonHandlerRef {
            RemoveEventHandler(carbonHandlerRef)
            self.carbonHandlerRef = nil
        }
    }

    fileprivate func handleCarbonHotkeyEvent(_ event: EventRef?) {
        guard let event else { return }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )

        guard status == noErr, hotKeyID.signature == carbonSignature else { return }
        guard let action = carbonHotkeyActionsByID[hotKeyID.id] else { return }
        press(action)
    }

    // MARK: - NSEvent fallback (no Accessibility permission)

    private func installFallbackMonitorsIfNeeded() {
        if fallbackGlobalMonitor == nil {
            fallbackGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleFallbackHotkey(event)
            }
        }
        if fallbackLocalMonitor == nil {
            fallbackLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleFallbackHotkey(event)
                return event
            }
        }
    }

    private func removeFallbackMonitors() {
        if let fallbackGlobalMonitor {
            NSEvent.removeMonitor(fallbackGlobalMonitor)
            self.fallbackGlobalMonitor = nil
        }
        if let fallbackLocalMonitor {
            NSEvent.removeMonitor(fallbackLocalMonitor)
            self.fallbackLocalMonitor = nil
        }
    }

    private func handleFallbackHotkey(_ event: NSEvent) {
        // Key repeats must not re-fire a held shortcut; while recording, the
        // recorder's own monitor receives the key instead.
        if event.isARepeat || HotkeyRecorderNSView.activeRecorder != nil {
            return
        }

        // Handle every binding here rather than deferring to Carbon: the
        // system-reserved screenshot shortcuts (⌘⇧3/⌘⇧4) never reach
        // RegisterEventHotKey handlers, and press() dedups the rest.
        let flags = cgEventFlags(from: event.modifierFlags)
        guard let action = bindings.first(where: {
            $0.value.matches(keyCode: Int(event.keyCode), flags: flags)
        })?.key else { return }
        press(action)
    }

    private func cgEventFlags(from flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var result = CGEventFlags()
        if flags.contains(.command) { result.insert(.maskCommand) }
        if flags.contains(.shift) { result.insert(.maskShift) }
        if flags.contains(.option) { result.insert(.maskAlternate) }
        if flags.contains(.control) { result.insert(.maskControl) }
        return result
    }
}

private func carbonHotkeyCallback(
    handler: EventHandlerCallRef?,
    event: EventRef?,
    userInfo: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userInfo else { return OSStatus(eventNotHandledErr) }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
    manager.handleCarbonHotkeyEvent(event)
    return noErr
}

private extension UserDefaults {
    /// Named after its key, which is what makes it observable.
    @objc dynamic var AppleSymbolicHotKeys: [String: Any]? {
        dictionary(forKey: "AppleSymbolicHotKeys")
    }
}
