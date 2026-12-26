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

    func testFilesWithoutARecordAreNeitherListedNorDeleted() throws {
        let capture = try addCapture()
        // The readable one could be from a store that was moved aside.
        let strays = [
            "notes.txt", "report.pdf", "\(UUID().uuidString).pdf", "\(UUID().uuidString.lowercased()).png",
            "\(UUID().uuidString).png",
        ].map { originals.appendingPathComponent($0) }
        let png = try Data(contentsOf: original(capture))
        for url in strays {
            try png.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: url.path)
        }

        manager = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
        XCTAssertEqual(manager.fetchAll().map(\.id), [capture])
        manager.deleteOlderThan(days: 1)
        manager.clearAll()
        flushMainQueue()

        XCTAssertFalse(FileManager.default.fileExists(atPath: original(capture).path))
        for url in strays { XCTAssertEqual(try? Data(contentsOf: url), png, url.lastPathComponent) }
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
        XCTAssertNil(save(UUID()).copy)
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

    // MARK: - When something goes wrong

    func testUnavailableStoreWritesNoCopiesAndDeletesNone() throws {
        let store = directory.appendingPathComponent("History.store")
        let earlier = try addCapture()
        manager = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.path) }

        manager = HistoryManager(storeURL: store)
        XCTAssertFalse(manager.keepsCopies)
        let id = try addCapture()
        XCTAssertEqual(manager.fetchAll().map(\.id), [id], "history is in memory now")
        XCTAssertEqual(try copies(), [earlier])
        manager.clearAll()
        flushMainQueue()

        manager = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.path)
        manager = HistoryManager(storeURL: store)
        XCTAssertTrue(manager.keepsCopies)
        XCTAssertEqual(manager.fetchAll().map(\.id), [earlier])
        XCTAssertEqual(try copies(), [earlier])
    }

    func testCaptureInterruptedBeforeItsRecordWasUpdatedIsRepairedAtLaunch() throws {
        let id = UUID()
        manager.saveCapture(result: result(), recordID: id)
        flushMainQueue()
        XCTAssertNotNil(save(id).copy)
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
        XCTAssertEqual(manager.fetchAll().map(\.applicationName), ["Safari", "Safari"])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path)
        manager.clearAll()
        flushMainQueue()
        XCTAssertEqual(try copies(), [])
        XCTAssertTrue(manager.fetchAll().isEmpty)
    }

    func testCopyThatCannotBeReachedKeepsItsRecord() throws {
        let id = try addCapture()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: originals.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path) }

        manager.delete(recordID: id)
        flushMainQueue()
        XCTAssertEqual(manager.fetchAll().map(\.id), [id], "the picture is still there")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path)
        manager.delete(recordID: id)
        flushMainQueue()
        XCTAssertTrue(manager.fetchAll().isEmpty)
        XCTAssertEqual(try copies(), [])
    }

    func testCopyLeftBehindBySavingToAFileStillGoesWithItsRecord() throws {
        for permissions in [0o555, 0o000] {
            let id = try addCapture()
            let file = directory.appendingPathComponent("saved.png")
            try Data("the user's".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: originals.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path) }

            manager.updateFile(recordID: id, url: file, fileSize: 10)
            flushMainQueue()
            manager.delete(recordID: id)
            flushMainQueue()
            XCTAssertEqual(manager.fetchAll().map(\.filePath), [file.path], "its copy is still there")

            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: originals.path)
            XCTAssertEqual(try copies(), [id])
            manager = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
            manager.delete(recordID: id)
            flushMainQueue()
            XCTAssertTrue(manager.fetchAll().isEmpty)
            XCTAssertEqual(try copies(), [])
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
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
            options: CaptureOptions(saveToFile: false), historyDirectory: directory, keepsCopy: manager.keepsCopies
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
