import AppKit
import XCTest
@testable import Snapper

/// The overlay keeps 20 captures, but never drops the only copy of one.
@MainActor
final class QuickAccessLimitTests: XCTestCase {
    private let image = EditorFixTests.Bitmap(width: 8, height: 6).image()
    private var suiteName = ""
    private var directory: URL!
    private var saveFolder: URL!
    private var manager: QuickAccessManager!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickAccessLimitTests-\(UUID().uuidString)", isDirectory: true)
        saveFolder = directory.appendingPathComponent("Saves", isDirectory: true)
        try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)
        suiteName = "QuickAccessLimitTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let appState = AppState(defaults: defaults)
        // Tests must never write to the real save folder.
        appState.saveDirectory = saveFolder
        manager = QuickAccessManager(appState: appState)
    }

    override func tearDown() async throws {
        manager.captures.map(\.id).forEach(manager.removeCapture)
        manager = nil
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try FileManager.default.removeItem(at: directory)
    }

    func testSavedCapturesAreTrimmedToTwenty() throws {
        let ids = try (0..<21).map { _ in try addSaved() }
        XCTAssertEqual(manager.captures.map(\.id), ids.dropFirst().reversed())
        XCTAssertEqual(manager.unsavedNoticeCount, 0)
    }

    func testNewestSavedCaptureStaysAboveTwentyUnsaved() throws {
        let unsaved = (0..<20).map { _ in addUnsaved() }
        XCTAssertEqual(manager.unsavedNoticeCount, 0)
        let newest = try addSaved()
        XCTAssertEqual(manager.captures.map(\.id), [newest] + unsaved.reversed())
        XCTAssertEqual(manager.unsavedNoticeCount, 20)

        // Once it is no longer the newest, it is the one that is safe to drop.
        let next = addUnsaved()
        XCTAssertEqual(manager.captures.map(\.id), [next] + unsaved.reversed())
        XCTAssertEqual(manager.unsavedNoticeCount, 21)
    }

    func testUnsavedCapturesAreAllKeptAndReported() {
        for _ in 0..<20 { addUnsaved() }
        let heightWithoutNotice = manager.targetPanelHeight()
        addUnsaved()
        XCTAssertEqual(manager.captures.count, 21)
        XCTAssertEqual(manager.unsavedNoticeCount, 21)
        XCTAssertEqual(manager.targetPanelHeight(), heightWithoutNotice + QuickAccessManager.noticeHeight)

        for _ in 0..<4 { addUnsaved() }
        XCTAssertEqual(manager.captures.count, 25)
        XCTAssertEqual(manager.unsavedNoticeCount, 25)
    }

    func testDeletedOrReplacedFileMakesCaptureAnOnlyCopy() throws {
        let deleted = addUnsaved(), replaced = addUnsaved(), intact = addUnsaved()
        for id in [deleted, replaced, intact] {
            manager.markSaved(id: id, url: try writeFile("\(id).png"), fileSize: 1)
        }
        XCTAssertFalse(manager.captures.contains(where: \.isOnlyCopy))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("\(deleted).png"))
        try Data("another document".utf8).write(to: directory.appendingPathComponent("\(replaced).png"), options: .atomic)

        for _ in 0..<18 { addUnsaved() }
        XCTAssertEqual(manager.captures.count, 20)
        XCTAssertEqual(manager.captures.suffix(2).map(\.id), [replaced, deleted], "only the intact file's capture may go")
        XCTAssertTrue(manager.captures.allSatisfy(\.isOnlyCopy))

        // Without its image there is nothing left to protect.
        let url = try writeFile("gone.png")
        let gone = add(savedURL: url)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(try XCTUnwrap(manager.captures.first { $0.id == gone }).isOnlyCopy)
    }

    func testDiscardOldestRemovesOnlyTheOldestUnsavedCapture() {
        let ids = (0..<22).map { _ in addUnsaved() }
        manager.discardOldestUnsaved()
        XCTAssertEqual(manager.captures.map(\.id), ids.dropFirst().reversed())
        XCTAssertEqual(manager.unsavedNoticeCount, 21)
        manager.discardOldestUnsaved()
        XCTAssertEqual(manager.captures.count, 20)
        XCTAssertEqual(manager.unsavedNoticeCount, 0)
    }

    func testSaveAllWritesEveryCaptureThenTrims() async throws {
        let ids = (0..<25).map { _ in addUnsaved() }
        let recordIDs = Set(manager.captures.map(\.recordID))
        var updates: [HistoryFileUpdate] = []
        let token = observeSaves { updates.append($0) }
        defer { NotificationCenter.default.removeObserver(token) }

        await manager.saveAllUnsaved()

        XCTAssertEqual(manager.captures.map(\.id), ids.suffix(20).reversed())
        XCTAssertFalse(manager.captures.contains(where: \.isOnlyCopy))
        XCTAssertEqual(manager.unsavedNoticeCount, 0)
        XCTAssertFalse(manager.isSavingAll)
        XCTAssertEqual(Set(updates.map(\.recordID)), recordIDs)
        // All were taken in the same second, so every name but one collided.
        let files = try savedFiles()
        XCTAssertEqual(files.count, 25)
        XCTAssertTrue(files.contains(manager.captures[0].defaultSaveName), "\(files)")
        for update in updates {
            XCTAssertEqual(ImageUtils.loadImage(at: update.url)?.image.width, 8)
            XCTAssertGreaterThan(update.fileSize, 0)
        }
    }

    func testSaveAllKeepsCapturesThatFail() async throws {
        let ids = (0..<25).map { _ in addUnsaved() }
        let folder = saveFolder!
        var saved = 0
        let token = observeSaves { _ in
            saved += 1
            if saved == 3 {
                try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            }
        }
        defer {
            NotificationCenter.default.removeObserver(token)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }

        await manager.saveAllUnsaved()

        XCTAssertEqual(try savedFiles().count, 3)
        XCTAssertEqual(manager.captures.map(\.id), ids.dropFirst(3).reversed())
        XCTAssertTrue(manager.captures.allSatisfy(\.isOnlyCopy))
        XCTAssertEqual(manager.unsavedNoticeCount, 22)
        XCTAssertFalse(manager.isSavingAll, "Save All must work again after a failure")
    }

    func testCapturesAddedAndRemovedDuringSaveAll() async throws {
        let ids = (0..<21).map { _ in addUnsaved() }
        var arrived: UUID?
        let token = observeSaves { [self] _ in
            guard arrived == nil else { return }
            arrived = addUnsaved()
            manager.removeCapture(ids[20])
            manager.discardOldestUnsaved()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        async let first: Void = manager.saveAllUnsaved()
        async let secondClick: Void = manager.saveAllUnsaved()
        _ = await (first, secondClick)

        // The removed one was not written, the new one was not dropped, and
        // neither the second click nor Discard Oldest did anything.
        XCTAssertEqual(try savedFiles().count, 20)
        let newest = try XCTUnwrap(manager.captures.first)
        XCTAssertEqual(newest.id, arrived)
        XCTAssertTrue(newest.isOnlyCopy)
        XCTAssertEqual(manager.captures.dropFirst().map(\.id), ids[1..<20].reversed())
        XCTAssertFalse(manager.captures.dropFirst().contains(where: \.isOnlyCopy))
        XCTAssertEqual(manager.unsavedNoticeCount, 0)
    }

    // MARK: - Helpers

    private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)


    @discardableResult
    private func addUnsaved() -> UUID { add(savedURL: nil) }

    private func addSaved() throws -> UUID { add(savedURL: try writeFile("\(UUID()).png")) }

    private func add(savedURL: URL?) -> UUID {
        manager.addCapture(CaptureCompletedInfo(
            recordID: UUID(),
            result: CaptureResult(
                image: image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                windowName: nil, applicationName: nil, scale: 2
            ),
            savedURL: savedURL,
            fileSize: 0,
            thumbnail: nil,
            thumbnailURL: nil
        ))
        return manager.captures[0].id
    }

    private func writeFile(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("saved".utf8).write(to: url)
        return url
    }

    private func savedFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: saveFolder.path)
    }

    private func observeSaves(_ body: @escaping (HistoryFileUpdate) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: .historyRecordFileSaved, object: nil, queue: nil) {
            if let update = $0.object as? HistoryFileUpdate { body(update) }
        }
    }
}
