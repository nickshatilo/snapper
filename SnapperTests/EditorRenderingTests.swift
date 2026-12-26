import AppKit
import XCTest
@testable import Snapper

final class EditorRenderingTests: XCTestCase {
    private typealias Bitmap = EditorFixTests.Bitmap
    private let bounds = CGRect(x: 0, y: 0, width: 40, height: 40)

    func testSpotlightsDoNotDarkenEachOther() throws {
        let source = Bitmap(width: 40, height: 40)
        source.fill(bounds, r: 1, g: 1, b: 1)
        let state = CanvasState(image: source.image())
        state.annotations = [
            SpotlightAnnotation(rect: CGRect(x: 2, y: 2, width: 14, height: 14), dimOpacity: 0.6),
            SpotlightAnnotation(rect: CGRect(x: 10, y: 10, width: 14, height: 14), dimOpacity: 0.6),
        ]
        let result = Bitmap(width: 40, height: 40)
        result.context.draw(try XCTUnwrap(state.renderFinalImage()), in: bounds)

        XCTAssertEqual(result.pixel(x: 5, y: 5).r, 255)
        XCTAssertEqual(result.pixel(x: 13, y: 13).r, 255, "Overlap stays lit")
        XCTAssertEqual(result.pixel(x: 21, y: 21).r, 255)
        XCTAssertEqual(Int(result.pixel(x: 34, y: 34).r), 102, accuracy: 3, "Dimmed once, not twice")
    }

    func testDefaultCropLeavesOriginalImageAndUndoHistoryIntact() {
        let original = Bitmap(width: 40, height: 40).image()
        let state = CanvasState(image: original)
        state.annotations = [CropAnnotation(rect: bounds)]

        XCTAssertTrue(state.applyActiveCrop())
        XCTAssertTrue(state.annotations.isEmpty)
        XCTAssertFalse(state.hasUnsavedChanges)
        XCTAssertTrue(state.renderFinalImage() === original)
    }

    func testCropOnlyExportUsesBottomLeftCoordinates() throws {
        let source = Bitmap(width: 40, height: 40)
        source.fill(bounds, r: 0, g: 0, b: 1)
        let bottom = CGRect(x: 0, y: 0, width: 40, height: 10)
        source.fill(bottom, r: 1, g: 0, b: 0)
        let state = CanvasState(image: source.image())
        state.annotations = [CropAnnotation(rect: bottom)]

        let output = try XCTUnwrap(state.renderFinalImage())
        XCTAssertEqual(output.height, 10)
        let result = Bitmap(width: 40, height: 10)
        result.context.draw(output, in: bottom)
        XCTAssertEqual(result.pixel(x: 10, y: 5).r, 255)
        XCTAssertTrue(state.applyActiveCrop())
        result.context.draw(state.baseImage, in: bottom)
        XCTAssertEqual(result.pixel(x: 10, y: 5).r, 255)
    }

    func testGrayscaleImageCanBeAnnotatedInColor() throws {
        let gray = try XCTUnwrap(CGContext(
            data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        let state = CanvasState(image: try XCTUnwrap(gray.makeImage()))
        state.annotations = [RectangleAnnotation(rect: bounds, strokeColor: .red, fillColor: .red, strokeWidth: 1)]
        let result = Bitmap(width: 40, height: 40)
        result.context.draw(try XCTUnwrap(state.renderFinalImage()), in: bounds)
        let center = result.pixel(x: 20, y: 20)
        XCTAssertGreaterThan(center.r, center.b)
    }

    func testUndoCropPreservesHiddenAnnotationAndStackingOrder() throws {
        let state = CanvasState(image: Bitmap(width: 40, height: 40).image())
        let mark = RectangleAnnotation(rect: bounds, strokeColor: .red, fillColor: .red, strokeWidth: 1)
        mark.isVisible = false
        mark.zOrder = 7
        state.annotations = [mark, CropAnnotation(rect: bounds.insetBy(dx: 4, dy: 4))]

        XCTAssertTrue(state.applyActiveCrop())
        state.undoManager.undo(state: state)
        let restored = try XCTUnwrap(state.annotations.first)
        XCTAssertFalse(restored.isVisible)
        XCTAssertEqual(restored.zOrder, 7)
        XCTAssertTrue(state.renderFinalImage() === state.baseImage)
    }

    func testReusedAnnotationIDDoesNotReuseAnotherImagesPixels() {
        let canvas = Bitmap(width: 40, height: 40)
        let id = UUID()
        canvas.fill(bounds, r: 1, g: 0, b: 0)
        let first = BlurAnnotation(id: id, rect: bounds, intensity: 4, sourceImage: canvas.image())
        first.render(in: canvas.context)
        canvas.fill(bounds, r: 0, g: 0, b: 1)
        let second = BlurAnnotation(id: id, rect: bounds, intensity: 4, sourceImage: canvas.image())
        second.render(in: canvas.context)
        XCTAssertGreaterThan(canvas.pixel(x: 10, y: 10).b, 200)
        first.render(in: canvas.context)
        XCTAssertGreaterThan(canvas.pixel(x: 10, y: 10).r, 200)
    }

    func testFailedRedactionFilterCoversOnlyRequestedPixels() {
        let canvas = Bitmap(width: 40, height: 40)
        canvas.fill(bounds, r: 1, g: 1, b: 1)
        RedactionRenderer().draw(source: canvas.image(), rect: bounds.insetBy(dx: 5, dy: 5),
                                 in: canvas.context) { _ in nil }
        let covered = canvas.pixel(x: 10, y: 10)
        XCTAssertEqual(covered.r, 0)
        XCTAssertEqual(covered.a, 255)
        XCTAssertEqual(canvas.pixel(x: 2, y: 2).r, 255)
    }
}
