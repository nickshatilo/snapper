import XCTest
@testable import Snapper

final class HistoryManagerTests: XCTestCase {
    func testRemovingManagedFilesPreservesExportAndDeletesThumbnail() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let exportedURL = directory.appendingPathComponent("exported.png")
        let id = UUID()
        let thumbnailURL = directory.appendingPathComponent("\(id.uuidString).png")
        try Data("export".utf8).write(to: exportedURL)
        try Data("thumbnail".utf8).write(to: thumbnailURL)

        let record = CaptureRecord(
            id: id,
            captureType: "area",
            width: 100,
            height: 100,
            filePath: exportedURL.path,
            thumbnailPath: thumbnailURL.path
        )

        let managed = try XCTUnwrap(HistoryManager.managedThumbnail(for: record, in: directory))
        HistoryManager.removeManagedFile(at: managed)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: exportedURL.path),
            "Removing history must not delete the user's exported screenshot"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: thumbnailURL.path),
            "Removing history should delete the app-owned thumbnail"
        )
    }
}

/// Captures without a screenshot file keep a full-size copy next to the store.
@MainActor
final class HistoryOriginalsTests: XCTestCase {
    private let image = EditorFixTests.Bitmap(width: 8, height: 6).image()
    private var directory: URL!
    private var manager: HistoryManager!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
    }

    override func tearDown() async throws {
        manager = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testCopyGoesWithItsRecordOrOnceThereIsAFile() throws {
        let saved = try addCapture(), deleted = try addCapture(), kept = try addCapture()
        XCTAssertEqual(try copies(), [saved, deleted, kept])

        manager.updateFile(recordID: saved, url: directory.appendingPathComponent("saved.png"), fileSize: 9)
        manager.delete(recordID: deleted)
        flushMainQueue()

        XCTAssertEqual(try copies(), [kept])
        XCTAssertEqual(Set(manager.fetchAll().map(\.id)), [saved, kept])
    }

    func testRetentionRemovesOldCopiesOnly() throws {
        let old = try addCapture(daysAgo: 40), recent = try addCapture(daysAgo: 2)
        // The store that listed these was replaced, so only their age counts.
        let oldOrphan = UUID(), recentOrphan = UUID()
        for (id, days) in [(oldOrphan, 40), (recentOrphan, 2)] {
            XCTAssertTrue(HistoryManager.saveOriginal(Data("png".utf8), for: id, in: directory))
            try setCopyAge(id, days: days)
        }
        // A copy can look older than its record, which decides.
        try setCopyAge(recent, days: 40)
        XCTAssertEqual(try copies(), [old, recent, oldOrphan, recentOrphan])

        manager.deleteOlderThan(days: 30)
        flushMainQueue()
        XCTAssertEqual(try copies(), [recent, recentOrphan])

        manager.clearAll()
        flushMainQueue()
        XCTAssertEqual(try copies(), [])
    }

    func testCopyWrittenAfterItIsNoLongerNeededIsRemoved() throws {
        let deleted = UUID(), savedByHand = UUID()
        for id in [deleted, savedByHand] { manager.saveCapture(result: result(), recordID: id) }
        flushMainQueue()
        manager.delete(recordID: deleted)
        let file = directory.appendingPathComponent("by hand.png")
        manager.updateFile(recordID: savedByHand, url: file, fileSize: 9)
        flushMainQueue()

        for id in [deleted, savedByHand] { finishSave(id) }

        XCTAssertEqual(try copies(), [])
        XCTAssertEqual(manager.fetchAll().map(\.filePath), [file.path])
        XCTAssertEqual(manager.fetchAll().map(\.fileSize), [9])
    }

    // MARK: - Helpers

    private func result(daysAgo: Int = 0) -> CaptureResult {
        CaptureResult(
            image: image, mode: .area, timestamp: Date(timeIntervalSinceNow: -86_400 * Double(daysAgo)),
            sourceRect: .zero, windowName: nil, applicationName: nil, scale: 1
        )
    }

    private func addCapture(daysAgo: Int = 0) throws -> UUID {
        let id = UUID()
        manager.saveCapture(result: result(daysAgo: daysAgo), recordID: id)
        flushMainQueue()
        finishSave(id)
        return id
    }

    private func finishSave(_ id: UUID) {
        manager.captureSaved(CaptureCoordinator.save(
            result(), recordID: id, thumbnail: nil, exportData: nil,
            options: CaptureOptions(saveToFile: false), historyDirectory: directory
        ))
    }

    private func setCopyAge(_ id: UUID, days: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -86_400 * Double(days))],
            ofItemAtPath: directory.appendingPathComponent("originals/\(id.uuidString).png").path
        )
    }

    private func copies() throws -> Set<UUID> {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("originals").path)
        return Set(try names.map { try XCTUnwrap(UUID(uuidString: ($0 as NSString).deletingPathExtension)) })
    }

    /// History writes are queued on the main queue, so a block queued behind
    /// them runs once they are done.
    private func flushMainQueue() {
        let flushed = expectation(description: "Main queue flushed")
        DispatchQueue.main.async { flushed.fulfill() }
        wait(for: [flushed], timeout: 5)
    }
}
