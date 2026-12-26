import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches setup that gets into a picture or stays hidden after one, shows
    /// the wrong shortcut, doesn't notice the first capture or loses it, hides
    /// a missing permission, or forgets its place.
    static let setupTryItNow = Journey(name: "setup-try-it-now", title: "Setup ends with a first capture") { stage in
        let snapper = stage.snapper
        let shortcut = CGEventFlags([.maskControl, .maskAlternate])
        let bindings: [Any] = ["captureArea", ["keyCode": kVK_ANSI_A, "modifierRawValue": shortcut.rawValue]]
        try snapper.reset(settings: [
            "saveDirectory": stage.captures.path,
            "hotkeyBindings": try JSONSerialization.data(withJSONObject: bindings),
        ])
        defer { try? Permission.allow(Permission.all, true) }
        if Permission.canChange { try Permission.allow([.screenRecording], false) }

        try snapper.start()
        try snapper.wait(for: Permission.canChange ? "Continue Anyway" : "Continue", role: kAXButtonRole).click()
        _ = try snapper.wait(for: "Your shortcuts")
        try snapper.wait(for: "Continue", role: kAXButtonRole).click()
        _ = try snapper.wait(for: "Try it now")
        let setup = try snapper.wait(for: "Welcome to Snapper", role: kAXWindowRole).frame

        // Known colours exactly where setup sits, so it shows in any picture
        // it gets into.
        let page = CGRect(
            x: setup.minX.rounded() - 30, y: setup.minY.rounded() - 30, width: setup.width.rounded() + 60, height: setup.height.rounded() + 60
        )
        let area = page.insetBy(dx: 21, dy: 23)
        // A relaunch can place it a point higher or lower.
        func setupIsOnScreen() -> Bool {
            snapper.windows.contains { $0.frame.insetBy(dx: -3, dy: -3).contains(setup) && setup.insetBy(dx: -3, dy: -3).contains($0.frame) }
        }
        func selectorIsOpen() -> Bool {
            snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
        }
        func waitForSelector() throws {
            try waitFor("the area selector") { selectorIsOpen() }
            try expect(!setupIsOnScreen(), "Setup covers what there is to capture")
            Input.pause(0.3)
        }
        func select() throws {
            Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
            try waitFor("the area selector to close") { !selectorIsOpen() }
            try waitFor("setup to come back") { setupIsOnScreen() }
        }
        func expectCapture(after earlier: [URL], _ what: String) throws {
            let file = try stage.nextSavedFile(after: earlier)
            let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
            try stage.expectPage(stage.pixels(of: file), at: origin, size: area.size, what: what)
        }

        if Permission.canChange {
            _ = try snapper.wait(for: "Screen Recording is off")
            Input.press(kVK_ANSI_A, shortcut)
            try waitForSelector()
            try select()
            Input.pause(1)
            try expect(snapper.find("Screen Recording Permission Required") == nil, "An alert repeats what setup already says")
            _ = try snapper.wait(for: "Allow Screen Recording", role: kAXButtonRole)
            _ = try snapper.wait(for: "Finish Setup", role: kAXButtonRole)
            try expect(stage.savedFiles.isEmpty, "Something was captured without permission")
            stage.note("Setup names the missing permission and offers to fix it")
        }
        try expect(snapper.quit(), "Snapper didn't quit")
        try stage.openPage(page)

        if Permission.canChange {
            // Setup is an ordinary window here, not one above other apps.
            try Permission.allow([.screenRecording], true)
            try Permission.allow([.accessibility], false)
            try snapper.start()
            _ = try snapper.wait(for: "Accessibility is off")
            try waitFor("setup to open in front of the page") {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
                let front = list?.first { $0[kCGWindowLayer as String] as? Int == 0 }
                return front?[kCGWindowOwnerPID as String] as? pid_t == snapper.process?.processIdentifier
            }
            let earlier = stage.savedFiles
            try snapper.wait(for: "Capture Area", role: kAXButtonRole).click()
            try waitForSelector()
            try select()
            _ = try snapper.wait(for: "Almost there", timeout: 10)
            _ = try snapper.wait(for: "Allow Accessibility", role: kAXButtonRole)
            try expectCapture(after: earlier, "The capture without Accessibility")
            try expect(snapper.quit(), "Snapper didn't quit")
            try Permission.allow([.accessibility], true)
        } else {
            stage.note("Missing permissions are NOT checked: they can only be taken away on GitHub's Macs")
        }

        try snapper.start()
        _ = try snapper.wait(for: "Press Control Option A")
        Input.pause(2)
        try expect(snapper.find("Check for updates automatically?") == nil, "The updater's question covers setup")
        stage.note("After a restart, setup is back at the last step with the person's own shortcut")

        Input.press(kVK_ANSI_A, shortcut)
        try waitForSelector()
        Input.press(kVK_Escape)
        try waitFor("setup to come back after Escape") { !selectorIsOpen() && setupIsOnScreen() }

        var earlier = stage.savedFiles
        Input.press(kVK_ANSI_A, shortcut)
        try waitForSelector()
        try select()
        _ = try snapper.wait(for: "You’re all set", timeout: 10)
        _ = try snapper.wait(for: "Your first capture", role: kAXImageRole)
        try waitFor("the thumbnail") { snapper.thumbnails != nil }
        try expectCapture(after: earlier, "The first capture")

        // By now setup is an ordinary window again. Bring it to the front.
        Input.pause(1.5)
        Input.click(CGPoint(x: setup.midX.rounded(), y: setup.minY.rounded() + 12))
        earlier = stage.savedFiles
        Input.press(kVK_ANSI_A, shortcut)
        try waitForSelector()
        try select()
        try expectCapture(after: earlier, "A capture after the first")

        let saved = stage.savedFiles
        try snapper.wait(for: "Finish Setup", role: kAXButtonRole).click()
        try waitFor("setup to close") { !setupIsOnScreen() }
        try expect(snapper.thumbnails != nil, "Finishing setup threw the capture away")
        try expect(stage.savedFiles == saved, "Finishing setup removed a saved capture")
        stage.note("Setup closed and the captures stayed")

        try snapper.reset(settings: [:])
        try snapper.start()
        try snapper.wait(for: "Skip Setup", role: kAXButtonRole).click()
        try waitFor("setup to close") { snapper.find("Welcome to Snapper", role: kAXWindowRole) == nil }
        stage.note("Setup can be skipped from its first step")
    }
}
