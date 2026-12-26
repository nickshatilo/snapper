import AppKit
import Carbon.HIToolbox

extension Journey {
    static let shortcuts = Journey(name: "shortcuts", title: "Shortcuts reach Snapper once, and nothing else is disturbed") { stage in
        let snapper = stage.snapper
        let screen = NSScreen.screens[0].frame
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        func desktopFiles() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: desktop.path)) ?? [])
        }
        func selectorIsOpen() -> Bool { snapper.windows.contains { $0.frame.width >= screen.width && $0.layer > 1000 } }
        func systemScreenshotIsOpen() -> Bool {
            NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.screencaptureui" }
                || (try? Shell.run("/usr/bin/pgrep", ["-x", "screencaptureui"])) != nil
        }

        try snapper.start()
        try stage.openPage(CGRect(x: 100, y: 100, width: 800, height: 560))
        let filesBefore = desktopFiles()

        // macOS uses the same keys for its own screenshots.
        Input.press(kVK_ANSI_3, [.maskCommand, .maskShift])
        _ = try stage.nextSavedFile(after: [])
        Input.pause(2)
        try expect(stage.savedFiles.count == 1, "⌘⇧3 made \(stage.savedFiles.count) captures")
        try expect(desktopFiles() == filesBefore, "macOS took its own screenshot: \(desktopFiles().subtracting(filesBefore))")
        stage.note("⌘⇧3 made one capture and macOS made none")

        let windowsBefore = snapper.windows.count
        Input.hold(kVK_ANSI_5, [.maskCommand, .maskShift], seconds: 2)
        try expect(snapper.windows.count == windowsBefore + 1, "Holding ⌘⇧5 left \(snapper.windows.count - windowsBefore) new windows, not the one palette")
        try expect(!systemScreenshotIsOpen(), "⌘⇧5 also opened macOS's screenshot tools")
        stage.note("Holding ⌘⇧5 opened one palette")
        Input.press(kVK_Escape)
        try waitFor("the palette to close") { snapper.windows.count == windowsBefore }

        // One more modifier makes it macOS's shortcut, which must still work.
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift, .maskControl])
        Input.pause(1)
        try expect(!selectorIsOpen(), "⌃⌘⇧4 opened Snapper's selector")
        Input.press(kVK_Escape)
        stage.note("⌃⌘⇧4 was left to macOS")

        // With no shortcut that macOS also uses, nothing of Snapper's should
        // sit between the keyboard and other apps.
        try expect(snapper.quit(), "Snapper didn't quit")
        let flags = CGEventFlags([.maskControl, .maskAlternate])
        let bindings: [Any] = ["captureArea", ["keyCode": kVK_ANSI_A, "modifierRawValue": flags.rawValue]]
        CFPreferencesSetAppValue(
            "hotkeyBindings" as CFString,
            try JSONSerialization.data(withJSONObject: bindings) as CFData, Snapper.bundleID as CFString
        )
        CFPreferencesAppSynchronize(Snapper.bundleID as CFString)
        try snapper.start()
        try expect(snapper.keyboardTaps == 0, "Snapper still inspects every key press")
        Input.press(kVK_ANSI_A, flags)
        try waitFor("the area selector from ⌃⌥A") { selectorIsOpen() }
        stage.note("⌃⌥A works without Snapper seeing other keys")
        Input.press(kVK_Escape)
        try waitFor("the area selector to close") { !selectorIsOpen() }
    }
}
