import AppKit
import SwiftUI

final class OnboardingWindowController: NSWindowController {
    /// How long setup stays away while nothing of a capture is on screen.
    private static let patience = 10

    private var appState: AppState!
    let progress = SetupProgress()
    /// Off screen because a capture is being taken.
    private(set) var isAway = false
    private var watchdog: Timer?
    private var captureObserver: NSObjectProtocol?

    convenience init(appState: AppState) {
        let window = NSWindow()
        self.init(window: window)
        self.appState = appState

        let hostingController = NSHostingController(rootView: OnboardingView(progress: progress).environment(appState))
        window.contentViewController = hostingController
        window.title = "Welcome to Snapper"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        // A window that fades out could still be in the picture.
        window.animationBehavior = .none
        // The window only takes its size from the view when it is shown.
        window.setContentSize(hostingController.view.fittingSize)
        window.center()

        // Here and not in the view, which isn't on screen when this can come.
        captureObserver = NotificationCenter.default.addObserver(
            forName: .captureCompleted, object: nil, queue: .main
        ) { [weak self] notification in
            guard let info = notification.object as? CaptureCompletedInfo else { return }
            self?.captureLanded(info.thumbnail ?? info.result.image)
        }
        PermissionChecker.setupHandlesDeniedScreenRecording = { [weak self] in
            guard let self, self.progress.step == .tryIt, self.isAway || self.window?.isVisible == true else { return false }
            self.progress.refreshPermissions()
            self.comeBack()
            NSApp.activate(ignoringOtherApps: true)
            self.window?.makeKeyAndOrderFront(nil)
            return true
        }
        followCaptures()
        followInvitation()
    }

    deinit {
        watchdog?.invalidate()
        captureObserver.map(NotificationCenter.default.removeObserver)
    }

    private func captureLanded(_ image: CGImage) {
        progress.refreshPermissions()
        if progress.capture == nil, progress.step == .tryIt {
            AccessibilityNotification.Announcement("Your first capture is ready").post()
        }
        progress.capture = image
    }

    // MARK: Out of the picture

    /// `isCapturing` is what every kind of capture sets first, and clears when
    /// it is done, cancelled or failed.
    private func followCaptures() {
        withObservationTracking {
            _ = appState.isCapturing
        } onChange: { [weak self] in
            // Runs just before the change, so before any capture has begun.
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    if let self, !self.appState.isCapturing { self.goAway() }
                }
            }
            DispatchQueue.main.async { self?.followCaptures() }
        }
        // Another one may have begun since the change that led here.
        if appState.isCapturing { return goAway() }
        guard isAway else { return }
        // Coming back first would keep the focus that a capture is about to
        // return to the app it was taken in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, !self.appState.isCapturing else { return }
            self.comeBack()
        }
    }

    private func goAway() {
        guard let window, window.isVisible, !isAway else { return }
        isAway = true
        // Captures leave out Snapper's windows above the normal level, should
        // one start before the window server has caught up.
        window.level = .floating
        window.orderOut(nil)
        CATransaction.flush()

        // A capture that never reports back mustn't take setup with it.
        var quietSeconds = 0
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            quietSeconds = Self.isCaptureOnScreen ? 0 : quietSeconds + 1
            if quietSeconds >= Self.patience { self?.comeBack() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func comeBack() {
        guard isAway else { return }
        isAway = false
        watchdog?.invalidate()
        watchdog = nil
        updateLevel()
        if NSApp.isActive {
            window?.makeKeyAndOrderFront(nil)
        } else {
            window?.orderFrontRegardless()
        }
    }

    /// The selectors and the countdown cover the screen; the scrolling
    /// controls are Snapper's only window that can't be shared.
    private static var isCaptureOnScreen: Bool {
        let selector = Int(CGWindowLevelForKey(.maximumWindow)) - 1
        return NSApp.windows.contains { $0.isVisible && ($0.level.rawValue >= selector || $0.sharingType == .none) }
    }

    // MARK: Above other apps

    /// While someone looks for something to capture, the shortcut stays in view.
    private var isInviting: Bool {
        progress.step == .tryIt && progress.capture == nil
            && progress.missingPermission(hasShortcut: appState.hotkeyBindings[.captureArea] != nil) == nil
    }

    private func followInvitation() {
        let isInviting = withObservationTracking { self.isInviting } onChange: { [weak self] in
            DispatchQueue.main.async { self?.followInvitation() }
        }
        if isInviting || window?.level != .normal { updateLevel() }
    }

    private func updateLevel() {
        window?.level = .floating
        // A capture hands focus back to the app it was taken in, which would
        // cover the news that it worked. Stay above until that is over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.isInviting, !self.isAway else { return }
            self.window?.level = .normal
        }
    }
}
