import AppKit

/// Selection overlays activate Snapper so Escape and mouse-moved events reach
/// it. Once the overlay is gone, hand focus back to the app the user was in,
/// unless Snapper has since opened a window of its own (e.g. the editor).
/// Main thread only.
final class FocusRestorer {
    /// What this asks of macOS, so its timing can be tested.
    struct System {
        var isActive: () -> Bool = { NSApp.isActive }
        var activate: () -> Void = { NSApp.activate(ignoringOtherApps: true) }
        var handBack: (NSRunningApplication) -> Void = { application in
            NSApp.yieldActivation(to: application)
            application.activate(options: [])
        }
    }

    /// Longer than macOS takes, even on a busy Mac. If it never activates
    /// Snapper, a later activation is the user's own.
    private static let patience: TimeInterval = 5
    /// The only one whose activation can still be on its way.
    private static weak var latest: FocusRestorer?

    private let previousApplication: NSRunningApplication?
    private let windowsAtStart: Set<ObjectIdentifier>
    private let system: System
    /// Set from asking for focus until Snapper has it.
    private var activation: NSObjectProtocol?
    private var restoresOnActivation = false

    init(previousApplication: NSRunningApplication?, system: System = System()) {
        self.previousApplication = previousApplication
        self.system = system
        windowsAtStart = Set(Self.documentWindows().map(ObjectIdentifier.init))
    }

    deinit { stopWaiting() }

    /// Call before Snapper activates itself. Records nothing to restore when
    /// Snapper is already frontmost.
    static func captureCurrentFocus() -> FocusRestorer {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let isSelf = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        return FocusRestorer(previousApplication: isSelf ? nil : frontmost)
    }

    func takeFocus() {
        Self.latest?.stopWaiting()
        Self.latest = self
        if !system.isActive() {
            activation = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                self.stopWaiting()
                if self.restoresOnActivation { self.restore() }
            }
        }
        system.activate()
    }

    func restore() {
        if activation != nil {
            // Cancelled before Snapper got the focus it asked for, which can't
            // be taken back. It would arrive with no window left to use it, and
            // every key would be lost until the user clicked their app.
            restoresOnActivation = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { self.stopWaiting() }
            return
        }
        guard let application = previousApplication, !application.isTerminated, system.isActive() else { return }
        // Don't steal focus from a Snapper window opened during the capture.
        let openedNewWindow = Self.documentWindows().contains { !windowsAtStart.contains(ObjectIdentifier($0)) }
        guard !openedNewWindow else { return }
        system.handBack(application)
    }

    private func stopWaiting() {
        if let activation { NotificationCenter.default.removeObserver(activation) }
        activation = nil
    }

    private static func documentWindows() -> [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
    }
}
