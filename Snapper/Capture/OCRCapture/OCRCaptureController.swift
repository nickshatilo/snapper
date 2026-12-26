import AppKit

final class OCRCaptureController {
    private var areaSelectorController: AreaSelectorWindowController?
    private let captureService = ScreenCaptureService()
    private var observerTokens: [NSObjectProtocol] = []
    private var reading: Task<Void, Never>?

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
        observerTokens.append(NotificationCenter.default.addObserver(forName: .cancelCapture, object: nil, queue: .main) { [weak self] _ in
            self?.areaSelectorController?.dismiss()
            self?.reading?.cancel()
        })
    }

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    enum RecognitionOutcome: Equatable {
        case failed, empty, clipboardChanged, copy(String)

        init(text: String?, initialChangeCount: Int, currentChangeCount: Int) {
            // Never trimmed: spaces in a code can be part of it.
            guard let text else {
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

            self.reading = Task {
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
                    let isCancelled = Task.isCancelled
                    await MainActor.run {
                        NotificationCenter.default.post(name: .ocrCaptureDidFinish, object: CaptureRequest.Outcome.failed(error))
                    }
                    if isCancelled { return }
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

                async let foundCodes = Task.detached(priority: .userInitiated) {
                    (try? RecognizedCode.find(in: image)) ?? []
                }.value
                let blocks = try? await TextRecognitionService.recognizeTextBlocks(in: image)
                let codes = await foundCodes
                let content = blocks == nil && codes.isEmpty ? nil : CopiedContent(blocks: blocks ?? [], codes: codes)

                let isCancelled = Task.isCancelled
                await MainActor.run {
                    guard !isCancelled else {
                        NotificationCenter.default.post(name: .ocrCaptureDidFinish, object: nil)
                        return
                    }
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let screen = NSScreen.screens.first { $0.frame.contains(center) }
                    switch RecognitionOutcome(
                        text: content?.text,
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
                        // A link is only ever copied. What a code says to open can't be trusted.
                        if PasteboardHelper.copyText(text) {
                            PasteboardHelper.showStatus(
                                content?.message ?? "Copied", systemImage: "checkmark.circle.fill", on: screen
                            )
                        } else {
                            PasteboardHelper.showStatus("Couldn’t copy text", systemImage: "exclamationmark.triangle", on: screen)
                        }
                    }
                    let text = recognized?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    NotificationCenter.default.post(name: .ocrCaptureDidFinish, object: CaptureRequest.Outcome.text(text))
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
