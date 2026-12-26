import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: a thumbnail the keyboard can't reach, one that closes or hides
    /// its buttons under it, buttons that don't work from it, and a thumbnail
    /// that keeps the keyboard, or stays for good, after Escape.
    static let overlayKeyboard = Journey(
        name: "overlay-keyboard", title: "Reach a thumbnail and its buttons with the keyboard",
        settings: ["thumbnailAutoCloseSeconds": 5, "SUEnableAutomaticChecks": false]
    ) { stage in
        let snapper = stage.snapper
        func copyButton() -> Element? { snapper.find("Copy", role: kAXButtonRole) }
        func capture() throws {
            let earlier = stage.savedFiles
            Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
            try waitFor("the area selector") {
                snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
            }
            Input.pause(0.3)
            Input.drag(from: CGPoint(x: 160, y: 160), to: CGPoint(x: 560, y: 460))
            _ = try stage.nextSavedFile(after: earlier)
            try waitFor("the thumbnail") { snapper.thumbnails != nil }
        }
        func goToThumbnail() throws {
            try snapper.chooseFromMenu("Go to Thumbnail")
            // Only the keyboard may show the buttons.
            Input.move(to: CGPoint(x: 300, y: 300))
            try waitFor("the keyboard to show the buttons") { copyButton() != nil }
        }

        try snapper.start()
        try stage.openPage(CGRect(x: 100, y: 100, width: 600, height: 500))
        try capture()
        try expect(copyButton() == nil, "The thumbnail took the keyboard by itself")
        try goToThumbnail()
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            try expect(copyButton() != nil, "The thumbnail closed under the keyboard")
            Input.pause(0.1)
        }
        stage.note("It stayed, with its buttons, while the keyboard was on it")

        Input.press(kVK_Escape)
        let left = Date()
        try waitFor("Escape to give the keyboard back") { copyButton() == nil }
        try expect(snapper.thumbnails != nil, "Escape closed the thumbnail")
        try waitFor("the thumbnail to close", timeout: 12) { snapper.thumbnails == nil }
        try expect(Date().timeIntervalSince(left) > 4, "It closed as soon as the keyboard left")
        stage.note("Escape gave the keyboard back, and the thumbnail closed later")

        try capture()
        Input.pause(0.5)
        try goToThumbnail()
        Input.press(kVK_Return)
        _ = try snapper.wait(for: "Annotation Editor", role: kAXWindowRole)
        stage.note("Return opened the editor")

        // “Keyboard navigation” in System Settings, which Tab needs to stop at
        // buttons. macOS reads it for all apps only, when an app starts.
        try expect(snapper.quit(), "Snapper didn't quit")
        let before = CFPreferencesCopyValue(navigation, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        setNavigation(2 as CFNumber)
        defer { setNavigation(before) }
        try snapper.start()
        try capture()
        Input.pause(0.5)
        try goToThumbnail()
        let clipboard = NSPasteboard.general.changeCount
        // Space does nothing until Tab has reached Copy, the first button.
        for _ in 0..<3 where NSPasteboard.general.changeCount == clipboard {
            Input.press(kVK_Tab)
            Input.pause(0.3)
            Input.press(kVK_Space)
            Input.pause(0.5)
        }
        try expect(NSPasteboard.general.changeCount != clipboard, "Tab and Space didn't reach Copy")
        stage.note("Tab and Space pressed Copy")
    }

    private static let navigation = "AppleKeyboardUIMode" as CFString

    private static func setNavigation(_ value: CFPropertyList?) {
        CFPreferencesSetValue(navigation, value, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}
