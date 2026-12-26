import SwiftUI

@Observable
final class CapturePalette {
    private let onDismiss: () -> Void
    var selectedMode: CaptureMode = .area
    var timerSeconds = 0

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    let modes: [(CaptureMode, String, String)] = [
        (.area, "viewfinder", "Area"),
        (.fullscreen, "display", "Screen"),
        (.window, "macwindow", "Window"),
        (.scroll, "arrow.up.and.down", "Scroll"),
        (.ocr, "text.viewfinder", "Text"),
    ]

    // Route keys before SwiftUI schedules a button press. A number followed
    // immediately by Return must use the new mode, even on the first frame.
    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
        if event.keyCode == 36 || event.keyCode == 76 {
            if !event.isARepeat { capture() }
            return true
        }
        guard let characters = event.charactersIgnoringModifiers, let number = Int(characters),
              (1...modes.count).contains(number) else { return false }
        selectedMode = modes[number - 1].0
        return true
    }

    func capture() {
        // Last, because the keyboard goes back to the app in front with it. The
        // area selector has to hold Return by then.
        defer { onDismiss() }
        if timerSeconds > 0 {
            NotificationCenter.default.post(
                name: .startCapture,
                object: TimerCaptureRequest(seconds: timerSeconds, mode: selectedMode)
            )
        } else {
            NotificationCenter.default.post(name: .startCapture, object: selectedMode)
        }
    }
}

struct AllInOneHUDView: View {
    @Bindable var palette: CapturePalette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 2) {
            ForEach(palette.modes.indices, id: \.self) { index in
                let (mode, icon, name) = palette.modes[index]
                Button {
                    palette.selectedMode = mode
                } label: {
                    VStack(spacing: 4) {
                        Group {
                            if mode == .area {
                                Image("LiftMark").resizable().scaledToFit().frame(width: 21)
                            } else {
                                Image(systemName: icon).font(.system(size: 17, weight: .medium))
                            }
                        }
                        .frame(height: 21)
                        .accessibilityHidden(true)
                        Text(name).font(.system(size: 11, weight: .medium))
                    }
                    .frame(width: 60, height: 52)
                }
                .buttonStyle(ToolButtonStyle(selected: mode == palette.selectedMode))
                .help("\(mode == .ocr ? "Copy text from a selection" : mode.displayName) (\(index + 1))")
            }

            Divider().frame(height: 28).padding(.leading, 5)
            Menu {
                Picker("Delay", selection: $palette.timerSeconds) {
                    Text("No delay").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "timer").font(.system(size: 16, weight: .medium))
                    if palette.timerSeconds > 0 {
                        Text("\(palette.timerSeconds)s").font(.caption.monospacedDigit())
                    }
                }
                .frame(width: 40, height: 42)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 46)
            .help("Capture delay")
            .accessibilityLabel(palette.timerSeconds == 0 ? "No delay" : "Delay \(palette.timerSeconds) seconds")

            Button(action: palette.capture) {
                HStack(spacing: 9) {
                    Text(palette.selectedMode == .ocr ? "Copy text" : "Capture")
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "return")
                        .font(.system(size: 11, weight: .medium))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.white)
                .frame(width: 108, height: 40)
                .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(palette.selectedMode == .ocr ? "Copy text" : "Capture \(palette.selectedMode.displayName)")
            .help("Start \(palette.selectedMode.displayName) capture (Return)")
            .padding(.trailing, 5)
        }
        .padding(7)
        .fixedSize()
        .background {
            let surface = RoundedRectangle(cornerRadius: 19, style: .continuous)
            if reduceTransparency {
                surface.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                surface.fill(.regularMaterial)
            }
            surface.strokeBorder(.primary.opacity(0.10))
        }
    }
}
