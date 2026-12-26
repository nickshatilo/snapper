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
        ).saved(to: url, fileSize: data.count, version: CaptureFileVersion(url))
        XCTAssertNotNil(capture.originalFile)
        XCTAssertEqual(capture.resolvedImage()?.width, 8)

        let replacement = EditorFixTests.Bitmap(width: 12, height: 6).image()
        let newData = try XCTUnwrap(ImageUtils.encodedData(replacement, format: .png, scale: 1))
        try newData.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        XCTAssertEqual(capture.resolvedImage()?.width, 12)
        XCTAssertThrowsError(try capture.removeSavedFile()) { error in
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

    func testAnnotatingRestoredPinKeepsItsPixelsAfterItsFileIsDeleted() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = try makeTemporaryDirectory()
        let id = UUID()
        let url = directory.appendingPathComponent("\(id.uuidString).png")
        let source = EditorFixTests.Bitmap(width: 200, height: 120)
        source.fill(CGRect(x: 0, y: 0, width: 200, height: 120), r: 1, g: 0, b: 0)
        XCTAssertTrue(ImageUtils.save(source.image(), to: url, format: .png))
        // Fully transparent, so the pin is never drawn before its file goes.
        let state: [String: Any] = [
            "id": id.uuidString, "x": 10, "y": 10, "width": 200, "height": 120, "opacity": 0,
        ]
        defaults.set([state], forKey: Constants.Keys.pinnedScreenshots)

        let manager = PinnedScreenshotManager(
            appState: AppState(defaults: defaults), defaults: defaults, pinsDirectory: directory
        )
        try withExtendedLifetime(manager) {
            let panel = try XCTUnwrap(
                NSApp.windows.compactMap { $0 as? PinnedScreenshotPanel }.first { $0.imageID == id }
            )
            var opened: CGImage?
            let token = NotificationCenter.default.addObserver(
                forName: .openEditor, object: nil, queue: nil
            ) { opened = ($0.object as? ImageWrapper)?.image }
            defer { NotificationCenter.default.removeObserver(token) }
            panel.perform(NSSelectorFromString("annotateImage"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "closing a pin deletes its file")

            let drawn = EditorFixTests.Bitmap(width: 200, height: 120)
            drawn.context.draw(try XCTUnwrap(opened), in: CGRect(x: 0, y: 0, width: 200, height: 120))
            let pixel = drawn.pixel(x: 100, y: 60)
            XCTAssertGreaterThan(pixel.r, 240)
            XCTAssertLessThan(pixel.b, 15)
            XCTAssertEqual(pixel.a, 255)
        }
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
        HistoryManager.removeManagedFile(at: directory)
        XCTAssertEqual(try Data(contentsOf: export), data)
    }

    func testTallHistoryOCRKeepsTextAtReadableScaleForTiledRecognition() {
        let tall = EditorFixTests.Bitmap(width: 400, height: 10_000).image()
        XCTAssertTrue(HistoryManager.downscaledForOCR(tall) === tall)
    }
}
