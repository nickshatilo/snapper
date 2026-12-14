import AppKit
import XCTest
@testable import Snapper

final class EditorAuditTests: XCTestCase {
    @MainActor
    private func withCanvas(
        imageHeight: Int = 300,
        _ run: (CanvasNSView, CanvasState, ToolManager, NSWindow) throws -> Void
    ) rethrows {
        let state = CanvasState(image: EditorFixTests.Bitmap(width: 200, height: imageHeight).image())
        let tools = ToolManager()
        let view = CanvasNSView(canvasState: state, toolManager: tools)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 324),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        view.changeZoom(.zoomFit)
        try run(view, state, tools, window)
    }

    @MainActor
    private func mouse(_ type: NSEvent.EventType, _ window: NSWindow, x: CGFloat = 200) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: CGPoint(x: x, y: x - 38), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
    }

    @MainActor
    func testScrollCaptureCanZoomBackToFitAndEditTextAtClick() throws {
        try withCanvas(imageHeight: 12_000) { view, state, tools, window in
            XCTAssertEqual(state.zoomLevel, 0.025, accuracy: 0.0001)
            view.changeZoom(.zoomIn)
            XCTAssertGreaterThan(state.zoomLevel, 0.025)
            view.changeZoom(.zoomOut)
            XCTAssertEqual(state.zoomLevel, 0.025, accuracy: 0.0001)
            tools.currentTool = .text
            view.mouseDown(with: try mouse(.leftMouseDown, window))
            let field = try XCTUnwrap(view.subviews.compactMap { $0 as? NSTextField }.first)
            XCTAssertEqual(field.frame.minY, 162, accuracy: 2)
            state.commitPendingEdits()
        }
    }

    @MainActor
    func testEscapeDuringMaskDragPreservesRedoAndShiftCommandZRestoresIt() throws {
        try withCanvas { view, state, tools, window in
            state.togglePresentation()
            state.undoManager.undo(state: state)
            tools.currentTool = .cover
            view.mouseDown(with: try mouse(.leftMouseDown, window))
            view.mouseDragged(with: try mouse(.leftMouseDragged, window, x: 250))
            XCTAssertEqual(state.annotations.count, 1)
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            )))
            view.mouseUp(with: try mouse(.leftMouseUp, window, x: 250))
            XCTAssertTrue(state.annotations.isEmpty)
            XCTAssertFalse(state.isInteracting)
            XCTAssertFalse(state.undoManager.canUndo)
            XCTAssertTrue(state.undoManager.canRedo)
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "Z",
                charactersIgnoringModifiers: "Z", isARepeat: false, keyCode: 6
            )))
            XCTAssertTrue(state.presentation.enabled)
        }
    }

    func testUndoAndRedoRecognizeSavedContentButBranchAtSameDepthDoesNot() {
        let state = CanvasState(image: EditorFixTests.Bitmap(width: 40, height: 40).image())
        state.togglePresentation()
        state.markSaved()
        state.togglePresentation()
        state.undoManager.undo(state: state)
        XCTAssertFalse(state.hasUnsavedChanges)
        state.undoManager.undo(state: state)
        XCTAssertTrue(state.hasUnsavedChanges)
        state.undoManager.redo(state: state)
        XCTAssertFalse(state.hasUnsavedChanges)
        state.undoManager.undo(state: state)
        state.addAnnotation(RectangleAnnotation(
            rect: CGRect(x: 5, y: 5, width: 10, height: 10), strokeColor: .red, fillColor: nil, strokeWidth: 1
        ))
        XCTAssertTrue(state.hasUnsavedChanges)
    }

    func testSaveBetweenSliderAdjustmentsPreservesUndoBoundary() {
        let state = CanvasState(image: EditorFixTests.Bitmap(width: 40, height: 40).image())
        var frame = PresentationFrame(enabled: true, inset: 36)
        state.setPresentation(frame, coalescingKey: "Padding")
        state.markSaved()
        frame.inset = 44
        state.setPresentation(frame, coalescingKey: "Padding")
        state.undoManager.undo(state: state)
        XCTAssertEqual(state.presentation.padding, 36)
        XCTAssertFalse(state.hasUnsavedChanges)
    }

    func testTrimmedHistoryStillRecognizesEarliestReachableSave() {
        let state = CanvasState(image: EditorFixTests.Bitmap(width: 40, height: 40).image())
        state.togglePresentation()
        state.markSaved()
        for _ in 0..<200 { state.togglePresentation() }
        while state.undoManager.canUndo { state.undoManager.undo(state: state) }
        XCTAssertTrue(state.presentation.enabled)
        XCTAssertFalse(state.hasUnsavedChanges)
    }
}

