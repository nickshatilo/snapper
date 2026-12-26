import AppKit
import SwiftUI

final class OnboardingWindowController: NSWindowController {
    private let progress = SetupProgress()
    private var isFloating = false

    convenience init(appState: AppState) {
        let window = NSWindow()
        self.init(window: window)
        let content = OnboardingView(progress: progress) { [weak self] in self?.setFloating($0) }
            .environment(appState)

        let hostingController = NSHostingController(rootView: content)
        window.contentViewController = hostingController
        window.title = "Welcome to Snapper"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        // The window only takes its size from the view when it is shown.
        window.setContentSize(hostingController.view.fittingSize)
        window.center()

        PermissionChecker.setupHandlesDeniedScreenRecording = { [weak self] in
            guard let self, self.progress.step == .tryIt, self.window?.isVisible == true else { return false }
            self.progress.refreshPermissions()
            NSApp.activate(ignoringOtherApps: true)
            self.showWindow(nil)
            return true
        }
    }

    private func setFloating(_ floating: Bool) {
        isFloating = floating
        if floating {
            window?.level = .floating
            return
        }
        // A capture hands focus back to the app it was taken in, which would
        // cover the news that it worked. Stay above until that is over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.isFloating else { return }
            self.window?.level = .normal
        }
    }
}
