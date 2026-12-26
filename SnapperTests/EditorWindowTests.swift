import AppKit
import XCTest
@testable import Snapper

final class EditorWindowTests: XCTestCase {
    @MainActor
    func testNativeEditorCommandsDrawingAndExport() throws {
        let suite = "EditorWindowTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = AnnotationEditorWindow.saveOptionsProvider
        defer {
            AnnotationEditorWindow.saveOptionsProvider = previous
            try? FileManager.default.removeItem(at: directory)
        }
        AnnotationEditorWindow.saveOptionsProvider = {
            var options = CaptureOptions()
            options.format = .png
            options.saveDirectory = directory
            return options
        }

        let source = EditorFixTests.Bitmap(width: 720, height: 480)
        source.fill(CGRect(x: 0, y: 0, width: 720, height: 480), r: 1, g: 1, b: 1)
        let editor = AnnotationEditorWindow(image: source.image(), scale: 2, styleDefaults: defaults)
        let window = editor.window
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        func layout() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        }
        layout()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        let state = canvas.canvasState

        func key(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            ))
            if !flags.contains(.command) || !window.performKeyEquivalent(with: event) {
                window.sendEvent(event)
            }
            layout()
        }
        func openCommands() throws -> NSTextView {
            try key("k", 40, .command)
            XCTAssertTrue(state.showCommands)
            // SwiftUI assigns focus after presenting the palette. On a busy
            // runner the field editor may arrive several layout passes later.
            let deadline = Date(timeIntervalSinceNow: 2)
            while !(window.firstResponder is NSTextView), Date() < deadline {
                layout()
            }
            return try XCTUnwrap(window.firstResponder as? NSTextView, "Command search did not receive focus")
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
            let point = CGPoint(x: x * state.zoomLevel + state.panOffset.x, y: y * state.zoomLevel + state.panOffset.y)
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            // The test host can be inactive on a headless runner. Use the
            // real window hit-test and dispatch to its AppKit responder.
            let recipient = try XCTUnwrap(window.contentView?.hitTest(event.locationInWindow))
            XCTAssertTrue(recipient === canvas)
            switch type {
            case .leftMouseDown: recipient.mouseDown(with: event)
            case .leftMouseDragged: recipient.mouseDragged(with: event)
            case .leftMouseUp: recipient.mouseUp(with: event)
            default: XCTFail("Unexpected event")
            }
            layout()
        }
        try key("a", 0)
        XCTAssertEqual(canvas.toolManager.currentTool, .arrow)
        try mouse(.leftMouseDown, 90, 300)
        try mouse(.leftMouseDragged, 250, 150)
        try mouse(.leftMouseUp, 250, 150)
        XCTAssertEqual(canvas.toolManager.currentTool, .textSelect)
        let arrow = try XCTUnwrap(state.selectedAnnotation() as? ArrowAnnotation)
        XCTAssertEqual(arrow.end.x, 250, accuracy: 2)
        let field = try openCommands()
        field.insertText("toggle arrow", replacementRange: field.selectedRange())
        layout()
        try key("\r", 36)
        XCTAssertFalse(state.showCommands)
        XCTAssertEqual((state.selectedAnnotation() as? ArrowAnnotation)?.stepNumber, 1)
        try key("n", 45)
        try mouse(.leftMouseDown, 570, 210)
        try mouse(.leftMouseUp, 570, 210)
        XCTAssertEqual((state.annotations.last as? CounterAnnotation)?.value, 2)
        try mouse(.leftMouseDown, 520, 285)
        try mouse(.leftMouseDragged, 600, 350)
        try mouse(.leftMouseUp, 600, 350)
        XCTAssertEqual((state.annotations.last as? ArrowAnnotation)?.stepNumber, 3)
        try key("\u{1B}", 53)
        XCTAssertEqual(canvas.toolManager.currentTool, .textSelect)
        try key("\t", 48)
        XCTAssertTrue(state.controlsHidden)
        try key("\t", 48)
        XCTAssertFalse(state.controlsHidden)
        try key("t", 17)
        try mouse(.leftMouseDown, 90, 60)
        let editorField = try XCTUnwrap(window.firstResponder as? NSTextView)
        editorField.insertText("Text", replacementRange: editorField.selectedRange())
        try key("\r", 36)
        XCTAssertEqual((state.annotations.last as? TextAnnotation)?.text, "Text")
        try key("\r", 36)
        let reopened = try XCTUnwrap(window.firstResponder as? NSTextView)
        reopened.insertText("Discard", replacementRange: reopened.selectedRange())
        try key("\u{1B}", 53)
        XCTAssertEqual((state.annotations.last as? TextAnnotation)?.text, "Text")
        try key("\r", 36)
        let edited = try XCTUnwrap(window.firstResponder as? NSTextView)
        edited.insertText("Meet here", replacementRange: edited.selectedRange())
        try key("\r", 36)
        XCTAssertEqual((state.annotations.last as? TextAnnotation)?.text, "Meet here")
        XCTAssertEqual(canvas.toolManager.currentTool, .textSelect)
        _ = try openCommands()
        try key(String(Character(NSEvent.SpecialKey.downArrow.unicodeScalar)), 125, .function)
        try key("\r", 36)
        XCTAssertTrue(state.presentation.enabled, "Down arrow should choose the second result")
        try key("z", 6, .command)
        XCTAssertFalse(state.presentation.enabled)
        let search = try openCommands()
        search.insertText("presentation", replacementRange: search.selectedRange())
        layout()
        try key("\r", 36)
        XCTAssertTrue(state.presentation.enabled)
        try key("s", 1, .command)
        let file = try XCTUnwrap(state.lastSavedURL)
        let saved = try XCTUnwrap(ImageUtils.loadImage(at: file))
        XCTAssertEqual(saved.image.width, 816)
        XCTAssertEqual(saved.image.height, 576)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        EditorExporter.copyToClipboard(state, screen: nil, to: board)
        let data = try XCTUnwrap(board.data(forType: .png))
        let copied = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(copied.pixelsWide, saved.image.width)
        XCTAssertEqual(copied.size.width, 408, accuracy: 0.1)
        XCTAssertFalse(state.hasUnsavedChanges)
    }

    @MainActor private func findCanvas(_ view: NSView?) -> CanvasNSView? {
        if let canvas = view as? CanvasNSView { return canvas }
        for child in view?.subviews ?? [] {
            if let canvas = findCanvas(child) { return canvas }
        }
        return nil
    }

    func testStylePreferencesRoundTripAndDoNotCaptureDocumentText() throws {
        let suite = "StyleTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tools = ToolManager()
        tools.rememberStyle(of: ArrowAnnotation(start: .zero, end: CGPoint(x: 10, y: 12),
                                                color: .orange, strokeWidth: 7, style: .curved))
        tools.rememberStyle(of: TextAnnotation(position: .zero, text: "private sample",
                                               fontName: "Georgia", fontSize: 33, color: .purple))
        EditorStyle(tools).save(to: defaults)
        let restored = ToolManager()
        EditorStyle.restore(into: restored, from: defaults)
        XCTAssertEqual(restored.arrowStyle, .curved)
        XCTAssertEqual(restored.strokeWidth, 7)
        XCTAssertEqual(restored.fontName, "Georgia")
        XCTAssertEqual(restored.fontSize, 33)
        XCTAssertEqual(restored.strokeColor, NSColor.purple.usingColorSpace(.sRGB))
        // Tools picked in two open editors are both remembered.
        ToolGroup.remember(.ellipse, in: defaults)
        ToolGroup.remember(.blur, in: defaults)
        EditorStyle(ToolManager()).save(to: defaults)
        EditorStyle.restore(into: restored, from: defaults)
        XCTAssertEqual(ToolGroup.allCases.map(restored.tool(for:)), [.ellipse, .pencil, .blur])
        let data = try XCTUnwrap(defaults.data(forKey: "editor.drawingStyle"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private sample"))
    }
}

extension EditorWindowTests {
    @MainActor private func findSizeField(_ view: NSView?) -> InspectorNumberField? {
        if let field = view as? InspectorNumberField { return field }
        for child in view?.subviews ?? [] {
            if let field = findSizeField(child) { return field }
        }
        return nil
    }

    @MainActor
    func testStrokeWidthCaretKeepsSystemColorAfterEditingRedText() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = EditorFixTests.Bitmap(width: 720, height: 480)
        let editor = AnnotationEditorWindow(image: source.image(), scale: 2, styleDefaults: defaults)
        let window = editor.window
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        let state = canvas.canvasState
        let box = RectangleAnnotation(rect: CGRect(x: 60, y: 80, width: 140, height: 80),
                                      strokeColor: .magenta, fillColor: nil, strokeWidth: 3)
        let label = TextAnnotation(position: CGPoint(x: 300, y: 240), text: "Hello",
                                   fontName: "Helvetica", fontSize: 32, color: .systemRed)
        state.annotations = [box, label]
        func select(_ id: UUID) {
            state.selectedAnnotationID = id
            state.selectedAnnotationIDs = [id]
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        }
        func strokeCaret() throws -> NSColor {
            select(box.id)
            // Wait for SwiftUI to replace the font-size inspector with stroke width.
            let deadline = Date(timeIntervalSinceNow: 1)
            while findSizeField(window.contentView)?.stringValue != "3", Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
            let field = try XCTUnwrap(findSizeField(window.contentView))
            XCTAssertEqual(field.stringValue, "3")
            field.selectText(nil)
            return try XCTUnwrap(field.currentEditor() as? NSTextView).insertionPointColor
        }
        let initialColor = try strokeCaret()
        window.makeFirstResponder(canvas)
        select(label.id)
        canvas.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        )))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        let input = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertEqual(input.string, "Hello")
        input.insertText("Edited", replacementRange: input.selectedRange())
        state.commitPendingEdits()
        let edited = try XCTUnwrap(state.selectedAnnotation() as? TextAnnotation)
        XCTAssertEqual(edited.text, "Edited")
        XCTAssertEqual(edited.color, .systemRed)
        XCTAssertEqual(try strokeCaret(), initialColor)
    }

    @MainActor
    func testTextInspectorScrubEntryCancelAndExport() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = EditorFixTests.Bitmap(width: 720, height: 480)
        let editor = AnnotationEditorWindow(image: source.image(), scale: 2, styleDefaults: defaults)
        let window = editor.window
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        func layout() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        }
        layout()
        let canvas = try XCTUnwrap(findCanvas(window.contentView))
        let state = canvas.canvasState
        let text = TextAnnotation(position: CGPoint(x: 200, y: 120), text: "Hello",
                                  fontName: "Helvetica", fontSize: 84, color: .systemRed)
        state.addAnnotation(text)
        state.selectedAnnotationIDs = [text.id]
        state.selectedAnnotationID = text.id
        layout()
        let field = try XCTUnwrap(findSizeField(window.contentView))
        func mouse(_ type: NSEvent.EventType, dx: CGFloat = 0) throws -> NSEvent {
            let pt = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: pt.x + dx, y: pt.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
        }
        func enter(_ digits: String) throws {
            field.mouseDown(with: try mouse(.leftMouseDown))
            field.mouseUp(with: try mouse(.leftMouseUp))
            layout()
            let input = try XCTUnwrap(window.firstResponder as? NSTextView)
            input.insertText(digits, replacementRange: input.selectedRange())
            layout()
        }
        func key(_ chars: String, _ code: UInt16) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)))
            layout()
        }
        func size() -> CGFloat? { (state.selectedAnnotation() as? TextAnnotation)?.fontSize }
        let down = try mouse(.leftMouseDown)
        XCTAssertTrue(window.contentView?.hitTest(down.locationInWindow) === field)
        field.mouseDown(with: down)
        field.mouseDragged(with: try mouse(.leftMouseDragged, dx: 12))
        field.mouseDragged(with: try mouse(.leftMouseDragged, dx: 32))
        field.mouseUp(with: try mouse(.leftMouseUp, dx: 32))
        layout()
        XCTAssertEqual(size(), 100)
        state.undoManager.undo(state: state)
        layout()
        XCTAssertEqual(size(), 84)
        try enter("128")
        try key("\r", 36)
        XCTAssertEqual(size(), 128)
        try enter("20")
        try key("\u{1B}", 53)
        XCTAssertEqual(size(), 128)
        try enter("44")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        EditorExporter.copyToClipboard(state, screen: nil, to: board)
        XCTAssertEqual(size(), 44)
        XCTAssertNotNil(board.data(forType: .png))
        XCTAssertFalse(state.hasUnsavedChanges)
    }
}

