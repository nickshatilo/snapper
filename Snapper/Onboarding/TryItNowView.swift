import SwiftUI

/// The last step of setup: a real capture, which also shows whether the
/// permissions work.
struct TryItNowView: View {
    let progress: SetupProgress
    let shortcut: HotkeyBinding?
    let corner: OverlayCorner
    let allow: (SetupProgress.Permission) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let capture = progress.capture {
                landed(capture).transition(landing)
            } else if let permission = progress.missingPermission(hasShortcut: shortcut != nil) {
                missing(permission).transition(.identity)
            } else {
                invitation.transition(.identity)
            }
        }
        .multilineTextAlignment(.center)
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .opacity(progress.capture == nil ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.24), value: progress.capture != nil)
    }

    /// Rises like the thumbnail that is arriving in the corner.
    private var landing: AnyTransition {
        reduceMotion ? .identity : .offset(y: 8).combined(with: .opacity).combined(with: .scale(scale: 0.97))
    }

    @ViewBuilder
    private var invitation: some View {
        VStack(spacing: 16) {
            if let shortcut {
                ShortcutKeys(shortcut: shortcut)
                Text("Drag across anything on your screen.\nYour first capture lands here.")
                    .foregroundStyle(.secondary)
            } else {
                Text("No shortcut captures an area yet. You can add one\nanytime in Settings → Shortcuts.")
                    .foregroundStyle(.secondary)
                captureButton
            }
        }
    }

    private func missing(_ permission: SetupProgress.Permission) -> some View {
        VStack(spacing: 12) {
            Image(systemName: permission == .screenRecording ? "display" : "keyboard")
                .font(.title).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(permission == .screenRecording ? "Screen Recording is off" : "Accessibility is off").font(.headline)
                Text(explanation(for: permission)).foregroundStyle(.secondary)
            }
            HStack {
                if permission == .accessibility {
                    captureButton
                } else if progress.askedForScreenRecording {
                    Button("Reopen Snapper", action: PermissionChecker.reopenSnapper)
                }
                Button("Allow…") { allow(permission) }
                    .accessibilityLabel(permission == .screenRecording ? "Allow Screen Recording" : "Allow Accessibility")
            }
        }
    }

    private func explanation(for permission: SetupProgress.Permission) -> String {
        switch permission {
        case .accessibility:
            return "Without it, \(shortcut?.displayString ?? "your shortcut") may not reach Snapper."
        case .screenRecording where progress.askedForScreenRecording:
            return "Already allowed it? Reopen Snapper to start using it.\nYou’ll come straight back here."
        case .screenRecording:
            return "Snapper can’t see your screen without it."
        }
    }

    private func landed(_ capture: CGImage) -> some View {
        VStack(spacing: 14) {
            Image(capture, scale: 1, label: Text("Your first capture"))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.7), lineWidth: 1.5) }
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                .frame(maxWidth: 300, maxHeight: 128)
            if progress.missingPermission(hasShortcut: shortcut != nil) == nil {
                Text("It’s waiting in the \(corner.displayName.lowercased()) corner of your screen.\nClick it to edit, or drag it into any app.")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Shortcuts still need Accessibility.").foregroundStyle(.secondary)
                    Button("Allow…") { allow(.accessibility) }.accessibilityLabel("Allow Accessibility")
                }
            }
        }
    }

    private var captureButton: some View {
        Button("Capture Area") {
            NotificationCenter.default.post(name: .startCapture, object: CaptureMode.area)
        }
    }
}

private struct ShortcutKeys: View {
    let shortcut: HotkeyBinding

    var body: some View {
        HStack(spacing: 6) {
            ForEach(KeyCodeMap.modifierSymbols(for: shortcut.modifiers).map(String.init), id: \.self, content: key)
            key(KeyCodeMap.name(for: shortcut.keyCode))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Press \(shortcut.spokenString)")
    }

    private func key(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 20, weight: .medium))
            .padding(.horizontal, 10)
            .frame(minWidth: 42, minHeight: 42)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.10)) }
    }
}

private extension HotkeyBinding {
    /// VoiceOver doesn't read every modifier symbol by its name.
    var spokenString: String {
        let names: [(CGEventFlags, String)] = [
            (.maskControl, "Control"), (.maskAlternate, "Option"), (.maskShift, "Shift"), (.maskCommand, "Command"),
        ]
        return (names.filter { modifiers.contains($0.0) }.map(\.1) + [KeyCodeMap.name(for: keyCode)]).joined(separator: " ")
    }
}
