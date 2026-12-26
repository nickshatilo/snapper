import AppKit

/// Starts what links and the Shortcuts app ask for, the same way the keyboard
/// shortcuts do.
@MainActor
final class Automation {
    static let shared = Automation()

    let notificationCenter: NotificationCenter
    let pasteboard: NSPasteboard
    let isScreenCaptureGranted: () -> Bool
    private var appState: AppState?
    private var waitingForLaunch: [CheckedContinuation<AppState, Never>] = []

    init(
        notificationCenter: NotificationCenter = .default,
        pasteboard: NSPasteboard = .general,
        isScreenCaptureGranted: @escaping () -> Bool = PermissionChecker.isScreenCaptureGranted
    ) {
        self.notificationCenter = notificationCenter
        self.pasteboard = pasteboard
        self.isScreenCaptureGranted = isScreenCaptureGranted
    }

    /// Call once everything that takes captures exists.
    func start(appState: AppState) {
        self.appState = appState
        waitingForLaunch.forEach { $0.resume(returning: appState) }
        waitingForLaunch = []
    }

    /// A link or an action can be what starts Snapper, and then arrives before
    /// it is ready.
    func launched() async -> AppState {
        if let appState { return appState }
        return await withCheckedContinuation { waitingForLaunch.append($0) }
    }

    func open(_ urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == URLCommand.scheme {
            Task { await run(url) }
        }
    }

    private func run(_ url: URL) async {
        let appState = await launched()
        // Like a shortcut, a link never disturbs a capture under way.
        guard !appState.isCapturing else { return }
        switch URLCommand(url) {
        case .history: notificationCenter.post(name: .showHistory, object: nil)
        case .settings: notificationCenter.post(name: .showSettings, object: nil)
        case .capture(let mode, let seconds):
            let previous = Self.appInFront()
            startCapture(mode, seconds: seconds)
            while appState.isCapturing { try? await Task.sleep(for: .milliseconds(50)) }
            Self.handFocusBack(to: previous)
        case nil:
            PasteboardHelper.showStatus("Snapper doesn’t know this link", systemImage: "link")
        }
    }

    func startCapture(_ mode: CaptureMode, seconds: Int? = nil) {
        let request: Any = seconds.map { TimerCaptureRequest(seconds: $0, mode: mode) } ?? mode
        notificationCenter.post(name: .startCapture, object: request)
    }

    /// Opening a link brings Snapper forward, so the capture itself no longer
    /// knows which app to return to. Its window is still the next one behind.
    private static func appInFront() -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return ScreenWindow.onScreen().first { $0.layer == 0 && $0.ownerPID != ownPID }
            .flatMap { NSRunningApplication(processIdentifier: $0.ownerPID) }
    }

    private static func handFocusBack(to application: NSRunningApplication?) {
        let hasWindow = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
        guard let application, !application.isTerminated, NSApp.isActive, !hasWindow else { return }
        NSApp.yieldActivation(to: application)
        application.activate(options: [])
    }
}
