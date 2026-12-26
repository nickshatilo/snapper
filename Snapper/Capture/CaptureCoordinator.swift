import AppKit

final class CaptureCoordinator {
    private let appState: AppState
    private let notificationCenter: NotificationCenter
    private let captureService = ScreenCaptureService()
    private lazy var scrollCaptureCoordinator = ScrollCaptureCoordinator(
        appState: appState,
        finishCapture: { [weak self] result, options in
            await self?.finishCapture(result: result, options: options)
        },
        handleError: { [weak self] error, context in
            self?.handleCaptureError(error, context: context)
        },
        onSessionEnd: { [weak self] in
            self?.appState.isCapturing = false
        }
    )
    private var areaSelectorController: AreaSelectorWindowController?
    private var windowSelectorController: WindowSelectorController?
    private var observerTokens: [NSObjectProtocol] = []
    private let pasteboard: NSPasteboard
    private let historyDirectory: URL
    private var unfinishedSaves = 0
    private var savesCompletion: (() -> Void)?

    init(
        appState: AppState,
        notificationCenter: NotificationCenter = .default,
        pasteboard: NSPasteboard = .general,
        historyDirectory: URL = Constants.App.historyDirectory
    ) {
        self.appState = appState
        self.notificationCenter = notificationCenter
        self.pasteboard = pasteboard
        self.historyDirectory = historyDirectory
        observeCaptureTriggers()
    }

    deinit {
        for token in observerTokens {
            notificationCenter.removeObserver(token)
        }
    }

    private func observeCaptureTriggers() {
        let token = notificationCenter.addObserver(
            forName: .startCapture,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            if let request = notification.object as? TimerCaptureRequest {
                self?.startTimerCapture(request: request)
            } else if let mode = notification.object as? CaptureMode {
                self?.startCapture(mode: mode)
            }
        }
        observerTokens.append(token)

        let ocrFinishToken = notificationCenter.addObserver(
            forName: .ocrCaptureDidFinish,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appState.isCapturing = false
        }
        observerTokens.append(ocrFinishToken)

        let timerFinishToken = notificationCenter.addObserver(
            forName: .timerCaptureDidFinish,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            if let mode = notification.object as? CaptureMode {
                // The countdown owns the existing capture reservation. Continue
                // directly instead of re-entering startCapture and hitting its guard.
                guard self.appState.isCapturing else { return }
                self.performCapture(mode: mode == .timer ? .fullscreen : mode)
            } else {
                // A nil mode means the countdown was cancelled or could not start.
                self.appState.isCapturing = false
            }
        }
        observerTokens.append(timerFinishToken)
    }

    func startCapture(mode: CaptureMode) {
        guard !appState.isCapturing else { return }
        appState.isCapturing = true

        performCapture(mode: mode)
    }

    private func startTimerCapture(request: TimerCaptureRequest) {
        guard !appState.isCapturing else { return }
        appState.isCapturing = true
        notificationCenter.post(name: .startTimerCapture, object: request)
    }

    private func performCapture(mode: CaptureMode) {
        let options = CaptureOptions.from(appState: appState)

        switch mode {
        case .fullscreen:
            captureFullscreen(options: options)
        case .area:
            captureArea(options: options)
        case .window:
            captureWindow(options: options)
        case .scroll:
            captureScroll(options: options)
        case .ocr:
            notificationCenter.post(name: .startOCRCapture, object: options)
        case .timer:
            notificationCenter.post(name: .startTimerCapture, object: TimerCaptureRequest.default)
        }
    }

    private func captureFullscreen(options: CaptureOptions) {
        Task {
            do {
                let appName = ScreenWindow.frontmostApp(windows: ScreenWindow.onScreen())
                let capture = try await captureService.captureAllDisplays(retinaScale: options.retina2x)
                let result = CaptureResult(
                    image: capture.image,
                    mode: .fullscreen,
                    timestamp: Date(),
                    sourceRect: capture.sourceRect,
                    windowName: nil,
                    applicationName: appName,
                    scale: capture.scale
                )
                await finishCapture(result: result, options: options)
            } catch {
                await handleCaptureError(error, context: "Fullscreen capture")
            }
        }
    }

