import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var menuBarController: MenuBarController?
    private var hotkeyManager: HotkeyManager?
    private var captureCoordinator: CaptureCoordinator?
    private var quickAccessManager: QuickAccessManager?
    private var pinnedScreenshotManager: PinnedScreenshotManager?
    private var historyManager: HistoryManager?
    private var historyBrowserWindow: HistoryBrowserWindow?
    private var ocrCaptureController: OCRCaptureController?
    private var timerCaptureController: TimerCaptureController?
    private var allInOneHUDPanel: AllInOneHUDPanel?
    private var updateManager: UpdateManager?
    private var onboardingWindowController: OnboardingWindowController?
    private var settingsWindow: NSWindow?
    private var observerTokens: [NSObjectProtocol] = []
    private var historyRetentionTimer: Timer?

    deinit {
        historyRetentionTimer?.invalidate()
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosted tests must not start global shortcuts, run retention on the
        // user's history, or restore their floating screenshots.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // NSApp.terminate is deferred to the next run-loop pass, so a
        // duplicate instance must not construct status items or event taps.
        guard ensureSingleInstance() else { return }
        ProcessInfo.processInfo.disableAutomaticTermination("Snapper should stay alive as a menu bar utility.")

        // Updates
        updateManager = UpdateManager(startingUpdater: !appState.isFirstRun)

        // Core services
        menuBarController = MenuBarController(appState: appState)
        hotkeyManager = HotkeyManager(appState: appState)
        hotkeyManager?.onBindingsReloaded = { [weak self] in self?.enforceReachability() }
        let historyManager = HistoryManager()
        self.historyManager = historyManager
        captureCoordinator = CaptureCoordinator(appState: appState, keepsHistoryCopies: historyManager.keepsCopies)

        // Keep the app reachable even when hotkey permissions are missing.
        if appState.menuBarVisible {
            menuBarController?.show()
        } else if PermissionChecker.isAccessibilityGranted() {
            menuBarController?.hide()
        } else {
            appState.menuBarVisible = true
            menuBarController?.show()
        }

        // Overlay & Pinned
        quickAccessManager = QuickAccessManager(appState: appState)
        // A crash leaves the files of earlier drags behind.
        quickAccessManager?.expireDrags()
        pinnedScreenshotManager = PinnedScreenshotManager(appState: appState)

        // History
        historyBrowserWindow = HistoryBrowserWindow(historyManager: historyManager)

        // Advanced capture modes
        ocrCaptureController = OCRCaptureController()
        timerCaptureController = TimerCaptureController()
        allInOneHUDPanel = AllInOneHUDPanel()

        // The editor saves with the user's current format, folder and
        // filename settings, read at save time rather than when it opened.
        AnnotationEditorWindow.saveOptionsProvider = { [appState] in
            CaptureOptions.from(appState: appState)
        }

        // History & editor notifications
        observeNotifications()

        // History retention cleanup: at launch, then periodically, since a
        // menu bar app can run for weeks without relaunching.
        applyHistoryRetention()
        let retentionTimer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            self?.applyHistoryRetention()
        }
        retentionTimer.tolerance = 5 * 60
        RunLoop.main.add(retentionTimer, forMode: .common)
        historyRetentionTimer = retentionTimer

        // First run
        if appState.isFirstRun {
            showOnboarding()
        }

        hotkeyManager?.start()
        enforceReachability()
        Automation.shared.start(appState: appState)

        // Not while the Mac may still be starting up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { historyManager.readMissedText() }
    }

    /// snapper:// links, Finder's Open With, and files dropped on the app's
    /// icon. Each takes the URLs that are its own.
    func application(_ application: NSApplication, open urls: [URL]) {
        Automation.shared.open(urls)
        AnnotationEditorWindow.openFiles(urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AnnotationEditorWindow.closeAllForTermination() else { return .terminateCancel }
        // A capture taken just before quitting may still be being saved.
        let isWaiting = waitForSaves { [self] in
            // After the history changes those saves have queued, and from the
            // run loop, so the question doesn't block the main queue.
            DispatchQueue.main.async {
                RunLoop.main.perform(inModes: [.common]) {
                    sender.reply(toApplicationShouldTerminate: self.confirmQuit())
                }
            }
        }
        if isWaiting { return .terminateLater }
        return confirmQuit() ? .terminateNow : .terminateCancel
    }

    /// Runs `completion` once nothing is being written any more. Returns
    /// false, without running it, when nothing is.
    @MainActor
    private func waitForSaves(then completion: @escaping () -> Void) -> Bool {
        let checkAgain = { [self] in
            if !waitForSaves(then: completion) { completion() }
        }
        return captureCoordinator?.waitForSaves(then: checkAgain) == true
            || quickAccessManager?.waitForSaveAll(then: checkAgain) == true
    }

    /// Asks before losing captures that couldn't be written anywhere, e.g. on
    /// a full disk. Usually there are none, and nothing is asked.
    private func confirmQuit() -> Bool {
        guard let count = quickAccessManager?.onlyCopyCount, count > 0 else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1 ? "1 capture isn’t saved" : "\(count) captures aren’t saved"
        alert.informativeText = "Snapper has no copy on disk, so quitting now loses \(count == 1 ? "it" : "them")."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.flushDefaults()
        pinnedScreenshotManager?.flushPendingPersist()
        quickAccessManager?.expireDrags()
    }

    private func applyHistoryRetention() {
        let days = appState.historyRetentionDays
        guard days > 0 else { return }
        historyManager?.deleteOlderThan(days: days)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !appState.menuBarVisible {
            showSettingsWindow()
        }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard hotkeyManager != nil else { return }
        // Retry enabling global hotkeys after users grant accessibility permission.
        hotkeyManager?.start()
        enforceReachability()
    }

    private func ensureSingleInstance() -> Bool {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return true }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let runningApps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)

        for runningApp in runningApps where runningApp.processIdentifier != currentPID {
            runningApp.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return false
        }
        return true
    }

    private func showOnboarding() {
        onboardingWindowController = OnboardingWindowController(appState: appState)
        onboardingWindowController?.showWindow(nil)
        // macOS doesn't always make a reopened app the active one, and setup
        // would then open behind the window in front.
        onboardingWindowController?.window?.orderFrontRegardless()

        // On the second launch the updater asks about automatic checks. Setup
        // can need a relaunch, and that question would land on top of it.
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: onboardingWindowController?.window, queue: .main
        ) { [weak self] _ in
            token.map(NotificationCenter.default.removeObserver)
            MainActor.assumeIsolated { self?.updateManager?.start() }
        }
    }

    private func observeNotifications() {
        let showHistoryToken = NotificationCenter.default.addObserver(forName: .showHistory, object: nil, queue: .main) { [weak self] _ in
            self?.historyBrowserWindow?.show()
        }
        observerTokens.append(showHistoryToken)

        let showSettingsToken = NotificationCenter.default.addObserver(forName: .showSettings, object: nil, queue: .main) { [weak self] _ in
            self?.showSettingsWindow()
        }
        observerTokens.append(showSettingsToken)

        let onboardingFinishedToken = NotificationCenter.default.addObserver(forName: .onboardingFinished, object: nil, queue: .main) { [weak self] _ in
            self?.onboardingWindowController?.close()
            self?.onboardingWindowController = nil
        }
        observerTokens.append(onboardingFinishedToken)

        let requestPermissionsToken = NotificationCenter.default.addObserver(forName: .requestPermissions, object: nil, queue: .main) { [weak self] _ in
            self?.requestPermissions()
        }
        observerTokens.append(requestPermissionsToken)

        let openEditorToken = NotificationCenter.default.addObserver(forName: .openEditor, object: nil, queue: .main) { notification in
            if let wrapper = notification.object as? ImageWrapper {
                AnnotationEditorWindow.open(with: wrapper.image, scale: wrapper.scale)
            }
        }
        observerTokens.append(openEditorToken)

        let menuVisibilityToken = NotificationCenter.default.addObserver(
            forName: .menuBarVisibilityChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let isVisible = notification.object as? Bool else { return }
            guard let self else { return }

            if !isVisible, !(self.hotkeyManager?.hasActiveGlobalHotkeys ?? false) {
                self.appState.menuBarVisible = true
                self.menuBarController?.show()
                self.presentHotkeysUnavailableAlert()
                return
            }

            if isVisible {
                self.menuBarController?.show()
            } else {
                self.menuBarController?.hide()
            }
        }
        observerTokens.append(menuVisibilityToken)

        let historyRetentionToken = NotificationCenter.default.addObserver(
            forName: .historyRetentionChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let days = notification.object as? Int else { return }
            guard days > 0 else { return }
            self?.historyManager?.deleteOlderThan(days: days)
        }
        observerTokens.append(historyRetentionToken)

        let clearHistoryToken = NotificationCenter.default.addObserver(
            forName: .clearHistoryRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.historyManager?.clearAll()
        }
        observerTokens.append(clearHistoryToken)

        // Save captures to history
        let captureCompletedToken = NotificationCenter.default.addObserver(
            forName: .captureCompleted,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.object as? CaptureCompletedInfo,
                  let historyManager = self?.historyManager else { return }

            // Enqueue the insert before Quick Access can save or delete this
            // record, and before its files are written.
            historyManager.saveCapture(result: info.result, recordID: info.recordID)
        }
        observerTokens.append(captureCompletedToken)

        let captureSavedToken = NotificationCenter.default.addObserver(
            forName: .captureSaved,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.object as? CaptureSavedInfo,
                  let self, let historyManager = self.historyManager else { return }
            // Quick Access may only rely on what history has stored.
            MainActor.assumeIsolated {
                self.quickAccessManager?.finishSave(historyManager.captureSaved(info))
                historyManager.readText(of: info.recordID)
            }
        }
        observerTokens.append(captureSavedToken)

        let deleteHistoryRecordToken = NotificationCenter.default.addObserver(
            forName: .deleteHistoryRecord,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let recordID = notification.object as? UUID else { return }
            self?.historyManager?.delete(recordID: recordID)
        }
        observerTokens.append(deleteHistoryRecordToken)

        // A capture taken with "Save to File" off gets its file later, when
        // it is saved from the Quick Access overlay.
        let historyFileSavedToken = NotificationCenter.default.addObserver(
            forName: .historyRecordFileSaved,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let update = notification.object as? HistoryFileUpdate else { return }
            self?.historyManager?.updateFile(
                recordID: update.recordID,
                url: update.url,
                fileSize: update.fileSize
            )
        }
        observerTokens.append(historyFileSavedToken)
    }

    private func showSettingsWindow() {
        let window: NSWindow
        if let existingWindow = settingsWindow {
            window = existingWindow
        } else {
            guard let updateManager else { return }
            let content = SettingsView()
                .environment(appState)
                .environment(updateManager)
            let hostingController = NSHostingController(rootView: content)

            let newWindow = NSWindow(contentViewController: hostingController)
            newWindow.title = "Settings"
            newWindow.styleMask = [.titled, .closable, .miniaturizable]
            newWindow.isReleasedWhenClosed = false
            newWindow.setContentSize(NSSize(width: 740, height: 520))
            newWindow.center()
            settingsWindow = newWindow
            window = newWindow

            // Settings writes are debounced; flush when the window closes so
            // changes survive an abnormal exit shortly after.
            let flushToken = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                self?.appState.flushDefaults()
            }
            observerTokens.append(flushToken)
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func requestPermissions() {
        NSApp.activate(ignoringOtherApps: true)
        if !PermissionChecker.isScreenCaptureGranted() {
            let screenGranted = PermissionChecker.requestScreenCapture()
            if !screenGranted {
                PermissionChecker.openScreenRecordingSettings()
            }
            return
        }

        if !PermissionChecker.isAccessibilityGranted() {
            let accessibilityGranted = PermissionChecker.requestAccessibility()
            if !accessibilityGranted {
                PermissionChecker.openAccessibilitySettings()
            }
            return
        }

        // Input Monitoring has no direct prompt API; users can grant it from Privacy settings if needed.
    }

    private func enforceReachability() {
        // If users hide the menu icon while no global hotkeys are active, the app becomes unreachable.
        guard !appState.menuBarVisible else { return }
        guard !(hotkeyManager?.hasActiveGlobalHotkeys ?? false) else { return }
        appState.menuBarVisible = true
        menuBarController?.show()
    }

    private func presentHotkeysUnavailableAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Can't Hide Menu Bar Icon Yet"
        guard HotkeyManager.hasCaptureShortcut(appState.hotkeyBindings.keys) else {
            alert.informativeText = "Assign a capture or All-in-One HUD shortcut in Settings before hiding the menu bar icon."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        alert.informativeText = "Global hotkeys are not active. Check shortcut conflicts and Accessibility or Input Monitoring permissions."
        alert.addButton(withTitle: "Open Permissions")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            requestPermissions()
            PermissionChecker.openInputMonitoringSettings()
        }
    }
}

extension Notification.Name {
    static let clearHistoryRequested = Notification.Name("clearHistoryRequested")
}
