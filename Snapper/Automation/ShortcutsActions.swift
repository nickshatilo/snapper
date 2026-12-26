import AppIntents
import CoreGraphics

/// The Shortcuts app's actions. Their captures look and are kept like any other.
struct CaptureAreaIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Area"
    static let description = IntentDescription("Lets you select an area of the screen and returns the picture.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await Automation.shared.picture(.area))
    }
}

struct CaptureWindowIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Window"
    static let description = IntentDescription("Lets you click a window and returns the picture.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await Automation.shared.picture(.window))
    }
}

struct CaptureScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Screen"
    static let description = IntentDescription("Captures all displays in one picture and returns it.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await Automation.shared.picture(.fullscreen))
    }
}

struct TimerCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Timer Capture"
    static let description = IntentDescription("Counts down, captures all displays in one picture and returns it.")

    @Parameter(title: "Seconds", default: 3, inclusiveRange: (1, 60))
    var seconds: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Capture the screen after \(\.$seconds) seconds")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await Automation.shared.picture(.fullscreen, seconds: seconds))
    }
}

struct CaptureScrollIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Scroll"
    static let description = IntentDescription("Lets you select a scrolling pane, scrolls it and returns one long picture.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        .result(value: try await Automation.shared.picture(.scroll))
    }
}

struct CaptureTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Text"
    static let description = IntentDescription("Lets you select an area of the screen, then copies and returns its text.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await Automation.shared.text())
    }
}

enum AutomationError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case needsScreenRecording, needsAccessibility, busy, nothingCaptured, noText
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .needsScreenRecording:
            "Allow Snapper in System Settings → Privacy & Security → Screen Recording, then open Snapper again."
        case .needsAccessibility:
            "Allow Snapper in System Settings → Privacy & Security → Accessibility to scroll other apps."
        case .busy: "Snapper is already taking a capture."
        case .nothingCaptured: "Nothing was captured."
        case .noText: "No text was found."
        case .failed(let reason): "\(reason)"
        }
    }
}

extension Automation {
    /// The captured picture itself, in the format chosen in Settings. Throws
    /// without one, which stops the shortcut before it goes on with nothing.
    func picture(_ mode: CaptureMode, seconds: Int? = nil) async throws -> IntentFile {
        if mode == .scroll, !PermissionChecker.isAccessibilityGranted(), !CGPreflightPostEventAccess() {
            throw AutomationError.needsAccessibility
        }
        guard case .image(let result) = try check(await capture(mode, seconds: seconds)) else {
            throw AutomationError.nothingCaptured
        }
        let appState = await launched()
        let format = appState.imageFormat, quality = appState.jpegQuality
        // Its file can already have been moved, changed or replaced.
        let data = await Task.detached(priority: .userInitiated) {
            ImageUtils.encodedData(result.image, format: format, jpegQuality: quality, scale: result.scale)
        }.value
        guard let data else { throw AutomationError.nothingCaptured }
        let name = QuickAccessCapture.saveName(for: result.timestamp)
        return IntentFile(data: data, filename: "\(name).\(format.fileExtension)", type: format.contentType)
    }

    /// Copies text as the shortcut does and returns it too.
    func text() async throws -> String {
        guard case .text(let text) = try check(await capture(.ocr)), !text.isEmpty else {
            throw AutomationError.noText
        }
        return text
    }

    private func check(_ outcome: CaptureRequest.Outcome) throws -> CaptureRequest.Outcome {
        switch outcome {
        case .image, .text: return outcome
        case .cancelled: throw AutomationError.nothingCaptured
        case .busy: throw AutomationError.busy
        case .failed(CaptureError.permissionDenied): throw AutomationError.needsScreenRecording
        case .failed(let error): throw AutomationError.failed(error.localizedDescription)
        }
    }
}
