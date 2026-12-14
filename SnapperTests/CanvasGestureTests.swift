import AppKit
import XCTest
@testable import Snapper

final class CanvasGestureTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    private func box(_ x: CGFloat, _ y: CGFloat) -> RectangleAnnotation {
        RectangleAnnotation(
            rect: CGRect(x: x, y: y, width: 40, height: 40),
            strokeColor: .red, fillColor: nil, strokeWidth: 3
        )
    }

    private func state() -> CanvasState {
        CanvasState(image: EditorFixTests.Bitmap(width: 400, height: 300).image())
    }

    func testGuidesUseScreenToleranceAndSkipMovingObjects() {
        let moving = box(55, 60)
        let other = box(121, 100)
        let alignment = CanvasAlignment(bounds: bounds, annotations: [moving, other], excluding: [moving.id])
        let near = alignment.snap(CGRect(x: 84, y: 127, width: 40, height: 40), zoom: 1)
        XCTAssertEqual(near.vertical, 121)
        XCTAssertEqual(near.horizontal, 150)
        XCTAssertEqual(near.offset, CGPoint(x: -3, y: 3))
        XCTAssertEqual(alignment.snap(moving.rect, zoom: 1).offset, .zero)
        XCTAssertNil(alignment.snap(moving.rect, zoom: 1).vertical)
        let point = CGRect(x: 197, y: 2, width: 0, height: 0)
        XCTAssertNil(alignment.snap(point, zoom: 2).vertical)
        XCTAssertEqual(alignment.snap(point, zoom: 1).vertical, 200)
        XCTAssertEqual(alignment.snap(point, zoom: 2).horizontal, 0)
    }

    func testDuplicatePreservesPrivacyAndAssignsIndependentStepNumbers() throws {
        let state = state()
        let arrow = ArrowAnnotation(
            start: CGPoint(x: 50, y: 45), end: CGPoint(x: 170, y: 90), color: .orange,
            strokeWidth: 4, style: .curved, stepNumber: 3
        )
        let cover = RectangleAnnotation(
            rect: CGRect(x: 50, y: 30, width: 60, height: 40),
            strokeColor: .black, fillColor: .black, strokeWidth: 1, isCover: true
        )
        state.annotations = [arrow, cover]
        state.selectedAnnotationIDs = [arrow.id, cover.id]
        state.selectedAnnotationID = arrow.id
        state.duplicateSelection()
        let copies = state.selectedAnnotations()
        XCTAssertEqual(copies.count, 2)
        XCTAssertTrue(state.selectedAnnotationIDs.isDisjoint(with: [arrow.id, cover.id]))
        let copied = try XCTUnwrap(copies.first as? ArrowAnnotation)
        XCTAssertEqual(copied.stepNumber, 4)
        XCTAssertEqual(copied.style, .curved)
        XCTAssertEqual(copied.start, CGPoint(x: 62, y: 33))
        XCTAssertEqual(copies.last?.type, .cover)
        state.undoManager.undo(state: state)
        XCTAssertEqual(state.annotations.map(\.id), [arrow.id, cover.id])
        state.undoManager.redo(state: state)
        XCTAssertEqual(state.annotations.map(\.id), [arrow.id, cover.id] + copies.map(\.id))
    }

    @MainActor
    func testOptionDragAndPanThroughNativeCanvas() throws {
        let state = state()
        let tools = ToolManager()
        let view = CanvasNSView(canvasState: state, toolManager: tools)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        state.zoomLevel = 1
        state.panOffset = .zero
        let first = box(30, 50)
        let second = box(110, 50)
        state.annotations = [first, second]
        state.selectedAnnotationIDs = [first.id, second.id]
        state.selectedAnnotationID = first.id

        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: y), modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
        }

        func key(_ type: NSEvent.EventType, _ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            ))
        }

        view.mouseDown(with: try mouse(.leftMouseDown, 50, 70, .option))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 100, 148, .option))
        XCTAssertTrue(state.isInteracting)
        XCTAssertEqual(state.annotations.count, 2, "Option-drag preview is not part of the document")
        view.mouseUp(with: try mouse(.leftMouseUp, 100, 148, .option))
        XCTAssertFalse(state.isInteracting)
        XCTAssertEqual(state.annotations.count, 4)
        let copies = state.selectedAnnotations().compactMap { $0 as? RectangleAnnotation }
        XCTAssertEqual(copies.map(\.rect), [box(80, 130).rect, box(160, 130).rect])
        XCTAssertEqual(state.undoManager.undoCount, 1)
        view.keyDown(with: try key(.keyDown, 2, "d", .command))
        XCTAssertEqual(state.annotations.count, 6)
        view.keyDown(with: try key(.keyDown, 49, " "))
        view.mouseDown(with: try mouse(.leftMouseDown, 50, 70))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 85, 100))
        view.mouseUp(with: try mouse(.leftMouseUp, 85, 100))
        view.keyUp(with: try key(.keyUp, 49, " "))
        XCTAssertEqual(state.panOffset, CGPoint(x: 35, y: 30))
        XCTAssertEqual(state.undoManager.undoCount, 2)
        state.panOffset = .zero
        view.keyDown(with: try key(.keyDown, 45, "n"))
        view.mouseDown(with: try mouse(.leftMouseDown, 240, 240))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 310, 260))
        view.mouseUp(with: try mouse(.leftMouseUp, 310, 260))
        let leader = try XCTUnwrap(state.annotations.last as? ArrowAnnotation)
        XCTAssertEqual(leader.stepNumber, 1)
        view.mouseDown(with: try mouse(.leftMouseDown, 310, 260))
        view.mouseUp(with: try mouse(.leftMouseUp, 310, 260))
        XCTAssertEqual((state.annotations.last as? CounterAnnotation)?.value, 2)
        view.keyDown(with: try key(.keyDown, 53, "\u{1B}"))
        XCTAssertEqual(tools.currentTool, .textSelect)

        view.mouseDown(with: try mouse(.leftMouseDown, 240, 240))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 198, 180))
        view.mouseUp(with: try mouse(.leftMouseUp, 198, 180))
        let resized = try XCTUnwrap(state.selectedAnnotation() as? ArrowAnnotation)
        XCTAssertEqual(resized.stepNumber, 1)
        XCTAssertEqual(resized.start, CGPoint(x: 200, y: 180))
        XCTAssertEqual(resized.end, leader.end)
        view.keyDown(with: try key(.keyDown, 2, "d"))
        XCTAssertEqual(tools.currentTool, .cover)
        view.mouseDown(with: try mouse(.leftMouseDown, 250, 120))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 356, 173))
        view.mouseUp(with: try mouse(.leftMouseUp, 356, 173))
        XCTAssertEqual(state.annotations.last?.type, .cover)
        XCTAssertEqual(tools.currentTool, .textSelect)
        view.keyDown(with: try key(.keyDown, 48, "\t"))
        XCTAssertTrue(state.controlsHidden)
        view.keyDown(with: try key(.keyDown, 40, "k", .command))
        XCTAssertTrue(state.showCommands)
    }
}

