import AppKit
import XCTest
@testable import Snapper

@MainActor
final class HistoryAuditTests: XCTestCase {
    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testReplacingQuickAccessFileWithSameTimestampRefreshesCacheAndBlocksTrash() throws {
        let url = try makeTemporaryDirectory().appendingPathComponent("capture.png")
        let image = EditorFixTests.Bitmap(width: 8, height: 6).image()
        let data = try XCTUnwrap(ImageUtils.encodedData(image, format: .png, scale: 1))
        try data.write(to: url)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let capture = QuickAccessCapture(
            id: UUID(), recordID: UUID(), inMemoryImage: nil, thumbnail: image,
            mode: .area, timestamp: Date(), savedURL: nil,
            width: image.width, height: image.height, fileSize: 0, scale: 1
        ).saved(to: url, fileSize: data.count)
        XCTAssertNotNil(capture.originalFile)
        XCTAssertEqual(capture.resolvedImage()?.width, 8)

        let replacement = EditorFixTests.Bitmap(width: 12, height: 6).image()
        let newData = try XCTUnwrap(ImageUtils.encodedData(replacement, format: .png, scale: 1))
        try newData.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        XCTAssertEqual(capture.resolvedImage()?.width, 12)
        XCTAssertThrowsError(try capture.trashSavedFile()) { error in
            XCTAssertEqual(error as? QuickAccessCapture.TrashError, .fileChanged)
        }
        XCTAssertEqual(try Data(contentsOf: url), newData)
    }

    func testOpeningUnsavedCaptureInEditorKeepsOriginalAvailable() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = QuickAccessManager(appState: AppState(defaults: defaults))
        let image = EditorFixTests.Bitmap(width: 8, height: 6).image()
        let capture = QuickAccessCapture(
            id: UUID(), recordID: UUID(), inMemoryImage: image, thumbnail: image,
            mode: .area, timestamp: Date(), savedURL: nil,
            width: image.width, height: image.height, fileSize: 0, scale: 2
        )
        manager.captures = [capture]
        let opened = expectation(forNotification: .openEditor, object: nil) { notification in
            guard let wrapper = notification.object as? ImageWrapper else { return false }
            return wrapper.image === image && wrapper.scale == 2
        }
        manager.openInEditor(capture)
        wait(for: [opened], timeout: 1)
        XCTAssertTrue(manager.captures.first?.resolvedImage() === image)
    }

    func testUnreadablePinSurvivesStartupCleanup() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = try makeTemporaryDirectory()
        let id = UUID().uuidString
        let url = directory.appendingPathComponent("\(id).png")
        let bytes = Data("incomplete".utf8)
        try bytes.write(to: url)
        let folder = directory.appendingPathComponent("\(UUID().uuidString).png", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let state: [String: Any] = ["id": id, "x": 10, "y": 10, "width": 200, "height": 120]
        defaults.set([state], forKey: Constants.Keys.pinnedScreenshots)

        let manager = PinnedScreenshotManager(
            appState: AppState(defaults: defaults), defaults: defaults, pinsDirectory: directory
        )
        withExtendedLifetime(manager) {
            let states = defaults.array(forKey: Constants.Keys.pinnedScreenshots) as? [[String: Any]]
            XCTAssertEqual(states?.first?["id"] as? String, id)
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testLockedPinIgnoresKeyboardNudges() throws {
        let panel = PinnedScreenshotPanel(
            image: EditorFixTests.Bitmap(width: 8, height: 6).image(),
            frame: NSRect(x: 50, y: 50, width: 200, height: 120)
        )
        let right = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124
        ))
        panel.isLocked = true
        let original = panel.frame
        panel.keyDown(with: right)
        XCTAssertEqual(panel.frame, original)
        panel.isLocked = false
        let origin = panel.frame.origin
        panel.keyDown(with: right)
        XCTAssertEqual(panel.frame.origin.x, origin.x + 1)
    }

    func testHistoryCleanupDoesNotRemoveExportOrDirectoryAtThumbnailPath() throws {
        let directory = try makeTemporaryDirectory()
        let export = directory.appendingPathComponent("export.png")
        let data = Data("export".utf8)
        try data.write(to: export)
        for path in [export.path, directory.path, directory.appendingPathComponent("\(UUID()).png").path] {
            let record = CaptureRecord(
                captureType: "area", width: 8, height: 6, filePath: export.path, thumbnailPath: path
            )
            XCTAssertNil(HistoryManager.managedThumbnail(for: record, in: directory))
            XCTAssertEqual(try Data(contentsOf: export), data)
        }
        HistoryManager.removeThumbnail(at: directory)
        XCTAssertEqual(try Data(contentsOf: export), data)
    }

    func testTallHistoryOCRKeepsTextAtReadableScaleForTiledRecognition() {
        let tall = EditorFixTests.Bitmap(width: 400, height: 10_000).image()
        XCTAssertTrue(HistoryManager.downscaledForOCR(tall) === tall)
    }
}
