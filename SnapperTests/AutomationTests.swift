import AppKit
import XCTest
@testable import Snapper

final class AutomationTests: XCTestCase {
    func testLinksOnlyReachWhatTheyName() throws {
        let known: [(String, URLCommand)] = [
            ("snapper://capture/area", .capture(.area)),
            ("SNAPPER://Capture/window/", .capture(.window)),
            ("snapper://capture/scroll", .capture(.scroll)),
            ("snapper://capture/text", .capture(.ocr)),
            // Nothing is captured without a click or a countdown.
            ("snapper://capture/screen", .capture(.fullscreen, seconds: 3)),
            ("snapper://capture/timer", .capture(.fullscreen, seconds: 3)),
            ("snapper://capture/timer?seconds=60", .capture(.fullscreen, seconds: 60)),
            ("snapper://history", .history),
            ("snapper://settings", .settings),
        ]
        for (link, command) in known {
            XCTAssertEqual(URLCommand(try XCTUnwrap(URL(string: link))), command, link)
        }

        let unknown = [
            "snapper://", "snapper:capture/area", "snapper:///capture/area", "https://capture/area", "file:///capture/area",
            "snapper://capture", "snapper://capture/", "snapper://capture/fullscreen", "snapper://capture/area/now",
            "snapper://capture/../history", "snapper://history/clear", "snapper://delete",
            "snapper://capture/screen?path=/tmp/a.png", "snapper://capture/area?", "snapper://settings?saveDirectory=/tmp",
            "snapper://capture/screen?seconds=0", "snapper://capture/timer?seconds=2", "snapper://capture/timer?seconds=61",
            "snapper://capture/timer?seconds=", "snapper://capture/timer?seconds", "snapper://capture/timer?seconds=5.5",
            "snapper://capture/timer?seconds=5&seconds=6", "snapper://capture/timer?seconds=5&path=/tmp/a.png",
            "snapper://capture/timer?Seconds=5", "snapper://user@capture/area", "snapper://capture:80/area", "snapper://capture/area#x",
        ]
        for link in unknown {
            XCTAssertNil(URLCommand(try XCTUnwrap(URL(string: link))), link)
        }
    }

    /// Journeys can't run a shortcut without someone adding it in the app first.
    @MainActor
    func testActionsEndWithWhatWasCapturedOrAnError() async throws {
        let center = NotificationCenter()
        let pasteboard = NSPasteboard.withUniqueName()
        let suite = "AutomationTests-\(UUID().uuidString)"
        let appState = AppState(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        defer {
            pasteboard.releaseGlobally()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        var isGranted = true
        let automation = Automation(notificationCenter: center, pasteboard: pasteboard) { isGranted }
        var capture: () -> Void = {}
        let starts = center.publisher(for: .startCapture).sink { _ in
            appState.isCapturing = true
            DispatchQueue.main.async { capture(); appState.isCapturing = false }
        }
        defer { starts.cancel() }
        func assertError(_ expected: AutomationError, _ action: () async throws -> Void) async {
            do { try await action(); XCTFail("expected \(expected)") } catch { XCTAssertEqual(error as? AutomationError, expected) }
        }

        // The first one is asked for before Snapper is ready.
        let early = Task { try await automation.picture(.area) }
        await Task.yield()
        automation.start(appState: appState)
        await assertError(.nothingCaptured) { _ = try await early.value }
        await assertError(.noText) { _ = try await automation.text() }

        let image = EditorFixTests.Bitmap(width: 8, height: 6).image()
        let result = CaptureResult(
            image: image, mode: .area, timestamp: Date(), sourceRect: .zero, windowName: nil, applicationName: nil, scale: 1
        )
        capture = {
            let id = UUID()
            center.post(name: .captureCompleted, object: CaptureCompletedInfo(recordID: id, result: result, thumbnail: nil, isSaving: false))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                center.post(name: .captureSaved, object: CaptureSavedInfo(recordID: id, result: result, file: nil, thumbnailURL: nil))
            }
        }
        let file = try await automation.picture(.area)
        XCTAssertEqual(NSBitmapImageRep(data: file.data)?.pixelsWide, 8)

        capture = { PasteboardHelper.copyText("Lakeside", to: pasteboard) }
        let text = try await automation.text()
        XCTAssertEqual(text, "Lakeside")

        appState.isCapturing = true
        await assertError(.busy) { _ = try await automation.picture(.area) }
        appState.isCapturing = false
        isGranted = false
        await assertError(.needsScreenRecording) { _ = try await automation.text() }
    }
}
