import AppKit

/// Starts what links and the Shortcuts app ask for, the same way the keyboard
/// shortcuts do.
@MainActor
final class Automation {
    static let shared = Automation()

    /// Keep a page that opens links in a loop from taking over the Mac.
    private static let pauseBetweenCaptures: TimeInterval = 10
    private static let pauseBetweenWindows: TimeInterval = 5

    private let notificationCenter: NotificationCenter
    private let isScreenCaptureGranted: () -> Bool
    private let now: () -> TimeInterval
    private var appState: AppState?
    private var waitingForLaunch: [CheckedContinuation<AppState, Never>] = []
    private var nextCapture: TimeInterval = 0
    private var nextWindow: TimeInterval = 0

    init(
        notificationCenter: NotificationCenter = .default,
        isScreenCaptureGranted: @escaping () -> Bool = PermissionChecker.isScreenCaptureGranted,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.notificationCenter = notificationCenter
        self.isScreenCaptureGranted = isScreenCaptureGranted
        self.now = now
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
        let previous = Self.appInFront()
        switch URLCommand(url) {
        case .history where now() >= nextWindow: showWindow(.showHistory)
        case .settings where now() >= nextWindow: showWindow(.showSettings)
        case .capture(let mode) where now() >= nextCapture:
            notificationCenter.post(name: .startCapture, object: CaptureRequest(mode) { [weak self] outcome in
                guard let self else { return }
                nextCapture = now() + Self.pauseBetweenCaptures
                // Snapper is about to explain a failure, in front.
                if case .failed = outcome { return }
                Self.handFocusBack(to: previous)
            })
        case let ignored:
            if ignored == nil {
                PasteboardHelper.showStatus("Snapper doesn’t know this link", systemImage: "link")
            }
            // Snapper can come forward a moment after the link arrives.
            try? await Task.sleep(for: .milliseconds(300))
            if !appState.isCapturing { Self.handFocusBack(to: previous) }
        }
    }

    private func showWindow(_ name: Notification.Name) {
        nextWindow = now() + Self.pauseBetweenWindows
        notificationCenter.post(name: name, object: nil)
    }

    /// Takes a capture for someone waiting for its answer. Stopping them
    /// cancels it.
    func capture(_ mode: CaptureMode, seconds: Int? = nil) async throws -> CaptureRequest.Outcome {
        _ = await launched()
        guard isScreenCaptureGranted() else { throw AutomationError.needsScreenRecording }
        let request = CaptureRequest(mode, seconds: seconds)
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.completion = { continuation.resume(returning: $0) }
                if Task.isCancelled {
                    request.cancel()
                } else {
                    notificationCenter.post(name: .startCapture, object: request)
                }
            }
        } onCancel: {
            Task { @MainActor in request.cancel() }
        }
        try Task.checkCancellation()
        return outcome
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
