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
        // A copy can look older than its record, which decides.
        try setCopyAge(recent, days: 40)
        XCTAssertEqual(try copies(), [old, recent])

        manager.deleteOlderThan(days: 30)
        flushMainQueue()
        XCTAssertEqual(try copies(), [recent])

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

    // MARK: - Files that are not ours to delete

    func testClearingHistoryLeavesOtherFilesInTheFolderAlone() throws {
        let capture = try addCapture()
        let strays = [
            "notes.txt", "report.pdf", "\(UUID().uuidString).pdf", "\(UUID().uuidString.lowercased()).png",
        ].map { originals.appendingPathComponent($0) }
        for url in strays { try Data("mine".utf8).write(to: url) }

        manager.clearAll()
        flushMainQueue()

        XCTAssertFalse(FileManager.default.fileExists(atPath: original(capture).path))
        for url in strays { XCTAssertEqual(try? Data(contentsOf: url), Data("mine".utf8), url.lastPathComponent) }
    }

    func testNothingIsWrittenOrDeletedThroughALinkedFolder() throws {
        let elsewhere = directory.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let id = UUID()
        let theirs = elsewhere.appendingPathComponent("\(id.uuidString).png")
        try Data("theirs".utf8).write(to: theirs)
        try FileManager.default.createSymbolicLink(at: originals, withDestinationURL: elsewhere)
        manager.saveCapture(result: result(), recordID: id)
        flushMainQueue()

        manager.delete(recordID: id)
        flushMainQueue()

        XCTAssertEqual(try? Data(contentsOf: theirs), Data("theirs".utf8))
        XCTAssertEqual(save(UUID()).fileSize, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).count, 1)
    }

    func testFileSavedOverACopyIsNeverDeletedAsTheCopy() throws {
        // Saved over its own copy, over another capture's, and from the editor.
        let own = try addCapture(), other = try addCapture(), target = try addCapture(), edited = try addCapture()
        manager.updateFile(recordID: own, url: original(own), fileSize: 9)
        manager.updateFile(recordID: other, url: original(target), fileSize: 9)
        flushMainQueue()
        let export = Data("a different picture".utf8)
        try export.write(to: original(edited), options: .atomic)

        for id in [own, target, edited] { manager.delete(recordID: id) }
        flushMainQueue()

        XCTAssertEqual(try copies(), [own, target, edited])
        XCTAssertEqual(try Data(contentsOf: original(edited)), export)
        XCTAssertEqual(manager.fetchAll().map(\.id), [other])
    }

    // MARK: - Copies and records that lost each other

    func testUnavailableStoreNeitherDeletesNorLosesCopies() throws {
        let store = directory.appendingPathComponent("History.store")
        let earlier = try addCapture()
        manager = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.path) }

        manager = HistoryManager(storeURL: store)
        XCTAssertEqual(manager.fetchAll().count, 0, "history is in memory now")
        let cleared = try addCapture()
        manager.clearAll()
        flushMainQueue()
        XCTAssertEqual(try copies(), [earlier], "only this session's copies may go, not \(cleared)")
        let duringOutage = try addCapture()
        manager.deleteOlderThan(days: 1)
        flushMainQueue()

        manager = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.path)
        manager = HistoryManager(storeURL: store)
        XCTAssertEqual(Set(manager.fetchAll().map(\.id)), [earlier, duringOutage])
        for record in manager.fetchAll() {
            XCTAssertEqual(ImageUtils.loadImage(at: manager.imageURL(for: record))?.image.width, 8)
            XCTAssertGreaterThan(record.fileSize, 0)
        }
    }

    func testReplacedStoreGetsRecordsForItsReadableCopies() throws {
        let store = directory.appendingPathComponent("History.store")
        let old = try addCapture(), recent = try addCapture()
        try setCopyAge(old, days: 40)
        let unreadable = UUID()
        try Data("not a picture".utf8).write(to: original(unreadable))
        manager = nil
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: store.path + suffix) }
        try Data(repeating: 0x42, count: 4096).write(to: store)

        manager = HistoryManager(storeURL: store)

        let records = manager.fetchAll()
        XCTAssertEqual(records.map(\.id), [recent, old])
        XCTAssertEqual(records.map(\.width), [8, 8])
        // Ordinary records again, so retention applies to them by their date.
        manager.deleteOlderThan(days: 30)
        flushMainQueue()
        XCTAssertEqual(try copies(), [recent, unreadable])
    }

    func testCaptureInterruptedBeforeItsRecordWasUpdatedIsRepairedAtLaunch() throws {
        let id = UUID()
        manager.saveCapture(result: result(), recordID: id)
        flushMainQueue()
        XCTAssertGreaterThan(save(id).fileSize, 0)
        // The app dies here, before `captureSaved`.
        manager = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))

        let record = try XCTUnwrap(manager.fetchAll().first)
        XCTAssertEqual(manager.fetchAll().map(\.id), [id])
        XCTAssertGreaterThan(record.fileSize, 0, "it counts as having an image")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(record.thumbnailPath)))
    }

    func testCaptureWhoseCopyCannotBeDeletedStaysInHistory() throws {
        let listed = try addCapture(), removedWhileSaving = UUID()
        let written = save(removedWhileSaving)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: originals.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path) }

        manager.delete(recordID: listed)
        flushMainQueue()
        manager.captureSaved(written)

        XCTAssertEqual(Set(manager.fetchAll().map(\.id)), [listed, removedWhileSaving])
        XCTAssertEqual(manager.fetchAll().first { $0.id == listed }?.applicationName, "Safari")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path)
        manager.clearAll()
        flushMainQueue()
        XCTAssertEqual(try copies(), [])
        XCTAssertTrue(manager.fetchAll().isEmpty)
    }

    // MARK: - Helpers

    private var originals: URL { directory.appendingPathComponent("originals", isDirectory: true) }

    private func original(_ id: UUID) -> URL { originals.appendingPathComponent("\(id.uuidString).png") }

    private func result(daysAgo: Int = 0) -> CaptureResult {
        CaptureResult(
            image: image, mode: .area, timestamp: Date(timeIntervalSinceNow: -86_400 * Double(daysAgo)),
            sourceRect: .zero, windowName: nil, applicationName: "Safari", scale: 1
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
        manager.captureSaved(save(id))
    }

    private func save(_ id: UUID) -> CaptureSavedInfo {
        CaptureCoordinator.save(
            result(), recordID: id, thumbnail: image, exportData: nil,
            options: CaptureOptions(saveToFile: false), historyDirectory: directory
        )
    }

    private func setCopyAge(_ id: UUID, days: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -86_400 * Double(days))],
            ofItemAtPath: original(id).path
        )
    }

    private func copies() throws -> Set<UUID> {
        let names = try FileManager.default.contentsOfDirectory(atPath: originals.path)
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