    private func captureArea(options: CaptureOptions) {
        areaSelectorController?.close()
        areaSelectorController = nil
        areaSelectorController = AreaSelectorWindowController { [weak self] selection in
            guard let self else { return }
            self.areaSelectorController = nil

            guard let selection else {
                self.appState.isCapturing = false
                return
            }
            let rect = selection.rect
            // Convert on the main thread; the task below runs off it.
            let cgRect = CoordinateSpace.appKitToCG(rect)

            Task {
                do {
                    // A frozen image shows the windows as they were back then.
                    let windows = selection.frozenImage == nil ? ScreenWindow.onScreen() : selection.frozenWindows
                    let image: CGImage
                    if let frozenImage = selection.frozenImage {
                        image = frozenImage
                    } else {
                        image = try await self.captureService.captureRect(
                            cgRect,
                            retinaScale: options.retina2x
                        )
                    }
                    let result = CaptureResult(
                        image: image,
                        mode: .area,
                        timestamp: Date(),
                        sourceRect: cgRect,
                        windowName: nil,
                        applicationName: ScreenWindow.appFilling(cgRect, windows: windows),
                        scale: rect.width > 0 ? CGFloat(image.width) / rect.width : 1
                    )
                    await self.finishCapture(result: result, options: options)
                    await self.restoreFocus(selection.focusRestorer, after: nil)
                } catch {
                    await self.handleCaptureError(error, context: "Area capture")
                    await self.restoreFocus(selection.focusRestorer, after: error)
                }
            }
        }
        areaSelectorController?.show(
            freezeScreen: options.freezeScreen,
            showMagnifier: options.showMagnifier,
            retinaScale: options.retina2x
        )
    }

    private func captureWindow(options: CaptureOptions) {
        windowSelectorController?.close()
        windowSelectorController = nil
        windowSelectorController = WindowSelectorController(completion: { [weak self] windowInfo in
            guard let self else { return }
            self.windowSelectorController?.close()
            self.windowSelectorController = nil

            guard let windowInfo else {
                self.appState.isCapturing = false
                return
            }

            Task {
                do {
                    let capture = try await self.captureService.captureWindow(
                        windowInfo.window,
                        retinaScale: options.retina2x,
                        includeShadow: options.includeShadow
                    )
                    let result = CaptureResult(
                        image: capture.image,
                        mode: .window,
                        timestamp: Date(),
                        sourceRect: windowInfo.frame,
                        windowName: windowInfo.title,
                        applicationName: windowInfo.appName,
                        scale: capture.scale
                    )
                    await self.finishCapture(result: result, options: options)
                    await self.restoreFocus(windowInfo.focusRestorer, after: nil)
                } catch {
                    await self.handleCaptureError(error, context: "Window capture")
                    await self.restoreFocus(windowInfo.focusRestorer, after: error)
                }
            }
        }, failure: { [weak self] error in
            // Window list couldn't be loaded (e.g. no Screen Recording permission).
            self?.windowSelectorController = nil
            self?.handleCaptureError(error, context: "Window selection")
        })
        windowSelectorController?.show()
    }

    private func captureScroll(options: CaptureOptions) {
        scrollCaptureCoordinator.start(options: options)
    }

