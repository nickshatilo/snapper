import SwiftUI

struct OnboardingView: View {
    @Environment(AppState.self) private var appState
    @State private var showShortcuts = false
    @State private var accessibilityGranted = false
    @State private var screenCaptureGranted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(showShortcuts ? "Your shortcuts" : "Set up Snapper")
                        .font(.title.bold())
                    Text(showShortcuts ? "Change these anytime in Settings → Shortcuts."
                         : "Screenshots and text recognition stay on your Mac.")
                        .foregroundStyle(.secondary)
                }
            }

            if showShortcuts {
                shortcuts
            } else {
                VStack(spacing: 16) {
                    permission("Screen Recording", icon: "display", granted: screenCaptureGranted,
                               detail: "Lets Snapper capture your screen.") {
                        if !PermissionChecker.requestScreenCapture() {
                            PermissionChecker.openScreenRecordingSettings()
                        }
                    }
                    Divider()
                    permission("Accessibility", icon: "keyboard", granted: accessibilityGranted,
                               detail: "Lets shortcuts work in other apps.") {
                        if !PermissionChecker.requestAccessibility() {
                            PermissionChecker.openAccessibilitySettings()
                        }
                    }
                }
                .padding(18)
                .background(.background, in: RoundedRectangle(cornerRadius: 14))
                Text("If macOS asks you to restart Snapper after granting access, quit and reopen the app.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
            HStack {
                if showShortcuts {
                    Button("Back") { showShortcuts = false }
                }
                Spacer()
                if showShortcuts {
                    Button("Finish Setup") {
                        appState.isFirstRun = false
                        NotificationCenter.default.post(name: .onboardingFinished, object: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(screenCaptureGranted && accessibilityGranted ? "Continue" : "Continue Anyway") {
                        showShortcuts = true
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(26)
        .frame(width: 510, height: 416, alignment: .topLeading)
        .task(id: showShortcuts) {
            while !showShortcuts && !Task.isCancelled {
                accessibilityGranted = PermissionChecker.isAccessibilityGranted()
                screenCaptureGranted = PermissionChecker.isScreenCaptureGranted()
                if accessibilityGranted && screenCaptureGranted { break }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityGranted = PermissionChecker.isAccessibilityGranted()
            screenCaptureGranted = PermissionChecker.isScreenCaptureGranted()
        }
    }

    private func permission(_ title: String, icon: String, granted: Bool, detail: String,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("Allow…", action: action).accessibilityLabel("Allow \(title)")
            }
        }
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !screenCaptureGranted || !accessibilityGranted {
                Text("Some features need permission. You can finish setup in System Settings → Privacy & Security.")
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(HotkeyAction.allCases, id: \.self) { action in
                        if let binding = appState.hotkeyBindings[action] {
                            HStack {
                                Text(action.displayName)
                                Spacer()
                                Text(binding.displayString).monospaced()
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    if appState.hotkeyBindings.isEmpty {
                        Text("Open the Snapper menu in the menu bar to take a screenshot.")
                    }
                }
                .padding(14)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            Button("Resolve conflicts in Keyboard Settings…", action: PermissionChecker.openKeyboardShortcutSettings)
                .buttonStyle(.link)
        }
    }
}

extension Notification.Name {
    static let onboardingFinished = Notification.Name("onboardingFinished")
}
