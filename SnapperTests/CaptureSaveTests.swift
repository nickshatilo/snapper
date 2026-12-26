import AppKit
import XCTest
@testable import Snapper

/// Makes writes past `bytes` in any file fail, as on a full disk, while `body` runs.
@MainActor
func withFailingWrites<T>(past bytes: Int, _ body: () async throws -> T) async rethrows -> T {
    signal(SIGXFSZ, SIG_IGN)
    var original = rlimit()
    getrlimit(RLIMIT_FSIZE, &original)
    var limited = original
    limited.rlim_cur = rlim_t(bytes)
    setrlimit(RLIMIT_FSIZE, &limited)
    defer { setrlimit(RLIMIT_FSIZE, &original) }
    return try await body()
}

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
        XCTAssertEqual(ImageUtils.loadImage(at: try XCTUnwrap(saved?.file?.url))?.image.width, 40)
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

    func testCaptureWithoutAFileCanBeReopenedFromHistoryAfterQuitting() async throws {
        let store = directory.appendingPathComponent("History.store")
        var history: HistoryManager? = HistoryManager(storeURL: store)
        let tokens = [
            center.addObserver(forName: .captureCompleted, object: nil, queue: nil) {
                guard let info = $0.object as? CaptureCompletedInfo else { return }
                history?.saveCapture(result: info.result, recordID: info.recordID)
            },
            center.addObserver(forName: .captureSaved, object: nil, queue: nil) { notification in
                guard let info = notification.object as? CaptureSavedInfo else { return }
                MainActor.assumeIsolated { history?.captureSaved(info) }
            },
        ]
        defer { tokens.forEach(center.removeObserver) }

        await coordinator.finishCapture(result: result(scale: 2), options: options(saveToFile: false))
        await waitForSaves()
        history = nil

        let reopened = HistoryManager(storeURL: store)
        let record = try XCTUnwrap(reopened.fetchAll().first)
        XCTAssertEqual(record.filePath, "")
        XCTAssertGreaterThan(record.fileSize, 0)
        let loaded = try XCTUnwrap(ImageUtils.loadImage(at: reopened.imageURL(for: record)))
        XCTAssertEqual(loaded.image.width, 40)
        XCTAssertEqual(loaded.scale, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saves.path), [])
    }

    func testCaptureThatCannotBeSavedIsKeptInHistory() throws {
        var options = options()
        options.format = .jpeg
        options.saveDirectory = directory.appendingPathComponent("missing")
        let id = UUID()

        let saved = CaptureCoordinator.save(
            result(), recordID: id, thumbnail: nil, exportData: nil, options: options, historyDirectory: directory
        )

        XCTAssertNil(saved.file)
        XCTAssertNotNil(saved.copy)
        let history = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
        let record = CaptureRecord(id: id, captureType: "area", width: 40, height: 30, filePath: "")
        XCTAssertEqual(ImageUtils.loadImage(at: history.imageURL(for: record))?.image.width, 40)
    }

    // MARK: - Failing writes

    func testCaptureIsSafeOnlyOnceHistoryHasStoredItsRecordAndCopy() async throws {
        let store = directory.appendingPathComponent("History.store")
        let history = HistoryManager(storeURL: store)
        let quickAccess = QuickAccessManager(appState: AppState(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName))))
        let tokens = connect(history, quickAccess)
        defer {
            tokens.forEach(center.removeObserver)
            quickAccess.captures.map(\.id).forEach(quickAccess.removeCapture)
        }

        // Too little for the database, enough for these small pictures.
        try await withFailingWrites(past: 4096) {
            for _ in 0..<21 {
                await coordinator.finishCapture(result: result(), options: options(saveToFile: false))
                await waitForSaves()
            }
            XCTAssertEqual(try copies().count, 21, "a record that wasn't stored is not a deleted one")
        }
        XCTAssertEqual(quickAccess.captures.count, 21, "none may be trimmed")
        XCTAssertEqual(quickAccess.onlyCopyCount, 21)
        XCTAssertEqual(storedSizes(in: store), [:], "nothing was stored")

        // The disk has room again.
        await coordinator.finishCapture(result: result(), options: options(saveToFile: false))
        await waitForSaves()
        XCTAssertEqual(quickAccess.onlyCopyCount, 21)
        XCTAssertEqual(Array(storedSizes(in: store).keys), [quickAccess.captures[0].recordID])

        // Discarding one still removes its copy, although it has no record.
        history.delete(recordID: try XCTUnwrap(quickAccess.captures.last?.recordID))
        await waitForMainQueue()
        XCTAssertEqual(try copies().count, 21)
    }

    func testRecordThatCouldNotBeStoredAtFirstIsStoredWithItsCopy() async throws {
        let store = directory.appendingPathComponent("History.store")
        let history = HistoryManager(storeURL: store)
        let id = UUID()
        await withFailingWrites(past: 4096) {
            history.saveCapture(result: result(), recordID: id)
            await waitForMainQueue()
        }

        history.captureSaved(CaptureCoordinator.save(
            result(), recordID: id, thumbnail: nil, exportData: nil,
            options: options(saveToFile: false), historyDirectory: directory
        ))

        XCTAssertGreaterThan(try XCTUnwrap(storedSizes(in: store)[id]), 0)
        XCTAssertEqual(try copies().count, 1)
    }

    func testCaptureDiscardedBeforeItsRecordCouldBeStoredStaysGone() async throws {
        let store = directory.appendingPathComponent("History.store")
        let history = HistoryManager(storeURL: store)
        let id = UUID()
        await withFailingWrites(past: 4096) {
            history.saveCapture(result: result(), recordID: id)
            await waitForMainQueue()
        }
        history.delete(recordID: id)
        await waitForMainQueue()

        // Its save was still running.
        history.captureSaved(CaptureCoordinator.save(
            result(), recordID: id, thumbnail: nil, exportData: nil,
            options: options(saveToFile: false), historyDirectory: directory
        ))

        XCTAssertEqual(storedSizes(in: store), [:])
        XCTAssertEqual(try copies(), [])
    }

    func testCutOffFileIsNotASavedCapture() async throws {
        let existing = directory.appendingPathComponent("existing.png")
        try Data("earlier version".utf8).write(to: existing)
        for format in ImageFormat.allCases {
            await withFailingWrites(past: 24) {
                XCTAssertFalse(ImageUtils.save(image, to: existing, format: format), "\(format)")
            }
            XCTAssertEqual(try Data(contentsOf: existing), Data("earlier version".utf8), "\(format)")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["Saves", "existing.png"])

            var options = options()
            options.format = format
            let encoded = ImageUtils.encodedData(image, format: format, scale: 1)
            for exportData in [nil, encoded] {
                let saved = await withFailingWrites(past: 24) {
                    CaptureCoordinator.save(
                        result(), recordID: UUID(), thumbnail: nil, exportData: exportData,
                        options: options, historyDirectory: directory, keepsCopy: false
                    )
                }
                XCTAssertNil(saved.file, "\(format)")
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: saves.path), [], "no placeholder may stay")
            }
        }
    }

    // MARK: - Helpers

    /// As the app delegate does.
    private func connect(_ history: HistoryManager, _ quickAccess: QuickAccessManager) -> [NSObjectProtocol] {
        [
            center.addObserver(forName: .captureCompleted, object: nil, queue: nil) {
                guard let info = $0.object as? CaptureCompletedInfo else { return }
                quickAccess.addCapture(info)
                history.saveCapture(result: info.result, recordID: info.recordID)
            },
            center.addObserver(forName: .captureSaved, object: nil, queue: nil) { notification in
                guard let info = notification.object as? CaptureSavedInfo else { return }
                MainActor.assumeIsolated { quickAccess.finishSave(history.captureSaved(info)) }
            },
        ]
    }

    /// What another launch would find.
    private func storedSizes(in store: URL) -> [UUID: Int] {
        let history = HistoryManager(storeURL: store)
        return withExtendedLifetime(history) {
            Dictionary(uniqueKeysWithValues: history.fetchAll().map { ($0.id, $0.fileSize) })
        }
    }

    private func copies() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("originals").path)
    }

    private func waitForMainQueue() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    private func result(scale: CGFloat = 1) -> CaptureResult {
        CaptureResult(
            image: image, mode: .area, timestamp: Date(), sourceRect: .zero,
            windowName: nil, applicationName: nil, scale: scale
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
