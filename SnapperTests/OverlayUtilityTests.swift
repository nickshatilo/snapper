import AppKit
import XCTest
@testable import Snapper

final class OverlayUtilityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverlayUtilityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Saved image scale

    func testSaveRecordsScaleSoRetinaFileKeepsItsPointSize() throws {
        let image = try makeImage(width: 8, height: 6)

        for format in ImageFormat.allCases {
            let url = directory
                .appendingPathComponent("retina")
                .appendingPathExtension(format.fileExtension)
            XCTAssertTrue(ImageUtils.save(image, to: url, format: format, scale: 2), format.displayName)

            let loaded = try XCTUnwrap(NSImage(contentsOf: url), format.displayName)
            // PNG stores pixels per metre, so 144 dpi does not round-trip exactly.
            XCTAssertEqual(loaded.size.width, 4, accuracy: 0.05, format.displayName)
            XCTAssertEqual(loaded.size.height, 3, accuracy: 0.05, format.displayName)

            // The metadata must not cost any pixels when the file is read back,
            // and the scale has to survive the round trip.
            let decoded = try XCTUnwrap(ImageUtils.loadImage(at: url), format.displayName)
            XCTAssertEqual(decoded.image.width, 8, format.displayName)
            XCTAssertEqual(decoded.image.height, 6, format.displayName)
            XCTAssertEqual(decoded.scale, 2, accuracy: 0.01, format.displayName)
        }
    }

    func testFormatsKeepShadowsAndMatchTheirFileNames() throws {
        let shadow = EditorFixTests.Bitmap(width: 64, height: 48)
        shadow.context.setFillColor(CGColor(gray: 0, alpha: 0.25))
        shadow.context.fill(CGRect(x: 32, y: 0, width: 32, height: 48))
        for format in ImageFormat.allCases {
            XCTAssertEqual(ImageFormat(pathExtension: format.fileExtension.uppercased()), format)
            let data = try XCTUnwrap(ImageUtils.encodedData(shadow.image(), format: format, scale: 2))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, format.contentType.identifier)
            guard format != .jpeg else { continue }
            let drawn = EditorFixTests.Bitmap(width: 64, height: 48)
            drawn.context.draw(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)), in: CGRect(x: 0, y: 0, width: 64, height: 48))
            XCTAssertEqual(drawn.pixel(x: 8, y: 24).a, 0, format.displayName)
            XCTAssertEqual(Double(drawn.pixel(x: 56, y: 24).a), 64, accuracy: 3, format.displayName)
            XCTAssertLessThan(drawn.pixel(x: 56, y: 24).r, 4, format.displayName)
        }
        XCTAssertEqual(ImageFormat(pathExtension: "jpg"), .jpeg)
        XCTAssertEqual(ImageFormat(pathExtension: "tif"), .tiff)
        XCTAssertEqual(ImageFormat(pathExtension: "gif"), .png)
    }

    func testSaveWithoutScaleKeepsPointSizeEqualToPixelSize() throws {
        let image = try makeImage(width: 8, height: 6)
        let url = directory.appendingPathComponent("plain.png")
        XCTAssertTrue(ImageUtils.save(image, to: url, format: .png))

        let loaded = try XCTUnwrap(NSImage(contentsOf: url))
        XCTAssertEqual(loaded.size.width, 8, accuracy: 0.05)
        XCTAssertEqual(loaded.size.height, 6, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(ImageUtils.loadImage(at: url)).scale, 1)
    }

    // MARK: - Loaded image pixels

    func testLoadedImageKeepsItsPixelsWhenItsFileChanges() throws {
        let original = solidImage(r: 1, b: 0)
        let replacement = solidImage(r: 0, b: 1)
        let changes: [(name: String, apply: (URL, Data) throws -> Void)] = [
            ("atomic replace", { url, data in try data.write(to: url, options: .atomic) }),
            ("in-place overwrite", { url, data in
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: data)
            }),
            ("delete", { url, _ in try FileManager.default.removeItem(at: url) }),
        ]

        for format in ImageFormat.allCases {
            let newData = try XCTUnwrap(ImageUtils.encodedData(replacement, format: format, scale: 1))
            for change in changes {
                let label = "\(format.displayName), \(change.name)"
                let url = directory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(format.fileExtension)
                XCTAssertTrue(ImageUtils.save(original, to: url, format: format), label)

                // Not drawn before the change, so nothing has been decoded yet.
                let loaded = try XCTUnwrap(ImageUtils.loadImage(at: url), label).image
                try change.apply(url, newData)

                let drawn = EditorFixTests.Bitmap(width: loaded.width, height: loaded.height)
                drawn.context.draw(loaded, in: CGRect(x: 0, y: 0, width: loaded.width, height: loaded.height))
                let pixel = drawn.pixel(x: 100, y: 75)
                XCTAssertGreaterThan(pixel.r, 240, label)
                XCTAssertLessThan(pixel.b, 15, label)
                XCTAssertEqual(pixel.a, 255, label)
            }
        }
    }

    // MARK: - Capture sounds

    func testCaptureSoundRawValuesStayStable() {
        // Raw values are persisted in UserDefaults; renaming one silently
        // resets the user's chosen sound.
        XCTAssertEqual(
            CaptureSound.allCases.map(\.rawValue),
            ["cameraShot", "glass", "tink", "pop", "funk", "hero", "submarine"]
        )
    }

    func testOnlyCameraShotIsLoadedFromAFile() {
        for sound in CaptureSound.allCases where sound != .cameraShot {
            XCTAssertNotNil(sound.nsSoundName, sound.rawValue)
            XCTAssertTrue(sound.fileCandidates.isEmpty, sound.rawValue)
        }

        XCTAssertNil(CaptureSound.cameraShot.nsSoundName)
        let candidates = CaptureSound.cameraShot.fileCandidates
        XCTAssertEqual(candidates.map { ($0 as NSString).lastPathComponent }, ["Screen Capture.aif", "Grab.aif"])
        for path in candidates {
            XCTAssertTrue(path.hasPrefix("/System/Library/"), path)
        }
    }

    // MARK: - Quick access

    func testMarkSavedGivesCaptureItsFileWithoutChangingIdentity() throws {
        let suiteName = "OverlayUtilityTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let manager = QuickAccessManager(appState: AppState(defaults: defaults))

        let image = try makeImage(width: 8, height: 6)
        let other = makeUnsavedCapture(image: image)
        let unsaved = makeUnsavedCapture(image: image)
        manager.captures = [other, unsaved]

        let url = directory.appendingPathComponent("saved.png")
        try Data("saved".utf8).write(to: url)
        let file = try XCTUnwrap(SavedFile(url))
        manager.markSaved(id: unsaved.id, as: file)

        XCTAssertEqual(manager.captures.map(\.id), [other.id, unsaved.id])
        let saved = manager.captures[1]
        XCTAssertEqual(saved.recordID, unsaved.recordID)
        XCTAssertEqual(saved.savedURL, url)
        XCTAssertEqual(saved.scale, 2)
        XCTAssertTrue(saved.resolvedImage() === image, "the capture must stay usable without re-reading the file")
        XCTAssertNil(manager.captures[0].savedURL, "other captures must be left alone")

        // A capture dismissed while the save panel was open is simply gone.
        manager.markSaved(id: UUID(), as: file)
        XCTAssertEqual(manager.captures.map(\.savedURL), [nil, url])
    }

    // MARK: - Helpers

    private func solidImage(r: CGFloat, b: CGFloat) -> CGImage {
        let bitmap = EditorFixTests.Bitmap(width: 200, height: 150)
        bitmap.fill(CGRect(x: 0, y: 0, width: 200, height: 150), r: r, g: 0, b: b)
        return bitmap.image()
    }

    private func makeUnsavedCapture(image: CGImage) -> QuickAccessCapture {
        QuickAccessCapture(
            id: UUID(),
            recordID: UUID(),
            inMemoryImage: image,
            thumbnail: image,
            mode: .area,
            timestamp: Date(),
            width: image.width,
            height: image.height,
            scale: 2
        )
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw NSError(domain: "OverlayUtilityTests", code: 1) }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw NSError(domain: "OverlayUtilityTests", code: 2) }
        return image
    }
}
