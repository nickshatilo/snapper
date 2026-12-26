import AppKit
import SwiftUI

/// Says how to get a pin back, on the pin, for a moment after it is locked.
enum PinLockHint {
    static let message = "Locked. Hold ⌘ to grab it."
    private static let duration: TimeInterval = 2.4

    static func show(on pin: NSWindow) {
        dismiss(from: pin)
        let view = NSHostingView(rootView: PinLockHintView(duration: duration))
        let panel = HintPanel(
            contentRect: NSRect(origin: .zero, size: view.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = pin.level
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = pin.collectionBehavior
        panel.isReleasedWhenClosed = false
        panel.setFrameOrigin(origin(for: panel.frame.size, over: pin.frame, in: (pin.screen ?? .main)?.visibleFrame))
        // Its own window, because a pin can be tiny or nearly transparent.
        pin.addChildWindow(panel, ordered: .above)

        AccessibilityNotification.Announcement("Pin locked. Unlock it from Snapper’s menu in the menu bar.").post()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak panel] in
            panel.map(close)
        }
    }

    static func dismiss(from pin: NSWindow) {
        pin.childWindows?.filter { $0 is HintPanel }.forEach(close)
    }

    /// The middle of the pin, moved as needed to stay on the screen.
    static func origin(for size: NSSize, over pin: NSRect, in screen: NSRect?) -> NSPoint {
        let origin = NSPoint(x: (pin.midX - size.width / 2).rounded(), y: (pin.midY - size.height / 2).rounded())
        guard let screen else { return origin }
        return NSPoint(
            x: max(screen.minX, min(origin.x, screen.maxX - size.width)),
            y: max(screen.minY, min(origin.y, screen.maxY - size.height))
        )
    }

    private static func close(_ panel: NSWindow) {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private final class HintPanel: NSPanel {}
}

struct PinLockHintView: View {
    let duration: TimeInterval
    @State private var isVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Label(PinLockHint.message, systemImage: "lock.fill")
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.16)) }
            .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
            // Room for the shadow.
            .padding(16)
            .fixedSize()
            .scaleEffect(isVisible || reduceMotion ? 1 : 0.97)
            .opacity(isVisible ? 1 : 0)
            .task {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { isVisible = true }
                try? await Task.sleep(for: .seconds(duration - 0.2))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { isVisible = false }
            }
    }
}
