import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: a thumbnail that closes, or hides its buttons, under the
    /// keyboard, and one that stays once the keyboard is somewhere else.
    static let overlayKeyboard = Journey(
        name: "overlay-keyboard", title: "A thumbnail stays while the keyboard is on it",
        // As “Keyboard navigation” in System Settings does.
        settings: ["thumbnailAutoCloseSeconds": 5, "AppleKeyboardUIMode": 2, "SUEnableAutomaticChecks": false]
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 100, y: 100, width: 600, height: 500)
        func copyButton() -> Element? { snapper.find("Copy", role: kAXButtonRole) }

        try snapper.start()
        try stage.openPage(page)
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitFor("the area selector") {
            snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
        }
        Input.pause(0.3)
        Input.drag(from: CGPoint(x: 160, y: 160), to: CGPoint(x: 560, y: 460))
        try waitFor("the thumbnail", timeout: 10) { snapper.thumbnails != nil }
        Input.pause(0.5)

        // A click gives the thumbnails the keyboard.
        Input.move(to: CGPoint(x: snapper.thumbnails!.midX, y: snapper.thumbnails!.midY))
        try snapper.wait(for: "Copy", role: kAXButtonRole).click()
        Input.move(to: CGPoint(x: 300, y: 300))
        Input.pause(0.5)
        if copyButton() == nil { Input.press(kVK_Tab) }
        try waitFor("the keyboard to show the buttons") { copyButton() != nil }
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            try expect(copyButton() != nil, "The thumbnail closed under the keyboard")
            Input.pause(0.1)
        }
        stage.note("It stayed, with its buttons, while the keyboard was on it")

        Input.click(CGPoint(x: page.midX, y: page.midY))
        let left = Date()
        try waitFor("the thumbnail to close", timeout: 12) { snapper.thumbnails == nil }
        try expect(Date().timeIntervalSince(left) > 4, "It closed as soon as the keyboard left")
    }
}
