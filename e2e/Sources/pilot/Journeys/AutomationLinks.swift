import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: links that don't start Snapper, leave it in front, capture
    /// without a person choosing, interrupt a capture, accept extra words or
    /// can take over the Mac in a loop.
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
        func waitForSelector(_ what: String) throws {
            try waitFor("the selector from \(what)", timeout: 15) { covers() == 1 && isInFront() }
            Input.pause(0.3)
        }
        func waitForThePage() throws {
            try waitFor("the page to get the keyboard back") { !isInFront() }
        }
        func waitUntilOver() throws {
            try waitFor("the capture to end") { covers() == 0 }
            try waitForThePage()
        }
        /// Some things have to stay away, which takes a while to be sure of.
        func expectFor(_ seconds: Double, _ condition: () -> Bool, _ message: String) throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                try expect(condition(), message)
                Input.pause(0.05)
            }
        }
        /// Longer than Snapper ignores capture links after one of them.
        func waitForNextLink() { Input.pause(10.5) }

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

        // A page in a loop. The keyboard shortcuts aren't held back.
        var earlier = stage.savedFiles
        for _ in 0..<3 { try open("snapper://capture/area") }
        try expectFor(2, { covers() == 0 }, "Links in a loop opened the selector again")
        try waitForThePage()
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitForSelector("⌘⇧4")
        stage.note("Links in a loop were ignored, and ⌘⇧4 worked")

        for link in ["snapper://capture/window", "snapper://settings", "snapper://delete"] { try open(link) }
        try expectFor(3, { covers() == 1 && snapper.find("Settings", role: kAXWindowRole) == nil }, "A link disturbed the open selector")
        Input.press(kVK_Escape)
        try waitUntilOver()
        stage.note("Links were ignored while choosing an area")

        let unknown = [
            "snapper://capture/screen", "snapper://capture/timer?seconds=5",
            "snapper://capture/area?saveDirectory=/tmp", "snapper://history/clear",
        ]
        for link in unknown {
            let message = { snapper.windows.contains { $0.layer == Int(CGWindowLevelForKey(.statusWindow)) && $0.frame.height == 58 } }
            try open(link)
            try waitFor("a short message about \(link)") { message() }
            try waitFor("the message to go") { covers() == 0 && !message() }
        }
        try expectFor(4, { covers() == 0 }, "An unknown link started a capture")
        try waitForThePage()
        try expect(stage.savedFiles == earlier, "A link captured something by itself")
        stage.note("Unknown links, and any for the whole screen, only got a message")

        waitForNextLink()
        earlier = stage.savedFiles
        try open("snapper://capture/window")
        try waitForSelector("snapper://capture/window")
        Input.click(CGPoint(x: 300, y: 300))
        try stage.expectPage(Pixels(file: try stage.nextSavedFile(after: earlier))!, at: .zero, size: page.size, what: "The window")
        try waitUntilOver()

        waitForNextLink()
        try open("snapper://capture/scroll")
        try waitForSelector("snapper://capture/scroll")
        Input.press(kVK_Escape)
        try waitUntilOver()

        waitForNextLink()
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
        try expectFor(2, { snapper.find("Settings", role: kAXWindowRole) == nil }, "Two links in a row both opened a window")
        Input.pause(3.5)
        try open("snapper://settings")
        _ = try snapper.wait(for: "Settings", role: kAXWindowRole)
    }
}
