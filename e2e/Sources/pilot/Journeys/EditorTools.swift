import AppKit
import Carbon.HIToolbox

extension Journey {
    static let editorTools = Journey(name: "editor-tools", title: "Every drawing tool is one or two clicks away") { stage in
        let snapper = stage.snapper
        func button(_ name: String) -> Element? { snapper.find(name, role: kAXButtonRole) }
        func waitForButton(_ name: String) throws -> Element { try snapper.wait(for: name, role: kAXButtonRole) }
        func waitUntilGone(_ name: String) throws {
            try waitFor("“\(name)” to go away") { button(name) == nil }
        }

        func openEditor() throws {
            let earlier = stage.savedFiles
            Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
            try waitFor("the area selector") { snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width } }
            Input.pause(0.3)
            Input.drag(from: CGPoint(x: 200, y: 200), to: CGPoint(x: 600, y: 500))
            _ = try stage.nextSavedFile(after: earlier)
            // Its buttons show only under the mouse.
            try waitFor("the thumbnail") { snapper.thumbnails != nil }
            Input.pause(0.5)
            Input.move(to: CGPoint(x: snapper.thumbnails!.midX, y: snapper.thumbnails!.midY))
            try waitForButton("Edit").click()
            _ = try snapper.wait(for: "Annotation Editor", role: kAXWindowRole)
            // The window is still settling when its first button appears.
            _ = try waitForButton("Crop")
            Input.pause(0.5)
        }

        // White, so anything drawn on it shows.
        try snapper.start()
        try stage.openPage(CGRect(x: 100, y: 100, width: 800, height: 560), text: [" "])
        try openEditor()

        let editor = try snapper.wait(for: "Annotation Editor", role: kAXWindowRole)
        var tiny = CGSize(width: 100, height: 100)
        AXUIElementSetAttributeValue(editor.ref, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &tiny)!)
        Input.pause(0.5)
        let window = editor.frame
        for name in ["Select", "Arrow", "Rectangle", "Text", "Pencil", "Numbered step", "Solid cover", "Crop", "All tools and actions"] {
            let frame = try waitForButton(name).frame
            try expect(window.contains(frame), "“\(name)” is outside the smallest window: \(frame) in \(window)")
        }
        stage.note("All nine buttons fit a \(Int(window.width)) × \(Int(window.height)) window")

        try waitForButton("More shapes").click()
        for name in ["Rectangle", "Ellipse", "Line", "Spotlight"] {
            let frame = try waitForButton(name).frame
            try expect(window.contains(frame), "“\(name)” is outside the smallest window: \(frame) in \(window)")
        }
        try waitForButton("Ellipse").click()
        try waitUntilGone("Rectangle")
        _ = try waitForButton("Ellipse")
        stage.note("The corner mark opened the shapes, and Ellipse took the button")

        // The picture sits in the middle, between a 44 pt header and a 64 pt footer.
        let middle = CGPoint(x: window.midX, y: window.minY + 44 + (window.height - 108) / 2)
        Input.drag(from: CGPoint(x: middle.x - 60, y: middle.y - 40), to: CGPoint(x: middle.x + 60, y: middle.y + 40))
        Input.pause(0.3)
        let earlier = stage.savedFiles
        Input.press(kVK_ANSI_S, .maskCommand)
        let drawing = try stage.pixels(of: stage.nextSavedFile(after: earlier))
        let shown = min(1, (window.width - 24) / CGFloat(drawing.width), (window.height - 108 - 24) / CGFloat(drawing.height))
        func isMarked(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let column = drawing.width / 2 + Int(x / shown), row = drawing.height / 2 + Int(y / shown)
            return (-4...4).contains { dx in (-4...4).contains { dy in drawing.rgba(x: column + dx, y: row + dy).g < 200 } }
        }
        try expect(isMarked(-60, 0) && isMarked(60, 0) && isMarked(0, -40) && isMarked(0, 40), "The ellipse isn't where it was drawn")
        try expect(!isMarked(-60, -40) && !isMarked(60, 40) && !isMarked(0, 0), "Something other than an ellipse was drawn")
        stage.note("Drew and saved an ellipse")

        let pencil = try waitForButton("Pencil").frame
        let pencilCenter = CGPoint(x: pencil.midX.rounded(), y: pencil.midY.rounded())
        Input.drag(from: pencilCenter, to: pencilCenter, steps: 1, hold: 0.8)
        try waitForButton("Highlighter").click()
        try waitUntilGone("Pencil")
        stage.note("Holding opened the drawing tools")

        let cover = try waitForButton("Solid cover").frame
        rightClick(CGPoint(x: cover.midX.rounded(), y: cover.midY.rounded()))
        _ = try waitForButton("Pixelate")
        Input.press(kVK_DownArrow)
        Input.press(kVK_Return)
        try waitUntilGone("Solid cover")
        _ = try waitForButton("Blur")
        stage.note("Right-clicking opened the covers, and the arrow keys chose Blur")

        try waitForButton("More shapes").click()
        _ = try waitForButton("Spotlight")
        Input.press(kVK_Escape)
        try waitUntilGone("Spotlight")
        try waitForButton("More shapes").click()
        _ = try waitForButton("Spotlight")
        Input.click(middle)
        try waitUntilGone("Spotlight")
        stage.note("Escape and a click outside both closed it")

        Input.press(kVK_ANSI_L)
        _ = try waitForButton("Line")
        try expect(button("Spotlight") == nil, "Pressing L opened the shapes")
        stage.note("L chose Line without opening anything")

        try expect(snapper.quit(), "Snapper didn't quit")
        try snapper.start()
        try openEditor()
        for name in ["Line", "Highlighter", "Blur"] {
            try expect(button(name) != nil, "“\(name)” wasn't remembered")
        }
        stage.note("The last tools used were remembered after a restart")
    }

    private static func rightClick(_ point: CGPoint) {
        Input.move(to: point)
        Input.pause(0.05)
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .right)?.post(tap: .cghidEventTap)
            Input.pause(0.05)
        }
    }
}
