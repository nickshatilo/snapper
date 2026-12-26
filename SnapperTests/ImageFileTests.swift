import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Snapper

final class ImageFileTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func write(_ image: CGImage, as type: UTType, _ properties: [CFString: Any] = [:]) throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString)
        let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(file))
        return url
    }

    private func bitmap(_ image: CGImage) -> EditorFixTests.Bitmap {
        let bitmap = EditorFixTests.Bitmap(width: image.width, height: image.height)
        bitmap.context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bitmap
    }

    /// The corner that belongs at the top left is red in every orientation.
    func testTurnsPhotosUprightAndKeepsTheirScale() throws {
        let corners: [UInt32: CGPoint] = [
            1: CGPoint(x: 0, y: 20), 2: CGPoint(x: 40, y: 20), 3: CGPoint(x: 40, y: 0), 4: CGPoint(x: 0, y: 0),
            5: CGPoint(x: 0, y: 20), 6: CGPoint(x: 0, y: 0), 7: CGPoint(x: 40, y: 0), 8: CGPoint(x: 40, y: 20),
        ]
        for (orientation, corner) in corners {
            let stored = EditorFixTests.Bitmap(width: 60, height: 40)
            stored.fill(CGRect(x: 0, y: 0, width: 60, height: 40), r: 0, g: 0, b: 1)
            stored.fill(CGRect(origin: corner, size: CGSize(width: 20, height: 20)), r: 1, g: 0, b: 0)
            let url = try write(stored.image(), as: .tiff, [
                kCGImagePropertyOrientation: orientation, kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144,
            ])
            let file = try ImageFile.load(url)
            XCTAssertEqual(file.image.width, orientation < 5 ? 60 : 40, "\(orientation)")
            XCTAssertEqual(file.scale, 2)
            let upright = bitmap(file.image)
            XCTAssertGreaterThan(upright.pixel(x: 10, y: upright.height - 10).r, 200, "\(orientation)")
            XCTAssertLessThan(upright.pixel(x: upright.width - 10, y: 10).r, 50, "\(orientation)")
        }
    }

    func testReadsCMYKAndTransparencyAndRefusesOtherFiles() throws {
        let cmyk = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.genericCMYK)!, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        cmyk.setFillColor(CGColor(genericCMYKCyan: 0, magenta: 1, yellow: 1, black: 0, alpha: 1))
        cmyk.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let print = try ImageFile.load(write(cmyk.makeImage()!, as: .jpeg)).image
        XCTAssertEqual(print.colorSpace?.model, .rgb)
        let red = bitmap(print).pixel(x: 4, y: 4)
        XCTAssertTrue(red.r > 180 && red.g < 90 && red.b < 90, "\(red)")

        let clear = EditorFixTests.Bitmap(width: 8, height: 8)
        clear.fill(CGRect(x: 0, y: 0, width: 4, height: 8), r: 0, g: 1, b: 0)
        let cutout = bitmap(try ImageFile.load(write(clear.image(), as: .png)).image)
        XCTAssertEqual(cutout.pixel(x: 1, y: 4).a, 255)
        XCTAssertEqual(cutout.pixel(x: 6, y: 4).a, 0)

        let text = folder.appendingPathComponent("photo.png")
        try Data("not a picture".utf8).write(to: text)
        XCTAssertThrowsError(try ImageFile.load(text))
    }

    func testSuggestsAnotherNameThanTheOriginal() {
        for (original, suggested) in [
            ("Plan.PNG", "Plan edited.png"), ("trip.jpg", "trip edited.jpg"), ("IMG_1.HEIC", "IMG_1 edited.jpg"),
            ("scan.tif", "scan edited.tif"), ("anim.gif", "anim edited.png"),
        ] {
            XCTAssertEqual(EditorExporter.suggestedName(for: URL(fileURLWithPath: "/x/" + original)), suggested)
        }
        XCTAssertEqual(EditorExporter.suggestedName(for: URL(fileURLWithPath: "/x/cutout.heic"), hasAlpha: true), "cutout edited.png")
    }

    func testRetinaNamesSetTheScaleUnlessTheFileDoes() throws {
        let image = EditorFixTests.Bitmap(width: 8, height: 8).image()
        func open(_ name: String, _ properties: [CFString: Any] = [:]) throws -> CGFloat {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.moveItem(at: write(image, as: .png, properties), to: url)
            return try ImageFile.load(url).scale
        }
        XCTAssertEqual(try open("icon@2x.png"), 2)
        XCTAssertEqual(try open("icon@3x.png"), 3)
        XCTAssertEqual(try open("icon.png"), 1)
        XCTAssertEqual(try open("print@2x.png", [kCGImagePropertyDPIWidth: 216, kCGImagePropertyDPIHeight: 216]), 3)
        XCTAssertEqual(EditorExporter.suggestedName(for: URL(fileURLWithPath: "/x/icon@2x.png")), "icon edited@2x.png")
    }

    func testRefusesFilesThatWereCutShort() throws {
        let bitmap = EditorFixTests.Bitmap(width: 200, height: 150)
        for x in 0..<20 {
            bitmap.fill(CGRect(x: x * 10, y: x * 7, width: 60, height: 40), r: CGFloat(x) / 20, g: 0.5, b: 1 - CGFloat(x) / 20)
        }
        // Drawn without transparency, which BMP and JPEG can't hold.
        for type in [UTType.png, .jpeg, .tiff, .gif, .bmp] {
            let url = try write(bitmap.image(), as: type)
            let whole = try Data(contentsOf: url)
            XCTAssertNoThrow(try ImageFile.load(url), type.identifier)
            try (whole + Data(repeating: 65, count: 500)).write(to: url)
            XCTAssertNoThrow(try ImageFile.load(url), "\(type.identifier) with something after it")
            for part in [0.95, 0.6, 0.3] {
                try whole.prefix(Int(Double(whole.count) * part)).write(to: url)
                XCTAssertThrowsError(try ImageFile.load(url), "\(part) of \(type.identifier)")
            }
            if type == .jpeg {
                try whole.dropLast(2).write(to: url)
                XCTAssertNoThrow(try ImageFile.load(url), "Only the end marker is missing")
            }
        }
    }
}