extension CanvasGestureTests {
    @MainActor
    func testRotatedTextDragsKeepOppositeCornerAtEveryZoom() throws {
        let state = state()
        let tools = ToolManager()
        let view = CanvasNSView(canvasState: state, toolManager: tools)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view

        func mouse(_ type: NSEvent.EventType, _ pt: CGPoint) throws -> NSEvent {
            let location = CGPoint(x: pt.x * state.zoomLevel + state.panOffset.x,
                                   y: pt.y * state.zoomLevel + state.panOffset.y)
            return try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
        }

        for (corner, opposite) in [(AnnotationResizeHandle.topRight, AnnotationResizeHandle.bottomLeft),
                                   (.bottomRight, .topLeft), (.bottomLeft, .topRight), (.topLeft, .bottomRight)] {
            for (angle, zoom) in [(CGFloat(0), CGFloat(1)), (32, 0.5), (-70, 2)] {
                let text = TextAnnotation(position: CGPoint(x: 140, y: 120), text: "Hello",
                                          fontName: "Helvetica", fontSize: 32, color: .red, rotationDegrees: angle)
                text.isBold = true
                text.isItalic = true
                text.hasBackground = true
                state.annotations = [text]
                state.selectedAnnotationID = text.id
                state.selectedAnnotationIDs = [text.id]
                state.zoomLevel = zoom
                state.panOffset = CGPoint(x: 200 - 180 * zoom, y: 150 - 140 * zoom)
                func world(_ label: TextAnnotation, _ handle: AnnotationResizeHandle) -> CGPoint {
                    let frame = label.unrotatedFrame
                    return AnnotationGeometry.rotate(point: handle.point(in: frame),
                        around: CGPoint(x: frame.midX, y: frame.midY), by: angle * .pi / 180)
                }
                let grab = world(text, corner)
                let anchor = world(text, opposite)
                let from = CGPoint(x: grab.x + 2 / zoom, y: grab.y + 2 / zoom)
                let to = CGPoint(x: from.x + (grab.x - anchor.x) / 2, y: from.y + (grab.y - anchor.y) / 2)
                let history = state.undoManager.undoCount
                view.mouseDown(with: try mouse(.leftMouseDown, from))
                view.mouseUp(with: try mouse(.leftMouseUp, from))
                XCTAssertEqual(state.undoManager.undoCount, history)
                view.mouseDown(with: try mouse(.leftMouseDown, from))
                view.mouseDragged(with: try mouse(.leftMouseDragged, to))
                XCTAssertNotNil(state.resizingFontSize)
                view.mouseUp(with: try mouse(.leftMouseUp, to))
                let resized = try XCTUnwrap(state.selectedAnnotation() as? TextAnnotation)
                XCTAssertGreaterThan(resized.fontSize, text.fontSize)
                XCTAssertEqual(resized.rotationDegrees, angle)
                XCTAssertEqual(world(resized, opposite).x, anchor.x, accuracy: 0.01)
                XCTAssertEqual(world(resized, opposite).y, anchor.y, accuracy: 0.01)
                XCTAssertTrue(resized.isBold && resized.isItalic && resized.hasBackground)
                XCTAssertNil(state.resizingFontSize)
                XCTAssertEqual(state.undoManager.undoCount, history + 1)
                state.undoManager.undo(state: state)
                XCTAssertEqual((state.selectedAnnotation() as? TextAnnotation)?.fontSize, 32)
                state.undoManager.redo(state: state)
                XCTAssertEqual((state.selectedAnnotation() as? TextAnnotation)?.fontSize, resized.fontSize)
            }
        }
    }