extension EditorAuditTests {
    @MainActor
    func testCancellingCopiedCropPreservesUnsavedEditsOutsidePreview() throws {
        try withCanvas { view, state, tools, window in
            @MainActor func key(_ chars: String, _ code: UInt16) throws {
                view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
                )))
            }
            state.addAnnotation(TextAnnotation(position: CGPoint(x: 25, y: 210), text: "Outside",
                                               fontName: "Helvetica", fontSize: 24, color: .systemRed))
            let rect = CGRect(x: 20, y: 30, width: 120, height: 100)
            try key("c", 8)
            let crop = try XCTUnwrap(state.selectedAnnotation() as? CropAnnotation)
            crop.rect = rect
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            EditorExporter.copyToClipboard(state, screen: nil, to: board)
            let copied = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(board.data(forType: .png))))
            XCTAssertEqual(copied.pixelsWide, 120)
            XCTAssertEqual(copied.pixelsHigh, 100)
            XCTAssertFalse(state.hasUnsavedChanges)
            try key("\u{1B}", 53)
            XCTAssertEqual(tools.currentTool, .textSelect)
            XCTAssertNil(state.activeCropPixelRect())
            XCTAssertTrue(state.hasUnsavedChanges)
            XCTAssertEqual(state.renderFinalImage()?.height, 300)
            try key("c", 8)
            try XCTUnwrap(state.selectedAnnotation() as? CropAnnotation).rect = rect
            try key("\r", 36)
            XCTAssertEqual(tools.currentTool, .textSelect)
            XCTAssertNil(state.activeCropPixelRect())
            XCTAssertEqual(state.imageHeight, 100)
            state.undoManager.undo(state: state)
            XCTAssertEqual(state.imageHeight, 300)
            XCTAssertTrue(state.hasUnsavedChanges)
            XCTAssertEqual(state.undoManager.undoCount, 1)
        }
    }

    func testCoverCrossingCropStaysOpaqueThroughEffectsUndoAndRedo() throws {
        let source = EditorFixTests.Bitmap(width: 240, height: 180)
        source.fill(CGRect(x: 0, y: 0, width: 240, height: 180), r: 1, g: 1, b: 1)
        let state = CanvasState(image: source.image())
        let crop = CGRect(x: 55, y: 32, width: 150, height: 105)
        let mask = CGRect(x: 32, y: 48, width: 80, height: 42)
        let text = TextAnnotation(position: CGPoint(x: 60, y: 53), text: "AB", fontName: "Helvetica",
                                  fontSize: 26, color: .red, rotationDegrees: 12)
        text.isBold = true
        text.hasBackground = true
        let cover = RectangleAnnotation(rect: mask, strokeColor: .black, fillColor: .black,
                                        strokeWidth: 1, isCover: true)
        state.annotations = [
            text, cover,
            PixelateAnnotation(rect: mask.insetBy(dx: -8, dy: -8), blockSize: 12, sourceImage: state.baseImage),
            BlurAnnotation(rect: mask, intensity: 8, sourceImage: state.baseImage),
            CropAnnotation(rect: crop)
        ]
        func checkExport(cropped: Bool) throws {
            let image = try XCTUnwrap(state.renderFinalImage())
            XCTAssertEqual(image.width, cropped ? 150 : 240)
            XCTAssertEqual(image.height, cropped ? 105 : 180)
            let bitmap = EditorFixTests.Bitmap(width: image.width, height: image.height)
            bitmap.context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let dx = cropped ? 55 : 0, dy = cropped ? 32 : 0
            for y in 48..<90 {
                for x in 55..<112 {
                    let p = bitmap.pixel(x: x - dx, y: y - dy)
                    guard (p.r, p.g, p.b, p.a) == (0, 0, 0, 255) else {
                        return XCTFail("Cover pixel at (\(x), \(y)) was \(p)")
                    }
                }
            }
            XCTAssertEqual(bitmap.pixel(x: 156 - dx, y: 63 - dy).r, 255)
        }
        try checkExport(cropped: true)
        XCTAssertTrue(state.applyActiveCrop())
        try checkExport(cropped: true)
        let placed = try XCTUnwrap(state.annotations.first as? TextAnnotation)
        XCTAssertEqual(placed.position, CGPoint(x: 5, y: 21))
        XCTAssertTrue(placed.isBold && placed.hasBackground)
        XCTAssertEqual(placed.rotationDegrees, 12)
        XCTAssertEqual(placed.fontSize, 26)
        state.undoManager.undo(state: state)
        try checkExport(cropped: false)
        XCTAssertEqual((state.annotations.first as? TextAnnotation)?.position, text.position)
        state.undoManager.redo(state: state)
        try checkExport(cropped: true)
    }
}

