import AppIntents
import AppKit
import UniformTypeIdentifiers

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

enum AutomationError: Error, CustomLocalizedStringResourceConvertible {
    case needsScreenRecording, needsAccessibility, busy, nothingCaptured, noText

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .needsScreenRecording:
            "Allow Snapper in System Settings → Privacy & Security → Screen Recording, then open Snapper again."
        case .needsAccessibility:
            "Allow Snapper in System Settings → Privacy & Security → Accessibility to scroll other apps."
        case .busy: "Snapper is already taking a capture."
        case .nothingCaptured: "Nothing was captured."
        case .noText: "No text was copied."
        }
    }
}

extension Automation {
    /// Takes a capture and returns it once it is saved. Throws when it was
    /// cancelled or failed, which stops the shortcut before it uses nothing.
    func picture(_ mode: CaptureMode, seconds: Int? = nil) async throws -> IntentFile {
        let appState = try await readyToCapture()
        if mode == .scroll, !PermissionChecker.isAccessibilityGranted(), !CGPreflightPostEventAccess() {
            throw AutomationError.needsAccessibility
        }
        var recordID: UUID?
        var saved: CaptureSavedInfo?
        let watchers = [
            notificationCenter.publisher(for: .captureCompleted).sink {
                recordID = recordID ?? ($0.object as? CaptureCompletedInfo)?.recordID
            },
            notificationCenter.publisher(for: .captureSaved).sink {
                guard let info = $0.object as? CaptureSavedInfo, info.recordID == recordID else { return }
                saved = info
            },
        ]
        defer { watchers.forEach { $0.cancel() } }

        startCapture(mode, seconds: seconds)
        // Every capture ends its reservation, and every completed one is
        // followed by its save. Stopping the shortcut ends the wait too.
        while appState.isCapturing || (recordID != nil && saved == nil) {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let saved else { throw AutomationError.nothingCaptured }
        guard let file = await Task.detached(operation: { Self.file(for: saved) }).value else {
            throw AutomationError.nothingCaptured
        }
        return file
    }

    /// Copies text as the shortcut does and returns it too.
    func text() async throws -> String {
        let appState = try await readyToCapture()
        startCapture(.ocr)
        // The text is copied in the same moment the capture ends, so a change
        // seen before that is something else that was copied meanwhile.
        var changeCount = pasteboard.changeCount
        while appState.isCapturing {
            changeCount = pasteboard.changeCount
            try await Task.sleep(for: .milliseconds(50))
        }
        guard pasteboard.changeCount != changeCount, let text = pasteboard.string(forType: .string) else {
            throw AutomationError.noText
        }
        return text
    }

    private func readyToCapture() async throws -> AppState {
        let appState = await launched()
        guard isScreenCaptureGranted() else { throw AutomationError.needsScreenRecording }
        guard !appState.isCapturing else { throw AutomationError.busy }
        return appState
    }

    /// Passes on the bytes, not the path, which another app may not be
    /// allowed to read and which can be moved before the next action runs.
    private nonisolated static func file(for capture: CaptureSavedInfo) -> IntentFile? {
        if let file = capture.file, let data = try? Data(contentsOf: file.url) {
            return IntentFile(
                data: data, filename: file.url.lastPathComponent, type: UTType(filenameExtension: file.url.pathExtension)
            )
        }
        return ImageUtils.encodedData(capture.result.image, format: .png, scale: capture.result.scale).map {
            IntentFile(data: $0, filename: "Snapper Screenshot.png", type: .png)
        }
    }
}
