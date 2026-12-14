import AppKit
import XCTest
@testable import Snapper

final class PresentationTests: XCTestCase {
    private typealias Bitmap = EditorFixTests.Bitmap

    func testPresentationUndoCoalescesSliderAndRestoresOriginalBitmap() throws {
        let source = Bitmap(width: 100, height: 70).image()
        let state = CanvasState(image: source)
        state.togglePresentation()
        XCTAssertTrue(state.hasUnsavedChanges)
        let original = state.presentation
        var frame = original
        for value in [52, 65, 77] {
            frame.inset = CGFloat(value)
            state.setPresentation(frame, coalescingKey: "padding")
        }
        XCTAssertEqual(state.undoManager.undoCount, 2)
        XCTAssertEqual(try XCTUnwrap(state.renderFinalImage()).width, 254)
        state.undoManager.undo(state: state)
        XCTAssertEqual(state.presentation, original)
        state.undoManager.undo(state: state)
        XCTAssertFalse(state.hasUnsavedChanges)
        XCTAssertTrue(state.renderFinalImage() === source)
        state.undoManager.redo(state: state)
        state.undoManager.redo(state: state)
        XCTAssertEqual(state.presentation, frame)
        state.markSaved()
        XCTAssertFalse(state.hasUnsavedChanges)
        state.togglePresentation()
        XCTAssertTrue(state.hasUnsavedChanges)
        XCTAssertEqual(state.presentation.padding, 0)
        state.togglePresentation()
        XCTAssertEqual(state.presentation, frame)
    }

    func testActiveCropFramesOnlyCroppedContentAndClipsMarkup() throws {
        let source = Bitmap(width: 100, height: 100)
        source.fill(CGRect(x: 0, y: 0, width: 100, height: 100), r: 0, g: 0, b: 1)
        let crop = CGRect(x: 15, y: 8, width: 60, height: 36)
        source.fill(crop, r: 1, g: 0, b: 0)
        let state = CanvasState(image: source.image())
        let mark = RectangleAnnotation(rect: CGRect(x: 10, y: 8, width: 20, height: 40),
                                       strokeColor: .black, fillColor: .black, strokeWidth: 1)
        state.annotations = [mark, CropAnnotation(rect: crop)]
        state.setPresentation(PresentationFrame(enabled: true, background: .paper,
                                                inset: 12, cornerRadius: 12, shadow: false))

        for apply in [false, true] {
            if apply { XCTAssertTrue(state.applyActiveCrop()) }
            let image = try XCTUnwrap(state.renderFinalImage())
            XCTAssertEqual(image.width, 84)
            XCTAssertEqual(image.height, 60)
            let result = Bitmap(width: 84, height: 60)
            result.context.draw(image, in: CGRect(x: 0, y: 0, width: 84, height: 60))
            XCTAssertGreaterThan(result.pixel(x: 42, y: 30).r, 240, "Cropped source")
            XCTAssertLessThan(result.pixel(x: 42, y: 30).b, 10)
            XCTAssertLessThan(result.pixel(x: 18, y: 30).r, 10, "Offset mark")
            XCTAssertGreaterThan(result.pixel(x: 12, y: 12).g, 220, "Rounded corner")
            XCTAssertGreaterThan(result.pixel(x: 9, y: 30).r, 220, "Mark clipped to image bounds")
            XCTAssertGreaterThan(result.pixel(x: 78, y: 30).r, 220, "Source clipped to image bounds")
        }
    }

    func testShadowDarkensFrameWithoutChangingTransparentInterior() {
        let rect = CGRect(x: 24, y: 24, width: 80, height: 48)
        var frame = PresentationFrame(enabled: true, background: .paper, inset: 24)
        let shadow = Bitmap(width: 128, height: 96)
        frame.drawBackground(in: shadow.context, imageRect: rect)
        frame.shadow = false
        let plain = Bitmap(width: 128, height: 96)
        frame.drawBackground(in: plain.context, imageRect: rect)
        XCTAssertLessThan(shadow.pixel(x: 64, y: 21).r, plain.pixel(x: 64, y: 21).r)
        XCTAssertEqual(shadow.pixel(x: 64, y: 48).r, plain.pixel(x: 64, y: 48).r)
    }

    @MainActor
    func testFramedPNGPreservesScaleAndKeepsCoversAboveLaterEffects() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var options = CaptureOptions()
        options.saveDirectory = directory
        options.format = .png

        let source = Bitmap(width: 100, height: 70)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 70)
        source.fill(bounds, r: 1, g: 1, b: 1)
        let state = CanvasState(image: source.image(), scale: 2)
        let block = OCRTextBlock(text: "hello@example.com", imageRect: CGRect(x: 24, y: 20, width: 50, height: 12))
        let matches = SmartRedaction.matches(in: [block], annotations: [], bounds: bounds)
        XCTAssertEqual(matches.count, 1)
        state.addAnnotations(matches.map(\.cover))
        state.addAnnotation(PixelateAnnotation(rect: bounds, blockSize: 8, sourceImage: state.baseImage))
        state.setPresentation(PresentationFrame(enabled: true, inset: 20))
        XCTAssertTrue(EditorExporter.save(state, options: options))
        let file = try XCTUnwrap(state.lastSavedURL)
        let saved = try XCTUnwrap(ImageUtils.loadImage(at: file))
        XCTAssertEqual(saved.scale, 2, accuracy: 0.01)
        XCTAssertEqual(saved.image.width, 140)
        XCTAssertEqual(saved.image.height, 110)
        let result = Bitmap(width: 140, height: 110)
        result.context.draw(saved.image, in: CGRect(x: 0, y: 0, width: 140, height: 110))
        XCTAssertEqual(result.pixel(x: 65, y: 46).r, 0)
        XCTAssertGreaterThan(result.pixel(x: 65, y: 70).r, 240)
    }

    func testBatchAddIsOneUndoStepAndPreservesStackOrder() {
        let state = CanvasState(image: Bitmap(width: 100, height: 70).image())
        state.addAnnotations([])
        XCTAssertFalse(state.hasUnsavedChanges)
        let marks = [10, 30, 50].map { x in
            RectangleAnnotation(rect: CGRect(x: x, y: 10, width: 14, height: 10),
                                strokeColor: .black, fillColor: .black, strokeWidth: 1)
        }
        state.addAnnotations(marks)
        XCTAssertEqual(state.undoManager.undoCount, 1)
        state.undoManager.undo(state: state)
        XCTAssertTrue(state.annotations.isEmpty)
        state.undoManager.redo(state: state)
        XCTAssertEqual(state.annotations.map(\.id), marks.map(\.id))
    }
}