extension EditorAuditTests {
    @MainActor
    func testRedrawingCropOverDimmedCoverNeverMovesMask() throws {
        try withCanvas { view, state, tools, window in
            let mask = CGRect(x: 10, y: 10, width: 40, height: 40)
            let cover = RectangleAnnotation(rect: mask, strokeColor: .black, fillColor: .black,
                                            strokeWidth: 1, isCover: true)
            state.annotations = [cover]
            tools.currentTool = .crop
            view.display()
            @MainActor func drag(_ start: CGPoint, _ end: CGPoint) throws {
                func mouse(_ type: NSEvent.EventType, _ pt: CGPoint) throws -> NSEvent {
                    let location = CGPoint(x: pt.x * state.zoomLevel + state.panOffset.x,
                                           y: pt.y * state.zoomLevel + state.panOffset.y)
                    return try XCTUnwrap(NSEvent.mouseEvent(
                        with: type, location: location, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                    ))
                }
                view.mouseDown(with: try mouse(.leftMouseDown, start))
                view.mouseDragged(with: try mouse(.leftMouseDragged, end))
                view.mouseUp(with: try mouse(.leftMouseUp, end))
            }
            try drag(CGPoint(x: 180, y: 255), CGPoint(x: 80, y: 105))
            XCTAssertEqual(state.activeCropPixelRect(), CGRect(x: 80, y: 105, width: 100, height: 150))
            try drag(CGPoint(x: 30, y: 30), CGPoint(x: 225, y: 185))
            XCTAssertEqual(state.activeCropPixelRect(), CGRect(x: 30, y: 30, width: 170, height: 155))
            try drag(CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 215))
            XCTAssertEqual(state.activeCropPixelRect(), CGRect(x: 30, y: 145, width: 170, height: 155))
            XCTAssertEqual((state.annotations.first as? RectangleAnnotation)?.rect, mask)
            XCTAssertFalse(state.undoManager.canUndo)
        }
    }

    func testHighlightIsVisibleOnDarkAndLightPixelsAndRespectsOpacity() {
        let bitmap = EditorFixTests.Bitmap(width: 100, height: 40)
        bitmap.fill(CGRect(x: 0, y: 0, width: 50, height: 40), r: 0, g: 0, b: 0)
        bitmap.fill(CGRect(x: 50, y: 0, width: 50, height: 40), r: 1, g: 1, b: 1)
        for (y, opacity) in [(10, CGFloat(1)), (30, 0.5)] {
            HighlighterAnnotation(start: CGPoint(x: 5, y: y), end: CGPoint(x: 95, y: y),
                                  color: NSColor.yellow.withAlphaComponent(opacity), strokeWidth: 12)
                .render(in: bitmap.context)
        }
        let dark = bitmap.pixel(x: 25, y: 10), light = bitmap.pixel(x: 75, y: 10)
        XCTAssertGreaterThan(dark.r, 60)
        XCTAssertGreaterThan(light.r, light.b)
        XCTAssertLessThan(bitmap.pixel(x: 25, y: 30).r, dark.r)
        XCTAssertEqual(bitmap.pixel(x: 25, y: 20).r, 0)
    }
}
