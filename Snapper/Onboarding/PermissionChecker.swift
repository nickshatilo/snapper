import AppKit
import ScreenCaptureKit

enum PermissionChecker {
    private static var lastScreenRecordingPromptAt: Date = .distantPast
    private static let screenRecordingPromptCooldown: TimeInterval = 10

    static func isAccessibilityGranted() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibility() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func isScreenCaptureGranted() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenCapture() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    static func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    static func openKeyboardShortcutSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts")!
        NSWorkspace.shared.open(url)
    }

    static func openInputMonitoringSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
        NSWorkspace.shared.open(url)
    }

    /// Quits and opens Snapper again, which can be what a newly granted
    /// Screen Recording permission needs. Quitting can take a while or be
    /// cancelled, so nothing is started until it is certain. A second copy
    /// would close itself while this one runs, so that then waits for it to end.
    static func reopenSnapper() {
        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                "-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; open \"$1\"",
                "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath,
            ]
            try? process.run()
        }
        NSApp.terminate(nil)
        // Only reached when quitting was cancelled.
        NotificationCenter.default.removeObserver(token)
    }

    /// Setup says what is missing in its own window. Returns false when it
    /// isn't there to do that.
    @MainActor static var setupHandlesDeniedScreenRecording: (() -> Bool)?

    @MainActor
    static func promptForScreenRecordingInSettings() {
        if setupHandlesDeniedScreenRecording?() == true { return }
        let now = Date()
        guard now.timeIntervalSince(lastScreenRecordingPromptAt) >= screenRecordingPromptCooldown else {
            return
        }
        lastScreenRecordingPromptAt = now

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Screen Recording Permission Required"
        alert.informativeText = "Enable Screen Recording for Snapper in System Settings > Privacy & Security > Screen Recording, then relaunch Snapper. If you recently reinstalled or changed signing, macOS may require granting it again."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openScreenRecordingSettings()
        }
    }
}
