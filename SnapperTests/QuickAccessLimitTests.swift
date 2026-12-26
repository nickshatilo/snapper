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
            manager.markSaved(id: id, url: try writeFile("\(id).png"), fileSize: 1, version: version("\(id).png"))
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
        let oldest = manager.captures.last?.recordID
        let deleted = expectation(forNotification: .deleteHistoryRecord, object: nil) { $0.object as? UUID == oldest }
        manager.discardOldestUnsaved()
        wait(for: [deleted], timeout: 1)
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

    func testCaptureDiscardedWhileSaveAllWritesItLeavesNoFile() async throws {
        // Large enough to still be encoding when it is discarded.
        let bitmap = EditorFixTests.Bitmap(width: 3000, height: 3000)
        for _ in 0..<4000 {
            bitmap.fill(
                CGRect(x: .random(in: 0..<3000), y: .random(in: 0..<3000), width: 90, height: 70),
                r: .random(in: 0...1), g: .random(in: 0...1), b: .random(in: 0...1)
            )
        }
        addUnsaved(bitmap.image())
        let capture = manager.captures[0]
        let deleted = expectation(forNotification: .deleteHistoryRecord, object: nil) { $0.object as? UUID == capture.recordID }

        async let saving: Void = manager.saveAllUnsaved()
        while try savedFiles().isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(manager.isSavingAll)
        manager.discard(capture)
        XCTAssertTrue(manager.captures.isEmpty)
        await saving

        await fulfillment(of: [deleted], timeout: 1)
        XCTAssertEqual(try savedFiles(), [])
    }

    // MARK: - Nothing could be written

    func testCaptureThatWasWrittenNowhereComesBackAndIsCountedWhenQuitting() throws {
        let history = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
        let kept = addSaving(), dismissed = addSaving(), discarded = addSaving(), stillShown = addSaving()
        var options = CaptureOptions()
        options.saveDirectory = directory.appendingPathComponent("missing")
        func save(_ capture: QuickAccessCapture) {
            manager.finishSave(CaptureCoordinator.save(
                CaptureResult(
                    image: image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                    windowName: nil, applicationName: nil, scale: 2
                ),
                recordID: capture.recordID, thumbnail: nil, exportData: nil, options: options, historyDirectory: directory
            ))
        }
        save(kept)
        XCTAssertTrue(history.hasOriginal(kept.recordID))

        // As on a full disk, neither the file nor the copy can be written.
        let originals = directory.appendingPathComponent("originals")
        try FileManager.default.moveItem(at: originals, to: directory.appendingPathComponent("aside"))
        try Data().write(to: originals)
        manager.removeCapture(dismissed.id)
        manager.discard(discarded)
        for capture in [dismissed, discarded, stillShown] { save(capture) }

        XCTAssertEqual(manager.captures.map(\.id), [dismissed.id, stillShown.id, kept.id])
        XCTAssertTrue(manager.captures.allSatisfy(\.isOnlyCopy))
        try FileManager.default.removeItem(at: originals)
        try FileManager.default.moveItem(at: directory.appendingPathComponent("aside"), to: originals)
        XCTAssertEqual(manager.capturesOnlyInMemory(besides: history.hasOriginal), 2)
        manager.removeCapture(dismissed.id)
        manager.removeCapture(stillShown.id)
        XCTAssertEqual(manager.capturesOnlyInMemory(besides: history.hasOriginal), 0, "history has the other one")
    }

    // MARK: - While the file is still being written

    func testFileReplacedBeforeTheSaveIsNoticedIsNotTakenForTheCapture() throws {
        let capture = addSaving()
        var options = CaptureOptions()
        options.saveDirectory = saveFolder
        let info = CaptureCoordinator.save(
            CaptureResult(
                image: image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                windowName: nil, applicationName: nil, scale: 2
            ),
            recordID: capture.recordID, thumbnail: nil, exportData: nil, options: options, historyDirectory: directory
        )
        let url = try XCTUnwrap(info.savedURL)
        try Data("another document".utf8).write(to: url, options: .atomic)

        manager.finishSave(info)

        let saved = try XCTUnwrap(manager.captures.first)
        XCTAssertNotEqual(saved.originalFile, CaptureFileVersion(url), "Move to Trash would take the other document")
        XCTAssertTrue(saved.resolvedImage() === image, "this is the only copy again")
        guard saved.originalFile != CaptureFileVersion(url) else { return }
        XCTAssertThrowsError(try saved.removeSavedFile())
    }

    private func addSaving() -> QuickAccessCapture {
        manager.addCapture(CaptureCompletedInfo(
            recordID: UUID(),
            result: CaptureResult(
                image: image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                windowName: nil, applicationName: nil, scale: 2
            ),
            thumbnail: nil,
            isSaving: true
        ))
        return manager.captures[0]
    }

    func testOpeningACaptureBeforeItsSaveEndsRemovesItOnlyOnceItHasAFile() throws {
        let failing = addSaving(), saving = addSaving()
        XCTAssertTrue(saving.resolvedImage() === image, "usable before there is a file")
        manager.openInEditor(failing)
        manager.openInEditor(saving)
        XCTAssertEqual(manager.captures.map(\.id), [saving.id, failing.id])

        finishSave(saving.recordID, savedURL: try writeFile("saved.png"))
        finishSave(failing.recordID, savedURL: nil)

        // The one that couldn't be saved is still here, as an unsaved capture.
        XCTAssertEqual(manager.captures.map(\.id), [failing.id])
        XCTAssertTrue(manager.captures[0].isOnlyCopy)
        XCTAssertFalse(manager.captures[0].hasFile)
    }

    func testDiscardingACaptureBeforeItsSaveEndsWaitsToDeleteItsRecord() {
        var deleted: [UUID] = []
        let token = NotificationCenter.default.addObserver(forName: .deleteHistoryRecord, object: nil, queue: nil) {
            if let id = $0.object as? UUID { deleted.append(id) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let capture = addSaving()

        manager.discard(capture)
        XCTAssertTrue(manager.captures.isEmpty)
        XCTAssertTrue(deleted.isEmpty, "its file isn't there to trash yet")

        finishSave(capture.recordID, savedURL: directory.appendingPathComponent("already gone.png"))
        XCTAssertEqual(deleted, [capture.recordID])
    }

    func testCaptureStillBeingSavedIsNeitherTrimmedNorCalledUnsaved() throws {
        let saving = addSaving()
        for _ in 0..<20 { _ = try addSaved() }
        XCTAssertEqual(manager.captures.count, 20)
        XCTAssertEqual(manager.captures.last?.id, saving.id)
        XCTAssertEqual(manager.unsavedNoticeCount, 0)

        finishSave(saving.recordID, savedURL: try writeFile("saved.png"))
        XCTAssertNil(manager.captures.last?.inMemoryImage, "the file has it now")
    }

    // MARK: - Helpers

    private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)


    @discardableResult
    private func addUnsaved(_ image: CGImage? = nil) -> UUID { add(savedURL: nil, image: image) }

    private func addSaved() throws -> UUID { add(savedURL: try writeFile("\(UUID()).png")) }

    private func add(savedURL: URL?, image: CGImage? = nil) -> UUID {
        let recordID = UUID()
        manager.addCapture(CaptureCompletedInfo(
            recordID: recordID,
            result: CaptureResult(
                image: image ?? self.image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                windowName: nil, applicationName: nil, scale: 2
            ),
            thumbnail: nil,
            isSaving: savedURL != nil
        ))
        let id = manager.captures[0].id
        if savedURL != nil { finishSave(recordID, savedURL: savedURL) }
        return id
    }

    private func finishSave(_ recordID: UUID, savedURL: URL?) {
        manager.finishSave(CaptureSavedInfo(
            recordID: recordID, image: image, savedURL: savedURL, fileSize: 5, thumbnailURL: nil,
            version: savedURL.flatMap(CaptureFileVersion.init)
        ))
    }

    private func version(_ name: String) -> CaptureFileVersion? {
        CaptureFileVersion(directory.appendingPathComponent(name))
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
