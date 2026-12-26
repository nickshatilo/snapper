import AppKit
import XCTest
@testable import Snapper

final class CaptureDragTests: XCTestCase {
    private let image = EditorFixTests.Bitmap(width: 40, height: 30).image()
    private var directory: URL!
    private var folder: URL { directory.appendingPathComponent("drags") }
    private let pasteboard = NSPasteboard.withUniqueName()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CaptureDragTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        pasteboard.releaseGlobally()
        try FileManager.default.removeItem(at: directory)
    }

    func testSavedCaptureOffersItsOwnFileFirstAndMakesNoOther() throws {
        let url = directory.appendingPathComponent("My lake.png")
        XCTAssertTrue(ImageUtils.save(image, to: url, format: .png, scale: 2))
        var saved = capture(inMemory: false)
        saved.file = SavedFile(url)
        // Another format in Settings is for new files only.
        let drag = self.drag(saved, format: .jpeg)
        try write(drag)

        XCTAssertEqual(pasteboard.pasteboardItems?.first?.types.first, .fileURL)
        XCTAssertEqual(droppedFile()?.path, url.path)
        XCTAssertEqual(pasteboard.data(forType: .png), try Data(contentsOf: url))
        XCTAssertEqual(pasteboard.data(forType: .tiff).flatMap(NSBitmapImageRep.init)?.pixelsWide, 40)
        drag.expire()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testCaptureWithoutAFileGetsOneInTheChosenFormatOnlyWhenAsked() throws {
        for format in ImageFormat.allCases {
            let drag = self.drag(capture(), format: format)
            try write(drag)
            // An app that takes pictures needs no file.
            XCTAssertEqual(pasteboard.data(forType: .png).flatMap(NSBitmapImageRep.init)?.pixelsWide, 40)
            XCTAssertEqual(try files(), [], format.displayName)

            let file = try XCTUnwrap(droppedFile(), format.displayName)
            XCTAssertEqual(file.lastPathComponent, QuickAccessCapture.saveName(for: timestamp) + "." + format.fileExtension)
            assertContentMatchesName(of: file)
            XCTAssertEqual(ImageUtils.loadImage(at: file)?.image.width, 40)
            XCTAssertEqual(ImageUtils.loadImage(at: file)?.scale, 2)

            // Dragged again, it is the same file.
            try write(drag)
            XCTAssertEqual(droppedFile(), file)
            drag.expire()
            try waitUntil { try files().isEmpty }
        }
    }

    func testHistorysCopyIsUsedInsteadOfEncodingAgain() throws {
        let copy = directory.appendingPathComponent("\(UUID()).png")
        // Not what is in memory, to tell which one was used.
        XCTAssertTrue(ImageUtils.save(EditorFixTests.Bitmap(width: 7, height: 5).image(), to: copy, format: .png))
        var kept = capture()
        kept.copy = SavedFile(copy)
        let drag = self.drag(kept, format: .png)
        try write(drag)
        let file = try XCTUnwrap(droppedFile())
        XCTAssertEqual(file.lastPathComponent, QuickAccessCapture.saveName(for: timestamp) + ".png")
        XCTAssertEqual(ImageUtils.loadImage(at: file)?.image.width, 7)
        drag.expire()
        try waitUntil { try files().isEmpty }
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
    }

    func testCaptureSavedDuringItsDragGivesItsRealFile() throws {
        var latest = capture()
        latest.isSaving = true
        let drag = CaptureDrag(latest, format: .png, quality: 0.9, folder: folder) { latest }
        try write(drag)
        let url = directory.appendingPathComponent("Saved.png")
        XCTAssertTrue(ImageUtils.save(image, to: url, format: .png))
        latest.finishSave(CaptureSavedInfo(
            recordID: latest.recordID,
            result: CaptureResult(
                image: image, mode: .area, timestamp: timestamp, sourceRect: .zero, windowName: nil, applicationName: nil, scale: 2
            ),
            file: SavedFile(url), thumbnailURL: nil
        ))
        XCTAssertEqual(droppedFile()?.path, url.path)
        XCTAssertEqual(try files(), [])
    }

    func testNothingComesBackAfterADragExpired() throws {
        let drag = self.drag(capture(), format: .tiff)
        try write(drag)
        drag.startWriting()
        drag.expire()
        XCTAssertNil(droppedFile())
        XCTAssertNil(pasteboard.data(forType: .png))
        XCTAssertNil(drag.pasteboardItem())
        try waitUntil { try files().isEmpty }

        var deleted = capture(inMemory: false)
        let url = directory.appendingPathComponent("deleted.png")
        XCTAssertTrue(ImageUtils.save(image, to: url, format: .png))
        deleted.file = SavedFile(url)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(self.drag(deleted, format: .png).pasteboardItem())
    }

    // MARK: - Helpers

    private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

    private func capture(inMemory: Bool = true) -> QuickAccessCapture {
        QuickAccessCapture(
            id: UUID(), recordID: UUID(), inMemoryImage: inMemory ? image : nil, thumbnail: image, mode: .area,
            timestamp: timestamp, width: 40, height: 30, scale: 2
        )
    }

    private func drag(_ capture: QuickAccessCapture, format: ImageFormat) -> CaptureDrag {
        CaptureDrag(capture, format: format, quality: 0.9, folder: folder) { nil }
    }

    private func write(_ drag: CaptureDrag) throws {
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([try XCTUnwrap(drag.pasteboardItem())]))
    }

    private func droppedFile() -> URL? {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }

    /// Everything a drag has left on disk.
    private func files() throws -> [String] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    private func waitUntil(_ condition: () throws -> Bool) throws {
        for _ in 0..<400 {
            if try condition() { return }
            usleep(5_000)
        }
        XCTFail("timed out")
    }
}
