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
    private var appState: AppState!
    private var manager: QuickAccessManager!
    private var time: TimeInterval = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickAccessLimitTests-\(UUID().uuidString)", isDirectory: true)
        saveFolder = directory.appendingPathComponent("Saves", isDirectory: true)
        try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)
        suiteName = "QuickAccessLimitTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        appState = AppState(defaults: defaults)
        // Tests must never write to the real save folder.
        appState.saveDirectory = saveFolder
        manager = QuickAccessManager(appState: appState) { [unowned self] in time }
    }

    override func tearDown() async throws {
        manager.captures.map(\.id).forEach(manager.removeCapture)
        manager = nil
        // Its delayed write would bring the settings back.
        appState = nil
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
            manager.markSaved(id: id, as: try XCTUnwrap(SavedFile(try writeFile("\(id).png"))))
        }
        XCTAssertFalse(manager.captures.contains(where: \.isOnlyCopy))
        try FileManager.default.removeItem(at: directory.appendingPathComponent("\(deleted).png"))
        try Data("another document".utf8).write(to: directory.appendingPathComponent("\(replaced).png"), options: .atomic)

        for _ in 0..<18 { addUnsaved() }
        XCTAssertEqual(manager.captures.count, 20)
        XCTAssertEqual(manager.captures.suffix(2).map(\.id), [replaced, deleted], "only the intact file's capture may go")
        XCTAssertTrue(manager.captures.allSatisfy(\.isOnlyCopy))
        XCTAssertEqual(manager.onlyCopyCount, 20, "quitting asks about the same ones")

        // Without its image there is nothing left to protect.
        let url = try writeFile("gone.png")
        let gone = try addSaved(url)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(try XCTUnwrap(manager.captures.first { $0.id == gone }).isOnlyCopy)
    }

    // MARK: - Closing by themselves

    private func pass(_ seconds: TimeInterval) {
        time += seconds
        manager.closeDueThumbnails()
    }

    func testOnlyCopiesAreNeverClosedAutomatically() throws {
        let onlyCopy = addUnsaved(), inHistory = try addKeptInHistory()
        let saved = try addSaved(), deleted = addUnsaved(), saving = addSaving()
        let url = try writeFile("deleted.png")
        manager.markSaved(id: deleted, as: try XCTUnwrap(SavedFile(url)))
        pass(1000)
        XCTAssertEqual(manager.captures.count, 5, "it is off until someone turns it on")
        XCTAssertNil(manager.autoCloseTimer)

        appState.thumbnailAutoCloseSeconds = 5
        let records = expectation(forNotification: .deleteHistoryRecord, object: nil)
        records.isInverted = true
        XCTAssertNotNil(manager.autoCloseTimer)
        pass(4.9)
        XCTAssertEqual(manager.captures.count, 5)
        try FileManager.default.removeItem(at: url)
        pass(0.1)
        XCTAssertEqual(manager.captures.map(\.id), [saving.id, deleted, onlyCopy])
        XCTAssertFalse(manager.captures.contains { [saved, inHistory].contains($0.id) })
        XCTAssertNil(manager.autoCloseTimer, "nothing left can close")

        // One whose save fails is the only copy too.
        finishSave(saving.recordID)
        pass(1000)
        XCTAssertEqual(manager.captures.map(\.id), [saving.id, deleted, onlyCopy])
        XCTAssertNil(manager.autoCloseTimer)
        wait(for: [records], timeout: 0.1)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".png") }
        XCTAssertEqual(files.count, 2, "closing deletes nothing")

        // Saved in the end, it waits the full time from then.
        manager.markSaved(id: onlyCopy, as: try XCTUnwrap(SavedFile(try writeFile("late.png"))))
        pass(4.9)
        XCTAssertTrue(manager.captures.contains { $0.id == onlyCopy })
        pass(0.1)
        XCTAssertFalse(manager.captures.contains { $0.id == onlyCopy })
    }

    func testUsingAThumbnailHoldsAllOfThemAndRestartsTheWait() throws {
        appState.thumbnailAutoCloseSeconds = 5
        let used = try addSaved()
        _ = try addSaved()
        for use in [QuickAccessManager.Use.hover(used), .focus(used), .drag, .menu, .savePanel] {
            pass(4.9)
            manager.setUse(use, true)
            XCTAssertNil(manager.autoCloseTimer, "\(use)")
            pass(100)
            XCTAssertEqual(manager.captures.count, 2, "\(use)")
            manager.setUse(use, false)
            XCTAssertNotNil(manager.autoCloseTimer, "\(use)")
        }
        pass(4.9)
        // Passing over it for an instant counts.
        manager.setUse(.hover(used), true)
        manager.setUse(.hover(used), false)
        pass(4.9)
        XCTAssertEqual(manager.captures.count, 2)

        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        pass(100)
        XCTAssertEqual(manager.captures.count, 2, "a menu is open")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: nil)

        // One dismissed under the mouse must not hold the others for good.
        manager.setUse(.hover(used), true)
        manager.removeCapture(used)
        manager.setUse(.hover(used), true)
        pass(5)
        XCTAssertTrue(manager.captures.isEmpty)
        XCTAssertNil(manager.autoCloseTimer)
    }

    /// Without keyboard navigation turned on in System Settings, as here.
    func testGoingToAThumbnailPutsTheKeyboardOnTheNewestOne() async throws {
        let item = GoToThumbnailMenuItem()
        XCTAssertTrue(item.isHidden)
        appState.thumbnailAutoCloseSeconds = 5
        for name in ["older.png", "newest.png"] {
            let url = directory.appendingPathComponent(name)
            XCTAssertTrue(ImageUtils.save(image, to: url, format: .png))
            _ = try addSaved(url)
        }
        XCTAssertFalse(item.isHidden)
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? QuickAccessPanel }.first(where: \.isVisible))
        func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }
        func press(_ character: String, _ code: UInt16) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
            )))
        }
        try await settle()
        XCTAssertFalse(manager.hasKeyboard, "it is never taken unasked")
        XCTAssertNotNil(manager.autoCloseTimer)

        // The second time is after Escape.
        for visit in 1...2 {
            _ = item.target?.perform(item.action)
            // A locked Mac gives no window the keyboard, or takes it back.
            if !manager.hasKeyboard { panel.becomeKey() }
            try await settle()
            XCTAssertTrue(manager.hasKeyboard)
            XCTAssertNil(manager.autoCloseTimer, "the keyboard is on a thumbnail")
            pass(100)
            XCTAssertEqual(manager.captures.count, 2)
            guard visit == 1 else { break }
            try press("\u{1B}", 53)
            if manager.hasKeyboard { panel.resignKey() }
            try await settle()
            XCTAssertTrue(panel.isVisible)
            XCTAssertNotNil(manager.autoCloseTimer)
        }

        // Return opens the one it is on.
        let newest = manager.captures[0].id
        let opened = expectation(forNotification: .openEditor, object: nil)
        try press("\r", 36)
        await fulfillment(of: [opened], timeout: 2)
        XCTAssertFalse(manager.captures.contains { $0.id == newest })

        panel.resignKey()
        try await settle()
        XCTAssertFalse(manager.hasKeyboard)
        XCTAssertNotNil(manager.autoCloseTimer)
        pass(5)
        XCTAssertTrue(manager.captures.isEmpty)
        XCTAssertTrue(item.isHidden)
    }

    func testCapturesWithACopyInHistoryAreTrimmedLikeSavedOnes() throws {
        let kept = try (0..<21).map { _ in try addKeptInHistory() }
        XCTAssertEqual(manager.captures.map(\.id), kept.dropFirst().reversed())
        XCTAssertEqual(manager.unsavedNoticeCount, 0)
        XCTAssertEqual(manager.onlyCopyCount, 0)

        // Removing one from history leaves it only here.
        try FileManager.default.removeItem(at: XCTUnwrap(manager.captures.last?.copy?.url))
        XCTAssertEqual(manager.onlyCopyCount, 1)
        _ = try addKeptInHistory()
        XCTAssertEqual(manager.captures.last?.id, kept[1])
        XCTAssertEqual(manager.captures.count, 20)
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

    func testSaveAllGivesNothingUpForACutOffFile() async throws {
        addUnsaved()
        let token = observeSaves { _ in XCTFail("history would delete its copy") }
        defer { NotificationCenter.default.removeObserver(token) }

        await withFailingWrites(past: 24) { await manager.saveAllUnsaved() }

        XCTAssertEqual(try savedFiles(), [])
        XCTAssertTrue(manager.captures[0].isOnlyCopy)
        XCTAssertTrue(manager.captures[0].resolvedImage() === image)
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
        addUnsaved(slowImage())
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

    func testSaveAllWaitsForTheAutomaticSaveOfACapture() async throws {
        for _ in 0..<20 { addUnsaved() }
        let discarded = addSaving(slowImage(), toFile: false)
        let saving = Task { await manager.saveAllUnsaved() }
        // Long enough for all 20, and to be writing the last one if it doesn't wait.
        for _ in 0..<2000 where try savedFiles().count < 20 { try await Task.sleep(nanoseconds: 1_000_000) }
        try await Task.sleep(nanoseconds: 30_000_000)
        manager.discard(discarded)
        finishSave(discarded.recordID, copy: SavedFile(try writeFile("copy.png")))
        await saving.value

        XCTAssertEqual(try savedFiles().count, 20)
        XCTAssertEqual(manager.captures.count, 20)

        // One that isn't discarded is written, although history has it by now.
        let kept = addSaving(toFile: false)
        for _ in 0..<20 { addUnsaved() }
        let savingAgain = Task { await manager.saveAllUnsaved() }
        while !manager.isSavingAll { await Task.yield() }
        finishSave(kept.recordID, copy: SavedFile(try writeFile("copy.png")))
        await savingAgain.value
        XCTAssertEqual(try savedFiles().count, 41)
    }

    func testQuittingWaitsForSaveAllAndWhatWasAskedMeanwhile() async throws {
        XCTAssertFalse(manager.waitForSaveAll {}, "nothing to wait for")
        addUnsaved(slowImage())
        let capture = manager.captures[0]
        var isDeleted = false
        let token = NotificationCenter.default.addObserver(forName: .deleteHistoryRecord, object: nil, queue: nil) { _ in
            isDeleted = true
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let saving = Task { await manager.saveAllUnsaved() }
        while try savedFiles().isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        manager.discard(capture)

        let quit = expectation(description: "The app may quit")
        if !manager.waitForSaveAll(then: { quit.fulfill() }) { quit.fulfill() }
        await fulfillment(of: [quit], timeout: 10)

        XCTAssertEqual(try savedFiles(), [])
        XCTAssertTrue(isDeleted)
        await saving.value
    }

    // MARK: - Nothing could be written

    func testCaptureThatWasWrittenNowhereComesBackAndIsCountedWhenQuitting() throws {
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

        // As on a full disk, neither the file nor the copy can be written.
        let originals = directory.appendingPathComponent("originals")
        try FileManager.default.moveItem(at: originals, to: directory.appendingPathComponent("aside"))
        try Data().write(to: originals)
        manager.removeCapture(dismissed.id)
        manager.discard(discarded)
        for capture in [dismissed, discarded, stillShown] { save(capture) }

        XCTAssertEqual(manager.captures.map(\.id), [dismissed.id, stillShown.id, kept.id])
        try FileManager.default.removeItem(at: originals)
        try FileManager.default.moveItem(at: directory.appendingPathComponent("aside"), to: originals)
        XCTAssertEqual(manager.captures.filter(\.isOnlyCopy).map(\.id), [dismissed.id, stillShown.id])
        XCTAssertEqual(manager.onlyCopyCount, 2)
        manager.removeCapture(dismissed.id)
        manager.removeCapture(stillShown.id)
        XCTAssertEqual(manager.onlyCopyCount, 0, "history has the other one")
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
        let url = try XCTUnwrap(info.file?.url)
        try Data("another document".utf8).write(to: url, options: .atomic)

        manager.finishSave(info)

        let saved = try XCTUnwrap(manager.captures.first)
        XCTAssertEqual(saved.file?.isIntact, false, "Move to Trash would take the other document")
        XCTAssertTrue(saved.resolvedImage() === image, "this is the only copy again")
        guard saved.file?.isIntact == false else { return }
        XCTAssertThrowsError(try saved.removeSavedFile())
    }

    private func addSaving(_ image: CGImage? = nil, toFile: Bool = true) -> QuickAccessCapture {
        manager.addCapture(CaptureCompletedInfo(
            recordID: UUID(),
            result: CaptureResult(
                image: image ?? self.image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                windowName: nil, applicationName: nil, scale: 2
            ),
            thumbnail: nil,
            isSaving: toFile
        ))
        return manager.captures[0]
    }

    func testOpeningACaptureBeforeItsSaveEndsRemovesItOnlyOnceItHasAFile() throws {
        let failing = addSaving(), saving = addSaving()
        XCTAssertTrue(saving.resolvedImage() === image, "usable before there is a file")
        manager.openInEditor(failing)
        manager.openInEditor(saving)
        XCTAssertEqual(manager.captures.map(\.id), [saving.id, failing.id])

        finishSave(saving.recordID, file: SavedFile(try writeFile("saved.png")))
        finishSave(failing.recordID)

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

        finishSave(capture.recordID)
        XCTAssertEqual(deleted, [capture.recordID])
    }

    func testCaptureStillBeingSavedIsNeitherTrimmedNorCalledUnsaved() throws {
        let saving = addSaving()
        for _ in 0..<20 { _ = try addSaved() }
        XCTAssertEqual(manager.captures.count, 20)
        XCTAssertEqual(manager.captures.last?.id, saving.id)
        XCTAssertEqual(manager.unsavedNoticeCount, 0)

        finishSave(saving.recordID, file: SavedFile(try writeFile("saved.png")))
        XCTAssertNil(manager.captures.last?.inMemoryImage, "the file has it now")
    }

    // MARK: - Helpers

    private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

    /// Large enough to still be encoding when a test does something meanwhile.
    private func slowImage() -> CGImage {
        let bitmap = EditorFixTests.Bitmap(width: 3000, height: 3000)
        for _ in 0..<4000 {
            bitmap.fill(
                CGRect(x: .random(in: 0..<3000), y: .random(in: 0..<3000), width: 90, height: 70),
                r: .random(in: 0...1), g: .random(in: 0...1), b: .random(in: 0...1)
            )
        }
        return bitmap.image()
    }

    @discardableResult
    private func addUnsaved(_ image: CGImage? = nil) -> UUID {
        let capture = addSaving(image, toFile: false)
        finishSave(capture.recordID)
        return capture.id
    }

    private func addKeptInHistory() throws -> UUID {
        let capture = addSaving(toFile: false)
        finishSave(capture.recordID, copy: SavedFile(try writeFile("\(UUID()).png")))
        return capture.id
    }

    private func addSaved(_ url: URL? = nil) throws -> UUID {
        let capture = addSaving()
        finishSave(capture.recordID, file: SavedFile(try url ?? writeFile("\(UUID()).png")))
        return capture.id
    }

    private func finishSave(_ recordID: UUID, file: SavedFile? = nil, copy: SavedFile? = nil) {
        manager.finishSave(CaptureSavedInfo(
            recordID: recordID,
            result: CaptureResult(
                image: image, mode: .area, timestamp: timestamp, sourceRect: .zero,
                windowName: nil, applicationName: nil, scale: 2
            ),
            file: file, copy: copy, thumbnailURL: nil
        ))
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
