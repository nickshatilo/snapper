import AppKit
import Carbon.HIToolbox

extension Stage {
    static let page = CGRect(x: 100, y: 100, width: 800, height: 560)

    var selectorIsOpen: Bool {
        snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
    }

    func openSelector() throws {
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitFor("the area selector") { self.selectorIsOpen }
        Input.pause(0.3)
    }

    /// Waits for the next saved capture and fails unless it shows `area` of
    /// the page exactly, both in points on the screen.
    func expectCapture(of area: CGRect, after earlier: [URL], what: String) throws {
        let file = try nextSavedFile(after: earlier)
        let origin = CGPoint(x: area.minX - Self.page.minX, y: area.minY - Self.page.minY)
        try expectPage(Pixels(file: file)!, at: origin, size: area.size, what: what)
        try waitFor("the area selector to close") { !self.selectorIsOpen }
    }
}

extension Journey {
    static let areaAdjust = Journey(name: "area-adjust", title: "Hold Option to adjust an area before capturing it") { stage in
        try stage.snapper.start()
        try stage.openPage(Stage.page)
        var area = CGRect(x: 243, y: 227, width: 261, height: 183)
        func corner(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.maxX, y: rect.maxY) }

        try stage.openSelector()
        Input.drag(from: area.origin, to: corner(area), option: true)
        for _ in 1...3 { Input.press(kVK_RightArrow) }
        Input.press(kVK_DownArrow, .maskShift)
        area = area.offsetBy(dx: 3, dy: 10)
        Input.press(kVK_RightArrow, .maskAlternate)
        Input.press(kVK_UpArrow, [.maskAlternate, .maskShift])
        area.size.width += 1
        area.size.height -= 10

        // Its top left corner, then its middle.
        Input.drag(from: area.origin, to: CGPoint(x: area.minX - 20, y: area.minY - 12))
        area = CGRect(x: area.minX - 20, y: area.minY - 12, width: area.width + 20, height: area.height + 12)
        let middle = CGPoint(x: area.midX.rounded(), y: area.midY.rounded())
        Input.drag(from: middle, to: CGPoint(x: middle.x + 15, y: middle.y + 9))
        area = area.offsetBy(dx: 15, dy: 9)
        try expect(stage.selectorIsOpen, "The area didn't stay open")

        Input.press(kVK_Return)
        try stage.expectCapture(of: area, after: [], what: "The adjusted area")
        let first = stage.savedFiles
        try expect(first.count == 1, "Adjusting made \(first.count) captures")

        try stage.openSelector()
        Input.drag(from: area.origin, to: corner(area), option: true)
        Input.press(kVK_Escape)
        try waitFor("Escape to close the area selector") { !stage.selectorIsOpen }

        try stage.openSelector()
        Input.drag(from: area.origin, to: corner(area), option: true)
        Input.click(middle, count: 2)
        try stage.expectCapture(of: area, after: first, what: "The double-clicked area")
        try expect(stage.savedFiles.count == 2, "Escape or the double click left \(stage.savedFiles.count - 1) captures, not 1")
    }
}
