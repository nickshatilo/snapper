import AppKit
import XCTest
@testable import Snapper

@MainActor
final class AutomationTests: XCTestCase {
    private let image = EditorFixTests.Bitmap(width: 8, height: 6).image()
    private let center = NotificationCenter()
    private let pasteboard = NSPasteboard.withUniqueName()
    private let suiteName = "AutomationTests-\(UUID().uuidString)"
    private var directory: URL!
    private var appState: AppState!
    private var coordinator: CaptureCoordinator!
    private var automation: Automation!
    private var isGranted = true
    private var time: TimeInterval = 100

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        appState = AppState(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        coordinator = CaptureCoordinator(
            appState: appState, notificationCenter: center, pasteboard: pasteboard, historyDirectory: directory
        )
        automation = Automation(
            notificationCenter: center, isScreenCaptureGranted: { [unowned self] in isGranted }, now: { [unowned self] in time }
        )
        automation.start(appState: appState)
    }

    override func tearDown() async throws {
        // One that fails for lack of its folder shows an alert.
        await waitForSaves()
        automation = nil
        coordinator = nil
        // Its delayed write would bring the settings back.
        appState = nil
        pasteboard.releaseGlobally()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try FileManager.default.removeItem(at: directory)
    }

    // MARK: - Links

    func testLinksOnlyReachWhatTheyName() throws {
        let known: [(String, URLCommand)] = [
            ("snapper://capture/area", .capture(.area)),
            ("SNAPPER://Capture/window/", .capture(.window)),
            ("snapper://capture/scroll", .capture(.scroll)),
            ("snapper://capture/text", .capture(.ocr)),
            ("snapper://history", .history),
            ("snapper://settings", .settings),
        ]
        for (link, command) in known {
            XCTAssertEqual(URLCommand(try XCTUnwrap(URL(string: link))), command, link)
        }

        let unknown = [
            // These would need nobody to choose anything.
            "snapper://capture/screen", "snapper://capture/timer", "snapper://capture/timer?seconds=5",
            "snapper://", "snapper:capture/area", "snapper:///capture/area", "https://capture/area", "file:///capture/area",
            "snapper://capture", "snapper://capture/", "snapper://capture/fullscreen", "snapper://capture/area/now",
            "snapper://capture/../history", "snapper://history/clear", "snapper://delete",
            "snapper://capture/area?path=/tmp/a.png", "snapper://capture/area?", "snapper://settings?saveDirectory=/tmp",
            "snapper://user@capture/area", "snapper://capture:80/area", "snapper://capture/area#x",
        ]
        for link in unknown {
            XCTAssertNil(URLCommand(try XCTUnwrap(URL(string: link))), link)
        }
    }

    func testLinksInALoopAreHeldBackButNothingElseIs() async throws {
        var readings = 0, windows = 0
        let watchers = [
            center.publisher(for: .startOCRCapture).sink { _ in readings += 1 },
            center.publisher(for: .showHistory).merge(with: center.publisher(for: .showSettings)).sink { _ in windows += 1 },
        ]
        defer { watchers.forEach { $0.cancel() } }
        func open(_ link: String) async throws {
            automation.open([try XCTUnwrap(URL(string: link))])
            try await Task.sleep(for: .milliseconds(20))
        }

        try await open("snapper://capture/text")
        XCTAssertEqual(readings, 1)
        // The wait begins when the capture ends, however long it took.
        time += 60
        finishReading(nil)
        for _ in 0..<3 { try await open("snapper://capture/text") }
        time += 9.9
        try await open("snapper://capture/text")
        XCTAssertEqual(readings, 1)

        center.post(name: .startCapture, object: CaptureMode.ocr)
        finishReading(nil)
        XCTAssertEqual(readings, 2, "the keyboard and the menu")
        let action = Task { try await automation.text() }
        try await waitUntil { readings == 3 }
        finishReading("Lakeside")
        let text = try await action.value
        XCTAssertEqual(text, "Lakeside")

        time += 0.1
        try await open("snapper://capture/text")
        XCTAssertEqual(readings, 4)
        finishReading(nil)

        try await open("snapper://settings")
        try await open("snapper://history")
        time += 4.9
        try await open("snapper://settings")
        XCTAssertEqual(windows, 1)
        time += 0.1
        try await open("snapper://history")
        XCTAssertEqual(windows, 2)
    }

    // MARK: - Shortcuts actions

    func testCancelledActionNeverReturnsAnotherCapture() async throws {
        let action = Task { try await automation.picture(.fullscreen, seconds: 5) }
        try await waitUntil { appState.isCapturing }
        center.post(name: .timerCaptureDidFinish, object: nil)
        // Someone takes another one at once.
        center.post(name: .startCapture, object: TimerCaptureRequest(seconds: 3, mode: .area))
        await coordinator.finishCapture(result: result(), options: options)

        await assertError(.nothingCaptured) { _ = try await action.value }
    }

