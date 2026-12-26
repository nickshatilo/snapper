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

    func openPalette() throws {
        let windows = snapper.windows.count
        Input.press(kVK_ANSI_5, [.maskCommand, .maskShift])
        try waitFor("the palette") { self.snapper.windows.count > windows }
    }

    var statusMessageIsShown: Bool {
        // It floats like the thumbnails, but nothing else is this tall.
        snapper.windows.contains { $0.layer == Int(CGWindowLevelForKey(.floatingWindow)) && $0.frame.height == 58 }
    }

    /// Waits for the next saved capture and fails unless it shows `area` of
    /// the page exactly, both in points on the screen.
    func expectCapture(of area: CGRect, after earlier: [URL], what: String) throws {
        let file = try nextSavedFile(after: earlier)
        let origin = CGPoint(x: area.minX - Self.page.minX, y: area.minY - Self.page.minY)
        try expectPage(Pixels(file: file)!, at: origin, size: area.size, what: what)
        try waitFor("the area selector to close") { !self.selectorIsOpen }
    }

    /// Presses Escape before the selector shows, which has to cancel it and
    /// leave the keyboard to the page at once.
    func cancelWhileFreezing() throws {
        var missed = 0
        for _ in 1...5 {
            let before = keysOnPage.count
            Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
            let wasFreezing = !selectorIsOpen
            Input.press(kVK_Escape)
            let escaped = Date()
            guard wasFreezing else {
                try waitFor("Escape to close the area selector") { !self.selectorIsOpen }
                Input.pause(0.5)
                continue
            }

            // Snapper gives the keys back after 1.5 s by itself, which is too late here.
            while Date().timeIntervalSince(escaped) < 1, !keysOnPage.dropFirst(before).contains(kVK_Return) {
                Input.press(kVK_Return)
                Input.pause(0.1)
            }
            let arrived = Date().timeIntervalSince(escaped)
            let keys = keysOnPage.dropFirst(before)
            if keys.contains(kVK_Escape) {
                missed += 1
                note("Escape went to the page")
                _ = try? waitFor("the area selector", timeout: 3) { self.selectorIsOpen }
                Input.press(kVK_Escape)
                try waitFor("Escape to close the area selector") { !self.selectorIsOpen }
                Input.pause(0.5)
                continue
            }
            try expect(keys.contains(kVK_Return), "Return didn't reach the page within a second of Escape")
            while Date().timeIntervalSince(escaped) < 2 {
                try expect(!selectorIsOpen, "The area selector opened after Escape")
                Input.pause(0.02)
            }
            return time("Escape while freezing to Return on the page", arrived)
        }
        try expect(missed == 0, "Escape went to the page \(missed) times while the screen was freezing")
        note("NOT CHECKED: the screen always froze before Escape could be pressed")
    }

    /// Changes what Snapper remembers so the area no longer fits the display.
    func moveLastAreaOffScreen() throws {
        let id = Snapper.bundleID as CFString
        CFPreferencesAppSynchronize(id)
        guard let data = CFPreferencesCopyAppValue("lastArea" as CFString, id) as? Data,
              var saved = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var area = saved["area"] as? [[Double]] else { throw Failure("Snapper remembers no area") }
        area[0][0] = 100_000
        saved["area"] = area
        CFPreferencesSetAppValue("lastArea" as CFString, try JSONSerialization.data(withJSONObject: saved) as CFData, id)
        CFPreferencesAppSynchronize(id)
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
        Input.flick(from: middle, to: CGPoint(x: middle.x + 15, y: middle.y + 9))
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

    static let areaRepeat = Journey(name: "area-repeat", title: "Press Return to capture the last area again") { stage in
        try stage.snapper.start()
        try stage.openPage(Stage.page)
        let area = CGRect(x: 243, y: 227, width: 261, height: 183)

        // With nothing to repeat, Return does nothing.
        try stage.openSelector()
        Input.press(kVK_Return)
        Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        try stage.expectCapture(of: area, after: [], what: "The first area")
        var files = stage.savedFiles
        try expect(files.count == 1, "Return with nothing to repeat made a capture")

        try stage.openSelector()
        Input.press(kVK_Return)
        try stage.expectCapture(of: area, after: files, what: "The repeated area")
        files = stage.savedFiles

        // After a restart, and faster than the selector can open.
        try expect(stage.snapper.quit(), "Snapper didn't quit")
        try stage.snapper.start()
        try stage.openPage(Stage.page)
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        Input.press(kVK_Return)
        try stage.expectCapture(of: area, after: files, what: "The area repeated after a restart")
        files = stage.savedFiles

        // From the palette, where the first Return chooses Area.
        let keys = stage.keysOnPage
        try stage.openPalette()
        Input.press(kVK_Return)
        Input.pause(0.05)
        Input.press(kVK_Return)
        try stage.expectCapture(of: area, after: files, what: "The area repeated from the palette")
        try expect(stage.keysOnPage == keys, "Return reached the page: \(stage.keysOnPage.dropFirst(keys.count))")
        files = stage.savedFiles

        try stage.cancelWhileFreezing()
        try expect(stage.savedFiles == files, "Escape or the Return after it made a capture")

        // Copy text has no last area to repeat and leaves this one alone.
        try stage.openPalette()
        Input.press(kVK_ANSI_5)
        Input.press(kVK_Return)
        try waitFor("the area selector") { stage.selectorIsOpen }
        Input.pause(0.3)
        Input.press(kVK_Return)
        Input.drag(from: CGPoint(x: 520, y: 430), to: CGPoint(x: 700, y: 520))
        try waitFor("the status message", timeout: 30) { stage.statusMessageIsShown }
        try stage.openSelector()
        Input.press(kVK_Return)
        try stage.expectCapture(of: area, after: files, what: "The area repeated after Copy text")
        files = stage.savedFiles

        // A resolution or display change is the same as an area that is too far out.
        try expect(stage.snapper.quit(), "Snapper didn't quit")
        try stage.moveLastAreaOffScreen()
        try stage.snapper.start()
        try stage.openPage(Stage.page)
        try stage.openSelector()
        Input.press(kVK_Return)
        Input.press(kVK_Escape)
        try waitFor("Escape to close the area selector") { !stage.selectorIsOpen }
        try expect(stage.savedFiles == files, "Return captured an area that is off the screen")
    }
}
