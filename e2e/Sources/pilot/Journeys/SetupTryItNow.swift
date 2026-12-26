import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches setup that shows the wrong shortcut, doesn't notice the first
    /// capture or loses it, hides a missing permission, or forgets its place.
    static let setupTryItNow = Journey(name: "setup-try-it-now", title: "Setup ends with a first capture") { stage in
        let snapper = stage.snapper
        let shortcut = CGEventFlags([.maskControl, .maskAlternate])
        let bindings: [Any] = ["captureArea", ["keyCode": kVK_ANSI_A, "modifierRawValue": shortcut.rawValue]]
        try snapper.reset(settings: [
            "saveDirectory": stage.captures.path,
            "hotkeyBindings": try JSONSerialization.data(withJSONObject: bindings),
        ])
        func capture(_ area: CGRect) throws {
            func selectorIsOpen() -> Bool {
                snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
            }
            Input.press(kVK_ANSI_A, shortcut)
            try waitFor("the area selector") { selectorIsOpen() }
            Input.pause(0.3)
            Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
            try waitFor("the area selector to close") { !selectorIsOpen() }
        }

        let canDeny = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
        if canDeny { try allowScreenRecording(false) }
        defer { if canDeny { try? allowScreenRecording(true) } }

        try snapper.start()
        try snapper.wait(for: canDeny ? "Continue Anyway" : "Continue", role: kAXButtonRole).click()
        _ = try snapper.wait(for: "Your shortcuts")
        try snapper.wait(for: "Continue", role: kAXButtonRole).click()
        _ = try snapper.wait(for: "Try it now")
        let setup = try snapper.wait(for: "Welcome to Snapper", role: kAXWindowRole).frame
        // Beside setup, and clear of its shadow.
        let page = CGRect(x: 0, y: 120, width: min(600, setup.minX.rounded(.down) - 10), height: 300)
        let area = CGRect(x: 21, y: 143, width: page.width - 107, height: 211)

        if canDeny {
            _ = try snapper.wait(for: "Screen Recording is off")
            try capture(area)
            Input.pause(1)
            try expect(snapper.find("Screen Recording Permission Required") == nil, "An alert repeats what setup already says")
            _ = try snapper.wait(for: "Allow Screen Recording", role: kAXButtonRole)
            _ = try snapper.wait(for: "Finish Setup", role: kAXButtonRole)
            try expect(stage.savedFiles.isEmpty, "Something was captured without permission")
            stage.note("Setup names the missing permission and offers to fix it")
            try expect(snapper.quit(), "Snapper didn't quit")
            try allowScreenRecording(true)
        } else {
            stage.note("A missing permission is NOT checked: it can only be taken away on GitHub's Macs")
            try expect(snapper.quit(), "Snapper didn't quit")
        }

        try snapper.start()
        _ = try snapper.wait(for: "Press Control Option A")
        stage.note("After a restart, setup is back at the last step with the person's own shortcut")

        try stage.openPage(page)
        try capture(area)
        _ = try snapper.wait(for: "You’re all set", timeout: 10)
        _ = try snapper.wait(for: "Your first capture", role: kAXImageRole)
        try waitFor("the thumbnail") { snapper.thumbnails != nil }
        let file = try stage.nextSavedFile(after: [])
        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        try stage.expectPage(Pixels(file: file)!, at: origin, size: area.size, what: "The first capture")

        try snapper.wait(for: "Finish Setup", role: kAXButtonRole).click()
        try waitFor("setup to close") { snapper.find("Welcome to Snapper", role: kAXWindowRole) == nil }
        try expect(snapper.thumbnails != nil, "Finishing setup threw the capture away")
        try expect(stage.savedFiles == [file], "Finishing setup removed the saved capture")
        stage.note("Setup closed and the capture stayed")

        try snapper.reset(settings: [:])
        try snapper.start()
        try snapper.wait(for: "Skip Setup", role: kAXButtonRole).click()
        try waitFor("setup to close") { snapper.find("Welcome to Snapper", role: kAXWindowRole) == nil }
        stage.note("Setup can be skipped from its first step")
    }

    /// Changes what System Settings would. Snapper mustn't be running.
    private static func allowScreenRecording(_ allowed: Bool) throws {
        try Shell.run("/usr/bin/sudo", [
            "-n", "/usr/bin/sqlite3", "/Library/Application Support/com.apple.TCC/TCC.db",
            "UPDATE access SET auth_value = \(allowed ? 2 : 0) WHERE client = '\(Snapper.bundleID)' AND service = 'kTCCServiceScreenCapture'",
        ])
        _ = try? Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/killall", "tccd"])
    }
}
