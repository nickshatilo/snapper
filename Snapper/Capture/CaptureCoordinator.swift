import AppKit

final class CaptureCoordinator {
    private let appState: AppState
    private let notificationCenter: NotificationCenter
    private let captureService = ScreenCaptureService()
    /// The capture under way. Set exactly while `isCapturing` is.
    private var current: CaptureRequest?
    /// What a scroll session captured, until its control panel has closed.
    private var scrollResult: CaptureResult?
    private var scrollCaptureCoordinator: ScrollCaptureCoordinator?
    private var areaSelectorController: AreaSelectorWindowController?
    private var windowSelectorController: WindowSelectorController?
    private var observerTokens: [NSObjectProtocol] = []
    private let pasteboard: NSPasteboard
    private let historyDirectory: URL
    private let keepsHistoryCopies: Bool
    private var unfinishedSaves = 0
    private var savesCompletion: (() -> Void)?

    init(
        appState: AppState,
        notificationCenter: NotificationCenter = .default,
        pasteboard: NSPasteboard = .general,
        historyDirectory: URL = Constants.App.historyDirectory,
        keepsHistoryCopies: Bool = true
    ) {
        self.appState = appState
        self.notificationCenter = notificationCenter
        self.pasteboard = pasteboard
        self.historyDirectory = historyDirectory
        self.keepsHistoryCopies = keepsHistoryCopies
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
            if let request = notification.object as? CaptureRequest {
                self?.start(request)
            } else if let request = notification.object as? TimerCaptureRequest {
                self?.start(CaptureRequest(request.mode, seconds: request.seconds))
            } else if let mode = notification.object as? CaptureMode {
                self?.start(CaptureRequest(mode))
            }
        }
        observerTokens.append(token)

