import AppKit

extension Journey {
    static let desktopIcons = Journey(name: "desktop-icons", title: "Hide and show desktop icons without restarting Finder") { stage in
        // A file whose icon is one bright colour, so a picture of the screen
        // says whether icons are really hidden, whatever the settings claim.
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Snapper test file.txt")
        try "test".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let icon = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { bounds in
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
            bounds.fill()
            return true
        }
        try expect(NSWorkspace.shared.setIcon(icon, forFile: file.path), "Couldn't set the test file's icon")

        func iconPixels() throws -> Int {
            let picture = stage.folder.appendingPathComponent("desktop.png")
            try Shell.run("/usr/sbin/screencapture", ["-x", picture.path])
            guard let pixels = Pixels(file: picture) else { throw Failure("Couldn't read the screen") }
            var count = 0
            for y in stride(from: 0, to: pixels.height, by: 2) {
                for x in stride(from: 0, to: pixels.width, by: 2) {
                    let pixel = pixels.rgba(x: x, y: y)
                    // A half faded icon is still showing.
                    if pixel.r > 60, pixel.g < 40, pixel.b > 60 { count += 1 }
                }
            }
            return count
        }
        // Each change is timed under its own name, because macOS can take
        // much longer over the first one.
        var changes = 0
        func waitForIcon(_ visible: Bool) throws {
            let start = Date()
            changes += 1
            while Date().timeIntervalSince(start) < 25 {
                if (try iconPixels() > 100) == visible {
                    return stage.time("\(changes). Icons \(visible ? "shown" : "hidden")", Date().timeIntervalSince(start))
                }
            }
            throw Failure("Desktop icons are still \(visible ? "hidden" : "showing") 25 s after change \(changes)")
        }
        func finder() -> String {
            (try? Shell.run("/usr/bin/pgrep", ["-x", "Finder"]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? "none"
        }
        func toggle() throws { try stage.snapper.chooseFromMenu("Toggle Desktop Icons") }

        try stage.snapper.start()
        try waitForIcon(true)
        let before = finder()

        try toggle()
        try waitForIcon(false)
        try expect(finder() == before, "Finder restarted while hiding icons")

        for _ in 0..<2 {
            try toggle()
            try waitForIcon(true)
            try toggle()
            try waitForIcon(false)
        }

        // Hidden icons are the system's state, not Snapper's: they stay hidden
        // when it quits, and the next toggle still brings them back.
        try expect(stage.snapper.quit(), "Snapper didn't quit")
        try waitForIcon(false)
        try stage.snapper.start()
        try toggle()
        try waitForIcon(true)
        try expect(finder() == before, "Finder restarted while showing icons")

        // Icons hidden by Snapper 2.0, which turned off Finder's own switch.
        try Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", "false"])
        try Shell.run("/usr/bin/killall", ["Finder"])
        try waitForIcon(false)
        try waitFor("Finder to come back", timeout: 10) { finder() != "none" }
        try toggle()
        try waitForIcon(true)
        let after = finder()
        try toggle()
        try waitForIcon(false)
        try toggle()
        try waitForIcon(true)
        try expect(finder() == after, "Finder restarted again after the old setting was cleared")
    }
}
