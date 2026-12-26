import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: links that don't start Snapper, leave it in front, capture the
    /// screen without a warning, interrupt a capture or accept extra words.
    static let automationLinks = Journey(
        name: "automation-links", title: "Open snapper:// links, good and bad",
        settings: ["windowCaptureIncludeShadow": false, "SUEnableAutomaticChecks": false]
    ) { stage in
        let snapper = stage.snapper
        let screen = NSScreen.screens[0].frame
        let page = CGRect(x: 100, y: 100, width: 800, height: 560)
        func open(_ link: String) throws { try Shell.run("/usr/bin/open", [link]) }
        /// Selectors and the countdown cover the screen above everything.
        func covers() -> Int { snapper.windows.filter { $0.frame.width >= screen.width && $0.layer > 1000 }.count }
        func isInFront() -> Bool {
            guard let pid = snapper.process?.processIdentifier else { return false }
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, &value)
            return value as? Bool == true
        }
        func waitForSelector(_ link: String) throws {
            try waitFor("the selector from \(link)", timeout: 15) { covers() == 1 && isInFront() }
            Input.pause(0.3)
        }
        func waitUntilOver() throws {
            try waitFor("the capture to end") { covers() == 0 }
            try waitFor("the page to get the keyboard back") { !isInFront() }
        }
        /// Some things have to stay away, which takes a while to be sure of.
        func expectFor(_ seconds: Double, _ condition: () -> Bool, _ message: String) throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                try expect(condition(), message)
                Input.pause(0.05)
            }
        }

        // macOS learns about the links when Snapper first runs.
        try snapper.start()
        try expect(snapper.quit(), "Snapper didn't quit")
        try stage.openPage(page)

        let area = CGRect(x: 163, y: 187, width: 421, height: 303)
        try open("snapper://capture/area")
        try waitForSelector("snapper://capture/area")
        Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        let first = try stage.nextSavedFile(after: [])
        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        try stage.expectPage(Pixels(file: first)!, at: origin, size: area.size, what: "The area")
        try waitUntilOver()
        stage.note("A link started Snapper, captured an area and gave the keyboard back")

        var earlier = stage.savedFiles
        try open("snapper://capture/window")
        try waitForSelector("snapper://capture/window")
        Input.click(CGPoint(x: 300, y: 300))
        try stage.expectPage(Pixels(file: try stage.nextSavedFile(after: earlier))!, at: .zero, size: page.size, what: "The window")
        try waitUntilOver()

        // A web page could open this one, so it must be seen coming.
        earlier = stage.savedFiles
        try open("snapper://capture/screen")
        try waitFor("the countdown") { covers() == 1 }
        let counting = Date()
        try expectFor(2, { covers() == 1 && stage.savedFiles == earlier }, "The screen was captured without a countdown")
        let whole = Pixels(file: try stage.nextSavedFile(after: earlier, timeout: 15))!
        stage.time("Countdown to file", Date().timeIntervalSince(counting))
        try expect(whole.width >= Int(screen.width) * stage.scale, "The screen's picture is only \(whole.width) px wide")
        try waitUntilOver()

        earlier = stage.savedFiles
        try open("snapper://capture/timer?seconds=5")
        try waitFor("the countdown") { covers() == 1 }
        Input.press(kVK_Escape)
        try waitFor("Escape to stop the countdown", timeout: 2) { covers() == 0 }
        try expectFor(6, { covers() == 0 && stage.savedFiles == earlier }, "The cancelled countdown captured the screen")
        stage.note("Escape stopped a countdown")

        try open("snapper://capture/area")
        try waitForSelector("snapper://capture/area")
        for link in ["snapper://capture/screen", "snapper://settings", "snapper://delete"] { try open(link) }
        try expectFor(4, { covers() == 1 && snapper.find("Settings", role: kAXWindowRole) == nil }, "A link disturbed the open selector")
        Input.press(kVK_Escape)
        try waitUntilOver()
        try expect(stage.savedFiles == earlier, "A link captured something during another capture")
        stage.note("Links were ignored while choosing an area")

        for link in ["snapper://capture/screen?path=/tmp/taken.png", "snapper://capture/area?saveDirectory=/tmp", "snapper://history/clear"] {
            let message = { snapper.windows.contains { $0.layer == Int(CGWindowLevelForKey(.statusWindow)) && $0.frame.height == 58 } }
            try open(link)
            try waitFor("a short message about \(link)") { message() }
            try waitFor("the message to go") { covers() == 0 && !message() }
        }
        try expectFor(1, { covers() == 0 }, "An unknown link started a capture")
        try expect(stage.savedFiles == earlier, "An unknown link captured something")
        try expect(!FileManager.default.fileExists(atPath: "/tmp/taken.png"), "A link chose where to save")
        stage.note("Unknown links only got a message")

        try open("snapper://capture/scroll")
        try waitForSelector("snapper://capture/scroll")
        Input.press(kVK_Escape)
        try waitUntilOver()

        try stage.openPage(CGRect(x: 100, y: 100, width: 800, height: 300), text: ["Lunch by the lake at noon"])
        NSPasteboard.general.clearContents()
        try open("snapper://capture/text")
        try waitForSelector("snapper://capture/text")
        Input.drag(from: CGPoint(x: 110, y: 110), to: CGPoint(x: 610, y: 260))
        try waitFor("the text to be copied", timeout: 30) {
            NSPasteboard.general.string(forType: .string)?.contains("Lunch by the lake at noon") == true
        }
        try waitUntilOver()
        stage.note("Copied text")

        try open("snapper://history")
        _ = try snapper.wait(for: "Capture History", role: kAXWindowRole)
        try open("snapper://settings")
        _ = try snapper.wait(for: "Settings", role: kAXWindowRole)
    }
}