        let ocrFinishToken = notificationCenter.addObserver(
            forName: .ocrCaptureDidFinish,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.end(notification.object as? CaptureRequest.Outcome ?? .cancelled)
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
                // directly instead of starting again and hitting its guard.
                guard self.appState.isCapturing else { return }
                self.performCapture(mode: mode == .timer ? .fullscreen : mode)
            } else {
                // A nil mode means the countdown was cancelled or could not start.
                self.end(.cancelled)
            }
        }
        observerTokens.append(timerFinishToken)
    }

    private func start(_ request: CaptureRequest) {
        guard !request.isCancelled else { return }
        guard !appState.isCapturing else { return request.finish(.busy) }
        appState.isCapturing = true
        current = request
        request.onCancel = { [weak self] in self?.closeForCancelledRequest() }

        if let seconds = request.seconds {
            notificationCenter.post(name: .startTimerCapture, object: TimerCaptureRequest(seconds: seconds, mode: request.mode))
        } else {
            performCapture(mode: request.mode)
        }
    }

    /// Closes whatever the capture under way shows. What it closes then ends
    /// the capture; one that is past choosing is dropped in `finishCapture`.
    private func closeForCancelledRequest() {
        areaSelectorController?.dismiss()
        windowSelectorController?.dismiss()
        scrollCaptureCoordinator?.cancel()
        notificationCenter.post(name: .cancelCapture, object: nil)
    }

    /// Ends the capture under way, the only one there can be.
    private func end(_ outcome: CaptureRequest.Outcome) {
        appState.isCapturing = false
        let request = current
        current = nil
        request?.finish(outcome)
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
        // Read now: the mouse may move on to another display meanwhile.
        let mouse = options.allDisplays ? nil : CoordinateSpace.appKitToCG(NSEvent.mouseLocation)
        Task {
            do {
                let windows = ScreenWindow.onScreen()
                let capture = try await captureService.captureFullscreen(
                    at: mouse, retinaScale: options.retina2x, showsCursor: options.includeCursor
                )
                // Only a window on the captured display can name the app.
                let appName = ScreenWindow.frontmostApp(windows: windows.filter { $0.frame.intersects(capture.sourceRect) })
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
                self.end(.cancelled)
                return
            }
            let rect = selection.rect
            // Convert on the main thread; the task below runs off it.
            let cgRect = CoordinateSpace.appKitToCG(rect)
            let lastArea = LastArea(rect, on: LastArea.Screen.connected)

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
                            retinaScale: options.retina2x,
                            showsCursor: options.includeCursor
                        )
                    }
                    LastArea.save(lastArea)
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
            retinaScale: options.retina2x,
            showsCursor: options.includeCursor,
            offersLastArea: true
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
                self.end(.cancelled)
                return
            }

            Task {
                do {
                    let capture = try await self.captureService.captureWindow(
                        windowInfo.window,
                        retinaScale: options.retina2x,
                        includeShadow: options.includeShadow,
                        showsCursor: options.includeCursor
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
        let request = current
        let session = ScrollCaptureCoordinator(
            appState: appState,
            finishCapture: { [weak self] result, options in
                await self?.finishCapture(result: result, options: options)
            },
            handleError: { [weak self] error, context in
                self?.handleCaptureError(error, context: context)
            },
            onSessionEnd: { [weak self] in
                // An error ended the capture before this, and another one may
                // be under way by now.
                guard let self, self.current === request else { return }
                let result = self.scrollResult
                self.scrollResult = nil
                self.scrollCaptureCoordinator = nil
                self.end(result.map { .image($0) } ?? .cancelled)
            }
        )
        scrollCaptureCoordinator = session
        session.start(options: options)
    }

    /// Shows the capture first, then copies and saves it behind the thumbnail.
    /// Returns once the clipboard is ready.
    @MainActor
    func finishCapture(result: CaptureResult, options: CaptureOptions) async {
        if current?.isCancelled == true {
            // Scroll sessions end by themselves.
            if result.mode != .scroll { end(.cancelled) }
            return
        }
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
        if result.mode == .scroll { scrollResult = result } else { end(.image(result)) }

        // Play sound
        if options.playSound {
            SoundPlayer.playCapture(options.captureSound)
        }

        DispatchQueue.global(qos: .userInitiated).async { [self, exportData] in
            let saved = Self.save(
                result, recordID: recordID, thumbnail: thumbnail, exportData: exportData,
                options: options, historyDirectory: historyDirectory, keepsCopy: keepsHistoryCopies
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.notificationCenter.post(name: .captureSaved, object: saved)
                    guard options.saveToFile, saved.file == nil else {
                        if saved.size == 0 {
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
        historyDirectory: URL,
        keepsCopy: Bool = true
    ) -> CaptureSavedInfo {
        // First, so a capture that a crash leaves with only its copy has one.
        let thumbnailURL = thumbnail.flatMap { HistoryManager.saveThumbnail($0, for: recordID, in: historyDirectory) }
        var file: SavedFile?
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
                let data = exportData ?? ImageUtils.encodedData(
                    result.image, format: options.format, jpegQuality: options.jpegQuality, scale: result.scale
                )
                if let data, ImageUtils.save(data, to: url) {
                    file = SavedFile(url)
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        var copy: SavedFile?
        if file == nil, keepsCopy {
            let png = options.saveToFile && options.format != .png ? nil : exportData
            copy = (png ?? ImageUtils.encodedData(result.image, format: .png, scale: result.scale)).flatMap {
                HistoryOriginals(historyDirectory: historyDirectory).save($0, for: recordID)
            }
        }
        return CaptureSavedInfo(recordID: recordID, result: result, file: file, copy: copy, thumbnailURL: thumbnailURL)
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
        let isCancelled = current?.isCancelled == true
        end(.failed(error))
        guard !isCancelled else { return }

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
    let result: CaptureResult
    /// Nil when "Save to File" is off or the file couldn't be written.
    let file: SavedFile?
    /// Kept in history when there is no file, unless that failed too.
    var copy: SavedFile?
    let thumbnailURL: URL?

    /// Of the file or the copy; 0 without either.
    var size: Int { (file ?? copy)?.size ?? 0 }
}

extension Notification.Name {
    static let captureSaved = Notification.Name("captureSaved")
    static let showAllInOneHUD = Notification.Name("showAllInOneHUD")
    static let startOCRCapture = Notification.Name("startOCRCapture")
    static let startTimerCapture = Notification.Name("startTimerCapture")
    static let deleteHistoryRecord = Notification.Name("deleteHistoryRecord")
    static let ocrCaptureDidFinish = Notification.Name("ocrCaptureDidFinish")
    static let timerCaptureDidFinish = Notification.Name("timerCaptureDidFinish")
    /// Closes an open countdown or text selection. Both then finish as usual.
    static let cancelCapture = Notification.Name("cancelCapture")
}
