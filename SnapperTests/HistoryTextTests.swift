import AppKit
import XCTest
@testable import Snapper

/// Which captures get their text read, and when. Each picture has its own
/// width, which tells them apart.
@MainActor
final class HistoryTextTests: XCTestCase {
    private var directory: URL!
    private var store: URL { directory.appendingPathComponent("History.store") }
    private var read: [Int] = []
    private var texts: [Int: String] = [:]

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testMissedCapturesAreReadOnceNewestFirstAndOldOnesNever() async throws {
        var history = launch()
        try add(10, daysAgo: 1, to: history)
        try add(11, daysAgo: 3, to: history)
        try add(12, daysAgo: 0, to: history)
        // From before reading was recorded, so this could be any old capture.
        try add(13, daysAgo: 30, to: history)
        try add(14, daysAgo: 0, text: "read before", to: history)
        texts = [10: "ten", 11: "  \n"]

        history = launch()
        history.readMissedText()
        try await waitUntil { self.read.count == 3 && !self.isWaiting(history) }
        XCTAssertEqual(read, [12, 10, 11])
        XCTAssertEqual(ocrTexts(history), [10: "ten", 11: "", 12: "", 13: nil, 14: "read before"])

        // Those without any text count as read as well.
        history = launch()
        history.readMissedText()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(read, [12, 10, 11])
    }

    func testCaptureThatIsGoneOrChangedIsSkipped() async throws {
        let history = launch()
        let started = expectation(description: "Reading the first")
        var finishFirst: CheckedContinuation<Void, Never>?
        history.recognizeText = { @MainActor [self] image in
            read.append(image.width)
            if image.width == 10 {
                await withCheckedContinuation { finishFirst = $0; started.fulfill() }
            }
            if image.width == 15 { throw CancellationError() }
            return "text"
        }
        let ids = try (10...16).map { try add($0, daysAgo: 0, to: history) }
        history.readText(of: ids[0])
        await fulfillment(of: [started], timeout: 10)
        // The rest wait, and only one is read at a time.
        for id in ids.dropFirst() { history.readText(of: id) }
        history.delete(recordID: ids[1])
        try FileManager.default.moveItem(at: file(12), to: file(99))
        try Data("another document".utf8).write(to: file(13), options: .atomic)
        // Saved elsewhere by hand meanwhile, so read from there.
        let other = directory.appendingPathComponent("by hand.png")
        XCTAssertTrue(ImageUtils.save(image(24), to: other, format: .png))
        history.updateFile(recordID: ids[4], url: other, fileSize: try XCTUnwrap(SavedFile(other)).size)
        await waitForMainQueue()
        XCTAssertEqual(read, [10])

        finishFirst?.resume()
        try await waitUntil { self.read.count == 4 && !self.isWaiting(history) }

        XCTAssertEqual(read, [10, 16, 15, 24])
        // Those that couldn't be read aren't taken for captures without text.
        XCTAssertEqual(ocrTexts(history), [10: "text", 12: nil, 13: nil, 14: "text", 15: nil, 16: "text"])
    }

    // MARK: - Helpers

    private func launch() -> HistoryManager {
        let history = HistoryManager(storeURL: store)
        history.recognizeText = { @MainActor [self] image in
            read.append(image.width)
            return texts[image.width] ?? ""
        }
        return history
    }

    private func image(_ width: Int) -> CGImage { EditorFixTests.Bitmap(width: width, height: 8).image() }

    private func file(_ width: Int) -> URL { directory.appendingPathComponent("\(width).png") }

    @discardableResult
    private func add(_ width: Int, daysAgo: Int, text: String? = nil, to history: HistoryManager) throws -> UUID {
        XCTAssertTrue(ImageUtils.save(image(width), to: file(width), format: .png))
        let record = CaptureRecord(
            timestamp: Date(timeIntervalSinceNow: -86_400 * Double(daysAgo) - 60), captureType: "area", width: width, height: 8,
            filePath: file(width).path, fileSize: try XCTUnwrap(SavedFile(file(width))).size, ocrText: text
        )
        let id = record.id
        history.modelContainer.mainContext.insert(record)
        try history.modelContainer.mainContext.save()
        return id
    }

    private func ocrTexts(_ history: HistoryManager) -> [Int: String?] {
        Dictionary(uniqueKeysWithValues: history.fetchAll().map { ($0.width, $0.ocrText) })
    }

    /// Whether anything that was read isn't stored yet.
    private func isWaiting(_ history: HistoryManager) -> Bool {
        Mirror(reflecting: history).children.first { $0.label == "isReadingText" }?.value as? Bool ?? true
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition())
    }

    private func waitForMainQueue() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }
}
