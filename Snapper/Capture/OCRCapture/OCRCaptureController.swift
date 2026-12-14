import AppKit

final class OCRCaptureController {
    private var areaSelectorController: AreaSelectorWindowController?
    private let captureService = ScreenCaptureService()
    private var observerTokens: [NSObjectProtocol] = []

    init() {
        let token = NotificationCenter.default.addObserver(
            forName: .startOCRCapture,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let options = notification.object as? CaptureOptions
            self?.start(options: options)
        }
        observerTokens.append(token)
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    enum RecognitionOutcome: Equatable {
        case failed, empty, clipboardChanged, copy(String)

        init(text: String?, initialChangeCount: Int, currentChangeCount: Int) {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                self = .failed
                return
            }
            if text.isEmpty {
                self = .empty
            } else if initialChangeCount != currentChangeCount {
                self = .clipboardChanged
            } else {
                self = .copy(text)
            }
        }
    }

    func start(options: CaptureOptions? = nil) {
        areaSelectorController?.close()
        areaSelectorController = nil
        areaSelectorController = AreaSelectorWindowController { [weak self] selection in
            guard let self else { return }
            self.areaSelectorController?.close()
            self.areaSelectorController = nil

            guard let selection else {
                // The selector hands focus back itself when it is cancelled.
                NotificationCenter.default.post(name: .ocrCaptureDidFinish, object: nil)
                return
            }
            let initialChangeCount = NSPasteboard.general.changeCount
            let rect = selection.rect
            // Convert on the main thread; the task below runs off it.
            let cgRect = CoordinateSpace.appKitToCG(rect)

            Task {
                let image: CGImage
                do {
                    if let frozenImage = selection.frozenImage {
                        image = frozenImage
                    } else {
                        image = try await self.captureService.captureRect(
                            cgRect,
                            retinaScale: options?.retina2x ?? true
                        )
                    }
                } catch {
                    await MainActor.run {
                        NotificationCenter.default.post(name: .ocrCaptureDidFinish, object: nil)
                    }
                    if let captureError = error as? CaptureError, captureError == .permissionDenied {
                        await MainActor.run {
                            PermissionChecker.promptForScreenRecordingInSettings()
                        }
                        return
                    }
                    print("OCR capture failed: \(error)")
                    await MainActor.run {
                        selection.focusRestorer?.restore()
                        CaptureFailureAlert.presentCaptureFailure(error, context: "OCR capture")
                    }
                    return
                }

                // Nothing of Snapper's opens for an OCR capture, and recognition
                // can take a moment, so hand focus back before it starts.
                await MainActor.run {
                    selection.focusRestorer?.restore()
                }

                let recognized = try? await TextRecognitionService.recognizeText(in: image)

                await MainActor.run {
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let screen = NSScreen.screens.first { $0.frame.contains(center) }
                    switch RecognitionOutcome(
                        text: recognized,
                        initialChangeCount: initialChangeCount,
                        currentChangeCount: NSPasteboard.general.changeCount
                    ) {
                    case .failed:
                        PasteboardHelper.showStatus("Text recognition failed", systemImage: "exclamationmark.triangle", on: screen)
                    case .empty:
                        PasteboardHelper.showStatus("No text found", systemImage: "text.viewfinder", on: screen)
                    case .clipboardChanged:
                        PasteboardHelper.showStatus("Kept newer clipboard item", systemImage: "clipboard", on: screen)
                    case .copy(let text):
                        if !PasteboardHelper.copyText(text, showsConfirmation: true, confirmationScreen: screen) {
                            PasteboardHelper.showStatus("Couldn’t copy text", systemImage: "exclamationmark.triangle", on: screen)
                        }
                    }
                    NotificationCenter.default.post(name: .ocrCaptureDidFinish, object: nil)
                }
            }
        }
        areaSelectorController?.show(
            freezeScreen: options?.freezeScreen ?? false,
            showMagnifier: options?.showMagnifier ?? false,
            retinaScale: options?.retina2x ?? true
        )
    }
}