    func testFinishedActionDoesNotWaitForALaterCapture() async throws {
        let action = Task { try await automation.picture(.fullscreen, seconds: 5) }
        try await waitUntil { appState.isCapturing }
        await coordinator.finishCapture(result: result(), options: options)
        center.post(name: .startCapture, object: TimerCaptureRequest(seconds: 3, mode: .area))

        let done = expectation(description: "The action ends")
        Task { _ = try? await action.value; done.fulfill() }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertTrue(appState.isCapturing, "the later one goes on")
        center.post(name: .timerCaptureDidFinish, object: nil)
        let file = try await action.value
        XCTAssertEqual(NSBitmapImageRep(data: file.data)?.pixelsWide, 8)
    }

    func testTextActionReturnsItsOwnTextNotTheClipboards() async throws {
        let action = Task { try await automation.text() }
        try await waitUntil { appState.isCapturing }
        // Another app copies while Snapper is still reading.
        PasteboardHelper.copyText("a password", to: pasteboard)
        finishReading("Lakeside")
        let text = try await action.value
        XCTAssertEqual(text, "Lakeside")

        for nothing in [nil, ""] {
            let action = Task { try await automation.text() }
            try await waitUntil { appState.isCapturing }
            PasteboardHelper.copyText("a password", to: pasteboard)
            finishReading(nothing)
            await assertError(nothing == nil ? .nothingCaptured : .noText) { _ = try await action.value }
        }
    }

    func testActionReturnsTheCaptureNotWhatIsAtItsPath() async throws {
        let other = try XCTUnwrap(ImageUtils.encodedData(
            EditorFixTests.Bitmap(width: 3, height: 3).image(), format: .png, scale: 1
        ))
        let swap = center.publisher(for: .captureSaved).sink {
            guard let url = ($0.object as? CaptureSavedInfo)?.file?.url else { return XCTFail("nothing was saved") }
            XCTAssertTrue(ImageUtils.save(other, to: url))
        }
        defer { swap.cancel() }
        let action = Task { try await automation.picture(.fullscreen, seconds: 5) }
        try await waitUntil { appState.isCapturing }
        await coordinator.finishCapture(result: result(), options: options)
        let file = try await action.value
        XCTAssertEqual(NSBitmapImageRep(data: file.data)?.pixelsWide, 8)
    }

    func testStoppingAShortcutClosesItsCountdown() async throws {
        let timer = TimerCaptureController(notificationCenter: center)
        let action = Task { try await automation.picture(.fullscreen, seconds: 60) }
        try await waitUntil { appState.isCapturing && !covers().isEmpty }
        action.cancel()
        try await waitUntil { !appState.isCapturing && covers().isEmpty }
        do { _ = try await action.value; XCTFail("nothing was captured") } catch {}
        withExtendedLifetime(timer) {}
    }

    /// Cancelled before the selector can take the focus from another app.
    func testCancellingARequestClosesItsSelector() async throws {
        appState.freezeScreen = false
        for mode in [CaptureMode.area, .scroll] {
            var outcomes: [CaptureRequest.Outcome] = []
            let request = CaptureRequest(mode) { outcomes.append($0) }
            center.post(name: .startCapture, object: request)
            XCTAssertFalse(covers().isEmpty)
            request.cancel()
            try await waitUntil { !appState.isCapturing && covers().isEmpty }
            XCTAssertEqual(outcomes.count, 1)
            guard case .cancelled? = outcomes.first else { return XCTFail("\(outcomes)") }
        }
    }

    /// Too late to close anything, it still captures nothing.
    func testRequestCancelledWhileThePictureIsTakenKeepsNothing() async throws {
        let shown = center.publisher(for: .captureCompleted).sink { _ in XCTFail("the capture was kept") }
        defer { shown.cancel() }
        let action = Task { try await automation.picture(.fullscreen, seconds: 5) }
        try await waitUntil { appState.isCapturing }
        action.cancel()
        _ = try? await action.value
        await coordinator.finishCapture(result: result(), options: options)
        XCTAssertFalse(appState.isCapturing)
    }

    func testActionsSayWhyTheyCannotCapture() async throws {
        center.post(name: .startCapture, object: TimerCaptureRequest(seconds: 5, mode: .area))
        await assertError(.busy) { _ = try await self.automation.picture(.area) }
        center.post(name: .timerCaptureDidFinish, object: nil)
        isGranted = false
        await assertError(.needsScreenRecording) { _ = try await self.automation.text() }
    }

    // MARK: - Helpers

    private var options: CaptureOptions { CaptureOptions(saveDirectory: directory) }

    private func result() -> CaptureResult {
        CaptureResult(
            image: image, mode: .fullscreen, timestamp: Date(), sourceRect: .zero,
            windowName: nil, applicationName: nil, scale: 1
        )
    }

    /// As the text capture does; nil when it was cancelled.
    private func finishReading(_ text: String?) {
        center.post(name: .ocrCaptureDidFinish, object: text.map(CaptureRequest.Outcome.text))
    }

    /// Selectors and countdowns.
    private func covers() -> [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.level.rawValue >= Int(CGWindowLevelForKey(.maximumWindow)) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw XCTestError(.timeoutWhileWaiting)
    }

    private func waitForSaves() async {
        await withCheckedContinuation { done in
            if !coordinator.waitForSaves(then: { done.resume() }) { done.resume() }
        }
    }

    private func assertError(_ expected: AutomationError, _ action: () async throws -> Void) async {
        do { try await action(); XCTFail("expected \(expected)") } catch { XCTAssertEqual(error as? AutomationError, expected) }
    }
}