    /// Shows the capture first, then copies and saves it behind the thumbnail.
    /// Returns once the clipboard is ready.
    @MainActor
    func finishCapture(result: CaptureResult, options: CaptureOptions) async {
        // Read before the first suspension: anything copied from here on,
        // including from the thumbnail itself, is newer than this capture.
        let changeCount = pasteboard.changeCount
        unfinishedSaves += 1

        let recordID = UUID()
        let thumbnail = await Task.detached(priority: .userInitiated) {
            ImageUtils.generateThumbnail(result.image)
        }.value
        notificationCenter.post(
            name: .captureCompleted,
            object: CaptureCompletedInfo(
                recordID: recordID,
                result: result,
                thumbnail: thumbnail,
                isSaving: options.saveToFile
            )
        )

        // Keep the reservation until the clipboard is ready, so a slow
        // encode cannot finish after a subsequent capture and replace it.
        var exportData: Data?
        if options.copyToClipboard {
            let encoded = await Task.detached(priority: .userInitiated) {
                PasteboardHelper.ImageData(result.image, scale: result.scale)
            }.value
            if pasteboard.changeCount == changeCount {
                PasteboardHelper.copyImage(encoded, to: pasteboard)
            }
            // Without a file, history keeps a PNG.
            exportData = encoded.data(for: options.saveToFile ? options.format : .png)
        }
        // Scroll sessions release the reservation when the control panel closes.
        if result.mode != .scroll { appState.isCapturing = false }

        // Play sound
        if options.playSound {
            SoundPlayer.playCapture(options.captureSound)
        }

        DispatchQueue.global(qos: .userInitiated).async { [self, exportData] in
            let saved = Self.save(
                result, recordID: recordID, thumbnail: thumbnail, exportData: exportData,
                options: options, historyDirectory: historyDirectory
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.notificationCenter.post(name: .captureSaved, object: saved)
                    guard options.saveToFile, saved.savedURL == nil else {
                        if saved.savedURL == nil, saved.fileSize == 0 {
                            PasteboardHelper.showStatus("Couldn’t keep a copy in History", systemImage: "exclamationmark.triangle")
                        }
                        self.saveDidFinish()
                        return
                    }
                    self.reportSaveFailure(directory: options.saveDirectory)
                }
            }
        }
    }

    /// Writes the screenshot file and the history thumbnail, and a full-size
    /// copy for history when there is no file. Call off the main thread.
    static func save(
        _ result: CaptureResult,
        recordID: UUID,
        thumbnail: CGImage?,
        exportData: Data?,
        options: CaptureOptions,
        historyDirectory: URL
    ) -> CaptureSavedInfo {
        // First, so a capture that a crash leaves with only its copy has one.
        let thumbnailURL = thumbnail.flatMap { HistoryManager.saveThumbnail($0, for: recordID, in: historyDirectory) }
        var savedURL: URL?
        var version: CaptureFileVersion?
        var fileSize = 0
        if options.saveToFile {
            let filename = FileNameGenerator.generate(
                pattern: options.filenamePattern,
                mode: result.mode,
                appName: result.applicationName
            )
            // Saves run concurrently, and encoding a large capture takes
            // long enough for a second same-second capture to pick the
            // same name. Reserving the name atomically keeps them apart.
            if let url = FileManager.default.reserveUniqueURL(
                for: options.saveDirectory
                    .appendingPathComponent(filename)
                    .appendingPathExtension(options.format.fileExtension)
            ) {
                if let exportData, (try? exportData.write(to: url)) != nil {
                    savedURL = url
                    fileSize = exportData.count
                } else if ImageUtils.save(
                    result.image, to: url, format: options.format, jpegQuality: options.jpegQuality, scale: result.scale
                ) {
                    savedURL = url
                    fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
                // Now, before anything else can appear at this path.
                version = savedURL.flatMap(CaptureFileVersion.init)
            }
        }
        if savedURL == nil {
            let png = options.saveToFile && options.format != .png ? nil : exportData
            if let png = png ?? ImageUtils.encodedData(result.image, format: .png, scale: result.scale),
               HistoryOriginals(historyDirectory: historyDirectory).save(png, for: recordID) {
                fileSize = png.count
            }
        }
        return CaptureSavedInfo(
            recordID: recordID,
            image: result.image,
            savedURL: savedURL,
            fileSize: fileSize,
            thumbnailURL: thumbnailURL,
            version: version
        )
    }

    /// Runs `completion` once every capture taken so far is saved. Returns
    /// false, without keeping it, when there is nothing to wait for.
    @MainActor
    func waitForSaves(then completion: @escaping () -> Void) -> Bool {
        guard unfinishedSaves > 0 else { return false }
        savesCompletion = completion
        return true
    }

    @MainActor
    private func reportSaveFailure(directory: URL) {
        // A quit that is already waiting must not end the app before the alert
        // is read. One that comes while the alert is up must not wait for it.
        let isQuitting = savesCompletion != nil
        if !isQuitting { saveDidFinish() }
        // From the run loop, not this main-queue block: a modal alert in here
        // would hold up every other save, and a quit waiting for them.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                CaptureFailureAlert.presentSaveFailure(directory: directory)
                if isQuitting { self.saveDidFinish() }
            }
        }
    }

    @MainActor
    private func saveDidFinish() {
        unfinishedSaves -= 1
        guard unfinishedSaves == 0, let completion = savesCompletion else { return }
        savesCompletion = nil
        completion()
    }

    /// Hands focus back to the app the user was in after a selector-driven
    /// capture, except when the error path is sending them to System Settings.
    @MainActor
    private func restoreFocus(_ focusRestorer: FocusRestorer?, after error: Error?) {
        if let captureError = error as? CaptureError, captureError == .permissionDenied {
            return
        }
        focusRestorer?.restore()
    }

    @MainActor
    private func handleCaptureError(_ error: Error, context: String) {
        appState.isCapturing = false

        if let captureError = error as? CaptureError, captureError == .permissionDenied {
            PermissionChecker.promptForScreenRecordingInSettings()
            return
        }

        print("\(context) failed: \(error)")
        CaptureFailureAlert.presentCaptureFailure(error, context: context)
    }
}

/// Posted as the object of `.captureCompleted` as soon as a capture can be
/// shown. `.captureSaved` always follows with the same `recordID`.
struct CaptureCompletedInfo {
    let recordID: UUID
    let result: CaptureResult
    let thumbnail: CGImage?
    /// Whether a screenshot file is being written.
    let isSaving: Bool
}

/// Posted as the object of `.captureSaved`.
struct CaptureSavedInfo {
    let recordID: UUID
    let image: CGImage
    /// Nil when "Save to File" is off or the file couldn't be written.
    let savedURL: URL?
    /// Of the file, or else of the copy kept in history; 0 without either.
    let fileSize: Int
    let thumbnailURL: URL?
    /// Identifies the file at `savedURL` as it was when it was written.
    var version: CaptureFileVersion?
}

extension Notification.Name {
    static let captureSaved = Notification.Name("captureSaved")
    static let showAllInOneHUD = Notification.Name("showAllInOneHUD")
    static let startOCRCapture = Notification.Name("startOCRCapture")
    static let startTimerCapture = Notification.Name("startTimerCapture")
    static let deleteHistoryRecord = Notification.Name("deleteHistoryRecord")
    static let ocrCaptureDidFinish = Notification.Name("ocrCaptureDidFinish")
    static let timerCaptureDidFinish = Notification.Name("timerCaptureDidFinish")
}
