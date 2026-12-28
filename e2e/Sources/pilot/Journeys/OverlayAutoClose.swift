import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: thumbnails that never close, close while in use, take their
    /// file or History entry with them, or close with the only copy.
    static let overlayAutoClose = Journey(
        name: "overlay-auto-close", title: "Thumbnails close by themselves, but never lose a capture",
        settings: ["thumbnailAutoCloseSeconds": 5, "SUEnableAutomaticChecks": false]
    ) { stage in
        let snapper = stage.snapper
        let away = CGPoint(x: 300, y: 300)
        let history = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Snapper/History")
        func files(in folder: URL) -> Set<String> {
            Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") })
        }
        /// Takes a capture and returns when its thumbnail appeared.
        func capture() throws -> Date {
            Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
            try waitFor("the area selector") {
                snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
            }
            Input.pause(0.3)
            Input.drag(from: CGPoint(x: 160, y: 160), to: CGPoint(x: 560, y: 460))
            try waitFor("the thumbnail", timeout: 10) { snapper.thumbnails != nil }
            return Date()
        }
        func expectToStay(_ seconds: Double, _ message: String) throws {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                try expect(snapper.thumbnails != nil, message)
                Input.pause(0.05)
            }
        }
        /// Waits for it to close, and checks that it waited for five seconds.
        func expectToClose(since start: Date, _ what: String) throws {
            // macOS can leave a window out of its list for an instant.
            var gone: Date?
            try waitFor("the thumbnail to close", timeout: 12) {
                gone = snapper.thumbnails == nil ? gone ?? Date() : nil
                return gone.map { Date().timeIntervalSince($0) > 0.3 } ?? false
            }
            let seconds = gone!.timeIntervalSince(start)
            stage.time(what, seconds)
            try expect(seconds > 4, "The thumbnail closed after only \(seconds) s")
        }

        try snapper.start()
        try stage.openPage(CGRect(x: 100, y: 100, width: 800, height: 560))

        var shown = try capture()
        let file = try stage.nextSavedFile(after: [])
        // A record's small picture goes when the record does.
        let pictures = history.appendingPathComponent("thumbnails")
        let entries = files(in: pictures)
        try expect(entries.count == 1, "History has \(entries.count) pictures, not 1")
        try expectToClose(since: shown, "Left alone until closed")
        Input.pause(0.5)
        try expect(Pixels(file: file) != nil, "The file went with its thumbnail")
        try expect(files(in: pictures) == entries, "The History entry went with its thumbnail")

        _ = try capture()
        Input.move(to: CGPoint(x: snapper.thumbnails!.midX, y: snapper.thumbnails!.midY))
        try expectToStay(8, "The thumbnail closed under the mouse")
        Input.move(to: away)
        try expectToClose(since: Date(), "Mouse gone until closed")

        // A quick look counts too.
        _ = try capture()
        Input.pause(3)
        let passed = snapper.thumbnails!
        for step in 0...6 {
            Input.move(to: CGPoint(x: passed.minX - 30 + CGFloat(step) * passed.width / 6, y: passed.midY))
            Input.pause(0.02)
        }
        Input.move(to: away)
        try expectToClose(since: Date(), "Mouse passed by until closed")

        _ = try capture()
        Input.pause(0.5)
        let strip = snapper.thumbnails!
        Input.drag(from: CGPoint(x: strip.midX.rounded(), y: strip.midY.rounded()), to: away, hold: 8)
        try expect(snapper.thumbnails != nil, "The thumbnail closed while it was dragged")
        try expectToClose(since: Date(), "Drag over until closed")

        _ = try capture()
        guard let pid = snapper.process?.processIdentifier, let icon = Element(AXUIElementCreateApplication(pid)).menuBarIcon else {
            throw Failure("Snapper has no menu bar icon")
        }
        icon.click()
        _ = try snapper.wait(for: "Capture Window", role: kAXMenuItemRole)
        Input.move(to: away)
        try expectToStay(8, "The thumbnail closed while a menu was open")
        Input.press(kVK_Escape)
        try expectToClose(since: Date(), "Menu gone until closed")
        stage.note("Pointing, dragging and an open menu all kept it")

        // Without a file, History's copy decides.
        try expect(snapper.quit(), "Snapper didn't quit")
        CFPreferencesSetAppValue("saveToFile" as CFString, false as CFPropertyList, Snapper.bundleID as CFString)
        CFPreferencesAppSynchronize(Snapper.bundleID as CFString)
        try snapper.start()
        let originals = history.appendingPathComponent("originals")
        shown = try capture()
        try expectToClose(since: shown, "Kept in History until closed")
        let kept = files(in: originals)
        try expect(kept.count == 1, "History has \(kept.count) full-size copies, not 1")

        _ = try capture()
        var copies: Set<String> = []
        try waitFor("the copy in History") {
            copies = files(in: originals).subtracting(kept)
            return copies.count == 1
        }
        try FileManager.default.removeItem(at: originals.appendingPathComponent(copies.first!))
        try expectToStay(9, "The only copy of a capture was closed")
        stage.note("A capture that was nowhere else stayed")
    }
}
