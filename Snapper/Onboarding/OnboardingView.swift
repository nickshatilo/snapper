import SwiftUI

struct OnboardingView: View {
    @Environment(AppState.self) private var appState
    let progress: SetupProgress
    /// Keeps setup above other apps while someone looks for something to capture.
    var setFloating: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title.bold())
                    Text(subtitle).foregroundStyle(.secondary)
                }
            }

            switch progress.step {
            case .permissions:
                permissions
                Spacer(minLength: 0)
            case .shortcuts:
                shortcuts
                Spacer(minLength: 0)
            case .tryIt:
                TryItNowView(progress: progress, shortcut: areaShortcut, corner: appState.overlayCorner, allow: allow)
            }

            footer
        }
        .padding(26)
        .frame(width: 510, height: 416, alignment: .topLeading)
        .task {
            // Until setup closes, because permissions can also be taken away.
            while !Task.isCancelled {
                progress.refreshPermissions()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            progress.refreshPermissions()
        }
        // Posted before or after the file is saved; only the picture matters here.
        .onReceive(NotificationCenter.default.publisher(for: .captureCompleted)) { notification in
            guard let info = notification.object as? CaptureCompletedInfo else { return }
            if progress.capture == nil, progress.step == .tryIt {
                AccessibilityNotification.Announcement("Your first capture is ready").post()
            }
            progress.capture = info.thumbnail ?? info.result.image
        }
        .onChange(of: isInviting, initial: true) { _, inviting in setFloating(inviting) }
    }

    private var title: String {
        switch progress.step {
        case .permissions: return "Set up Snapper"
        case .shortcuts: return "Your shortcuts"
        case .tryIt:
            guard progress.capture != nil else { return "Try it now" }
            return progress.missingPermission(hasShortcut: areaShortcut != nil) == nil ? "You’re all set" : "Almost there"
        }
    }

    private var subtitle: String {
        switch progress.step {
        case .permissions: return "Screenshots and text recognition stay on your Mac."
        case .shortcuts: return "Change these anytime in Settings → Shortcuts."
        case .tryIt: return progress.capture == nil ? "One capture shows that everything works." : "Snapper stays in your menu bar."
        }
    }

    private var areaShortcut: HotkeyBinding? { appState.hotkeyBindings[.captureArea] }

    private var isInviting: Bool {
        progress.step == .tryIt && progress.capture == nil
            && progress.missingPermission(hasShortcut: areaShortcut != nil) == nil
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let previous = SetupProgress.Step(rawValue: progress.step.rawValue - 1) {
                Button("Back") { progress.step = previous }
            }
            Text("Step \(progress.step.rawValue) of \(SetupProgress.Step.allCases.count)")
                .foregroundStyle(.secondary)
            Spacer()
            if let next = SetupProgress.Step(rawValue: progress.step.rawValue + 1) {
                Button("Skip Setup", action: finish)
                Button(canContinue ? "Continue" : "Continue Anyway") { progress.step = next }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Finish Setup", action: finish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
    }

    private var canContinue: Bool {
        progress.step != .permissions || (progress.screenCaptureGranted && progress.accessibilityGranted)
    }

    private func finish() {
        progress.finish()
        appState.isFirstRun = false
        NotificationCenter.default.post(name: .onboardingFinished, object: nil)
    }

    private func allow(_ permission: SetupProgress.Permission) {
        switch permission {
        case .screenRecording:
            progress.askedForScreenRecording = true
            if !PermissionChecker.requestScreenCapture() {
                PermissionChecker.openScreenRecordingSettings()
            }
        case .accessibility:
            if !PermissionChecker.requestAccessibility() {
                PermissionChecker.openAccessibilitySettings()
            }
        }
    }

    @ViewBuilder
    private var permissions: some View {
        VStack(spacing: 16) {
            permission("Screen Recording", icon: "display", granted: progress.screenCaptureGranted,
                       detail: "Lets Snapper capture your screen.") { allow(.screenRecording) }
            Divider()
            permission("Accessibility", icon: "keyboard", granted: progress.accessibilityGranted,
                       detail: "Lets shortcuts work in other apps.") { allow(.accessibility) }
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        Text("If macOS asks you to restart Snapper after granting access, quit and reopen the app. Setup continues here.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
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
            if !progress.screenCaptureGranted || !progress.accessibilityGranted {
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