    @MainActor
    func testLineEndpointsHighlighterWidthsAndKeyboardPositioning() throws {
        let state = state()
        let tools = ToolManager()
        let view = CanvasNSView(canvasState: state, toolManager: tools)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = view
        state.zoomLevel = 1
        state.panOffset = .zero
        let a = CGPoint(x: 120, y: 96), b = CGPoint(x: 250, y: 96)
        tools.currentTool = .highlighter
        tools.highlighterWidth = 37
        tools.mouseDown(at: a, canvasState: state)
        tools.mouseDragged(to: b, canvasState: state)
        tools.mouseUp(at: b, canvasState: state)
        let highlight = try XCTUnwrap(state.annotations.first as? HighlighterAnnotation)
        XCTAssertEqual(highlight.strokeWidth, 37)
        tools.currentTool = .textSelect
        let line = LineAnnotation(start: a, end: b, color: .red, strokeWidth: 3, isDashed: true)
        let target = CGPoint(x: 250, y: 137)
        for mark in [line, highlight] as [any EndpointAnnotation] {
            state.annotations = [mark]
            state.selectedAnnotationID = mark.id
            state.selectedAnnotationIDs = [mark.id]
            func mouse(_ type: NSEvent.EventType, _ pt: CGPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            view.mouseDown(with: try mouse(.leftMouseDown, b))
            view.mouseDragged(with: try mouse(.leftMouseDragged, target))
            view.mouseUp(with: try mouse(.leftMouseUp, target))
            let edited = try XCTUnwrap(state.selectedAnnotation() as? any EndpointAnnotation)
            XCTAssertEqual(edited.start, a)
            XCTAssertEqual(edited.end, target)
            if let edited = edited as? LineAnnotation { XCTAssertTrue(edited.isDashed) }
        }
        state.annotations = [line, highlight]
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) throws {
            view.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        try key(0, "a", .command)
        XCTAssertEqual(state.selectedAnnotations().count, 2)
        try key(124, "", [])
        try key(126, "", .shift)
        for case let mark as any EndpointAnnotation in state.annotations {
            XCTAssertEqual(mark.start, CGPoint(x: a.x + 1, y: a.y + 10))
        }
        state.undoManager.undo(state: state)
        for case let mark as any EndpointAnnotation in state.annotations { XCTAssertEqual(mark.start, a) }
    }
}
