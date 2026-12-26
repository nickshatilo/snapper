import AppKit
import XCTest
@testable import Snapper

/// A capture is shown first, then copied and saved behind its thumbnail.
@MainActor
final class CaptureSaveTests: XCTestCase {
    private let image = EditorFixTests.Bitmap(width: 40, height: 30).image()
    private let center = NotificationCenter()
    private var directory: URL!
    private var saves: URL!
    private var suiteName = ""
    private var pasteboard: NSPasteboard!
    private var coordinator: CaptureCoordinator!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaptureSaveTests-\(UUID().uuidString)", isDirectory: true)
        saves = directory.appendingPathComponent("Saves", isDirectory: true)
        try FileManager.default.createDirectory(at: saves, withIntermediateDirectories: true)
        suiteName = "CaptureSaveTests-\(UUID().uuidString)"
        pasteboard = NSPasteboard.withUniqueName()
        coordinator = CaptureCoordinator(
            appState: AppState(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName))),
            notificationCenter: center, pasteboard: pasteboard, historyDirectory: directory
        )
    }

    override func tearDown() async throws {
        coordinator = nil
        pasteboard.releaseGlobally()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try FileManager.default.removeItem(at: directory)
    }

    func testCaptureIsShownBeforeItIsSavedAndQuitWaitsForTheSave() async throws {
        var events: [String] = []
        let shown = center.addObserver(forName: .captureCompleted, object: nil, queue: nil) { [self] in
            let info = $0.object as? CaptureCompletedInfo
            XCTAssertNotNil(info?.thumbnail)
            XCTAssertEqual(info?.isSaving, true)
            XCTAssertNil(pasteboard.data(forType: .png), "nothing may hold up the thumbnail")
            XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: saves.path), [])
            events.append("shown")
        }
        var saved: CaptureSavedInfo?
        let finished = center.addObserver(forName: .captureSaved, object: nil, queue: nil) {
            saved = $0.object as? CaptureSavedInfo
            events.append("saved")
        }
        defer { [shown, finished].forEach(center.removeObserver) }

        await coordinator.finishCapture(result: result(), options: options())
        XCTAssertNotNil(pasteboard.data(forType: .png))
        let quit = expectation(description: "Quit continues")
        XCTAssertTrue(coordinator.waitForSaves { events.append("quit"); quit.fulfill() })
        await fulfillment(of: [quit], timeout: 10)

        XCTAssertEqual(events, ["shown", "saved", "quit"])
        XCTAssertEqual(ImageUtils.loadImage(at: try XCTUnwrap(saved?.savedURL))?.image.width, 40)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(saved?.thumbnailURL).path))
        XCTAssertFalse(coordinator.waitForSaves {}, "nothing left to wait for")
    }

    func testSomethingCopiedAfterTheCaptureIsNotReplaced() async {
        // As if the user copied it the moment the thumbnail appeared.
        let shown = center.addObserver(forName: .captureCompleted, object: nil, queue: nil) { [self] _ in
            PasteboardHelper.copyText("newer", to: pasteboard)
        }
        defer { center.removeObserver(shown) }

        await coordinator.finishCapture(result: result(), options: options())

        XCTAssertEqual(pasteboard.string(forType: .string), "newer")
        XCTAssertNil(pasteboard.data(forType: .png))
        await waitForSaves()
    }

    // MARK: - Helpers

    private func result() -> CaptureResult {
        CaptureResult(
            image: image, mode: .area, timestamp: Date(), sourceRect: .zero,
            windowName: nil, applicationName: nil, scale: 1
        )
    }

    private func options(saveToFile: Bool = true) -> CaptureOptions {
        CaptureOptions(saveToFile: saveToFile, saveDirectory: saves)
    }

    private func waitForSaves() async {
        let done = expectation(description: "Saves finished")
        if !coordinator.waitForSaves(then: { done.fulfill() }) { done.fulfill() }
        await fulfillment(of: [done], timeout: 10)
    }
}