extension EditorWindowTests {
    @MainActor
    func testOCRSelectionAndClipboardFollowCoversAndUndo() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = EditorFixTests.Bitmap(width: 960, height: 300)
        let bounds = CGRect(x: 0, y: 0, width: 960, height: 300)
        source.fill(bounds, r: 1, g: 1, b: 1)
        for (word, y) in [("Public", 185), ("Private", 40)] {
            TextAnnotation(position: CGPoint(x: 95, y: y), text: word, fontName: "Helvetica",
                           fontSize: 64, color: .black).render(in: source.context)
        }
        let editor = AnnotationEditorWindow(image: source.image(), scale: 2, styleDefaults: defaults)
        let window = editor.window
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(findCanvas(window.contentView))
        let state = view.canvasState
        view.toolManager.currentTool = .ocr
        view.display()
        for _ in 0..<200 where state.isOCRProcessing {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(state.isOCRProcessing)
        XCTAssertGreaterThanOrEqual(state.recognizedTextRegionCount, 2)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        state.selectRecognizedText?()
        XCTAssertTrue(state.hasSelectedText)
        XCTAssertTrue(view.copySelectedTextToPasteboard(to: board))
        XCTAssertTrue(try XCTUnwrap(board.string(forType: .string)).contains("Private"))
        func cover(_ rect: CGRect) -> RectangleAnnotation {
            RectangleAnnotation(rect: rect, strokeColor: .black, fillColor: .black, strokeWidth: 1, isCover: true)
        }
        state.addAnnotation(cover(CGRect(x: 0, y: 0, width: 960, height: 148)))
        XCTAssertTrue(view.copySelectedTextToPasteboard(to: board))
        XCTAssertEqual(board.string(forType: .string), "Public")
        state.addAnnotation(cover(bounds))
        XCTAssertFalse(view.copySelectedTextToPasteboard(to: board))
        XCTAssertFalse(state.hasSelectedText)
        state.undoManager.undo(state: state)
        state.selectRecognizedText?()
        XCTAssertTrue(view.copySelectedTextToPasteboard(to: board))
        XCTAssertEqual(board.string(forType: .string), "Public")
        state.undoManager.redo(state: state)
        XCTAssertFalse(view.copySelectedTextToPasteboard(to: board))
        XCTAssertFalse(state.hasSelectedText)
    }
}
