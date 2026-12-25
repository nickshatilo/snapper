import SwiftData
import XCTest
@testable import Snapper

@MainActor
final class HistoryLibraryTests: XCTestCase {
    private var directory: URL!
    private var manager: HistoryManager!
    private var library: HistoryLibrary!
    private var observer: NSObjectProtocol!
    private var fetchCount = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manager = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
        let library = HistoryLibrary { [unowned self] in
            fetchCount += 1
            return manager.fetchAll()
        }
        self.manager = manager
        self.library = library
        observer = NotificationCenter.default.addObserver(
            forName: .historyDidChange, object: nil, queue: nil
        ) { notification in
            MainActor.assumeIsolated { library.historyDidChange(notification) }
        }
    }

    override func tearDown() async throws {
        NotificationCenter.default.removeObserver(observer!)
        observer = nil
        library = nil
        manager = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testRecognizedTextIsSearchableWithoutRefetching() throws {
        let id = try insertCapture()
        try insertCapture()
        XCTAssertEqual(fetchCount, 2)
        library.query = "invoice"
        library.updateResults()
        XCTAssertTrue(library.results.isEmpty)

        HistoryManager.storeRecognizedText("Invoice 42", for: id, in: manager.modelContainer)

        XCTAssertEqual(library.results.map(\.id), [id], "An active search should pick up the new text")
        XCTAssertEqual(fetchCount, 2, "New text must not refetch the library")
    }

    func testRecognizedTextWithoutSearchLeavesResultsForALaterSearch() throws {
        let id = try insertCapture()
        try insertCapture()
        let shown = library.results.map(\.id)
        // Not applied yet, so filtering again would empty the results.
        library.selectedFilter = .window

        HistoryManager.storeRecognizedText("Invoice 42", for: id, in: manager.modelContainer)

        XCTAssertEqual(library.results.map(\.id), shown, "Without a search there is nothing to filter again")
        XCTAssertEqual(fetchCount, 2)
        library.selectedFilter = nil
        library.query = "invoice"
        library.updateResults()
        XCTAssertEqual(library.results.map(\.id), [id])
        XCTAssertEqual(fetchCount, 2)
    }

    func testInsertFileUpdateAndDeleteStillReload() throws {
        let id = try insertCapture()
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(library.results.map(\.id), [id])

        manager.updateFile(recordID: id, url: directory.appendingPathComponent("saved.png"), fileSize: 1234)
        flushMainQueue()
        XCTAssertEqual(fetchCount, 2)
        XCTAssertEqual(library.totalSize, 1234)

        manager.delete(recordID: id)
        flushMainQueue()
        XCTAssertEqual(fetchCount, 3)
        XCTAssertTrue(library.records.isEmpty)
        XCTAssertTrue(library.results.isEmpty)
        XCTAssertEqual(library.totalSize, 0)
    }

    @discardableResult
    private func insertCapture() throws -> UUID {
        let id = UUID()
        let result = CaptureResult(
            image: EditorFixTests.Bitmap(width: 4, height: 4).image(), mode: .area, timestamp: Date(),
            sourceRect: .zero, windowName: nil, applicationName: nil, scale: 1
        )
        manager.saveCapture(result: result, savedURL: nil, thumbnailURL: nil, recordID: id)
        flushMainQueue()
        return id
    }

    /// History writes are queued on the main queue, so a block queued behind
    /// them runs once they are done.
    private func flushMainQueue() {
        let flushed = expectation(description: "Main queue flushed")
        DispatchQueue.main.async { flushed.fulfill() }
        wait(for: [flushed], timeout: 5)
    }
}
