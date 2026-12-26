import AppKit
import Carbon.HIToolbox

extension Journey {
    private static let area = CGRect(x: 243, y: 227, width: 261, height: 183)
    private static let pointer = CGPoint(x: 371, y: 309)

    static let areaCursor = Journey(
        name: "area-cursor", title: "Include the cursor in every kind of capture",
        settings: ["includeCursor": true, "windowCaptureIncludeShadow": false]
    ) { stage in
        try stage.snapper.start()
        try stage.openPage(Stage.page)

        // The drag moves the mouse, but the screen froze before it.
        Input.move(to: pointer)
        Input.pause(0.3)
        try stage.openSelector()
        Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        try stage.expectCursor(at: pointer, in: area, after: [], what: "The frozen area")
        var files = stage.savedFiles

        Input.move(to: pointer)
        Input.pause(0.3)
        Input.press(kVK_ANSI_3, [.maskCommand, .maskShift])
        try stage.expectCursor(at: pointer, in: NSScreen.screens[0].frame, after: files, what: "The full screen")
        files = stage.savedFiles

        let windows = stage.snapper.windows.count
        Input.press(kVK_ANSI_5, [.maskCommand, .maskShift])
        try waitFor("the palette") { stage.snapper.windows.count > windows }
        Input.press(kVK_ANSI_3)
        Input.press(kVK_Return)
        try waitFor("the window selector") { stage.selectorIsOpen }
        Input.pause(0.3)
        Input.click(pointer)
        try stage.expectCursor(at: pointer, in: Stage.page, after: files, what: "The window")
    }

    /// With freezing off it is the cursor of when the picture is taken.
    static let areaCursorLive = Journey(
        name: "area-cursor-live", title: "Include the cursor without freezing the screen",
        settings: ["includeCursor": true, "freezeScreen": false]
    ) { stage in
        try stage.snapper.start()
        try stage.openPage(Stage.page)
        try stage.openSelector()
        Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        _ = try stage.nextSavedFile(after: [])
        let files = stage.savedFiles

        try stage.openSelector()
        Input.move(to: pointer)
        Input.pause(0.3)
        Input.press(kVK_Return)
        try stage.expectCursor(at: pointer, in: area, after: files, what: "The live area")
    }
}

private extension Stage {
    /// Fails unless the next capture, of `area` of the screen, shows the page
    /// with a cursor at `point` and nothing else over it.
    func expectCursor(at point: CGPoint, in area: CGRect, after earlier: [URL], what: String) throws {
        let pixels = Pixels(file: try nextSavedFile(after: earlier))!
        try expect(
            pixels.width == Int(area.width) * scale && pixels.height == Int(area.height) * scale,
            "\(what) is \(pixels.width) × \(pixels.height) px"
        )
        let near = CGRect(x: point.x - 14, y: point.y - 14, width: 46, height: 50)
        let shown = area.intersection(Self.page)
        var cursor = 0, wrong = 0
        for y in Int(shown.minY) * scale..<Int(shown.maxY) * scale {
            for x in Int(shown.minX) * scale..<Int(shown.maxX) * scale {
                let expected = Pattern.bits(
                    column: (x / scale - Int(Self.page.minX)) / Pattern.cell, row: (y / scale - Int(Self.page.minY)) / Pattern.cell
                )
                guard pixels.bits(x: x - Int(area.minX) * scale, y: y - Int(area.minY) * scale) != expected else { continue }
                if near.contains(CGPoint(x: x / scale, y: y / scale)) { cursor += 1 } else { wrong += 1 }
            }
        }
        try expect(cursor >= 40 * scale * scale, "\(what) has no cursor at \(point): \(cursor) pixels differ there")
        try expect(wrong == 0, "\(what) has \(wrong) wrong pixels away from the cursor")
        note("\(what): the cursor covers \(cursor) pixels and the rest match")
    }
}
