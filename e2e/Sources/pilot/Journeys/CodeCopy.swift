import AppKit
import Carbon.HIToolbox

extension Journey {
    static let codeCopy = Journey(name: "code-copy", title: "Copy text reads QR and bar codes, and never opens a link") { stage in
        let link = "https://menu.example.com/table?number=7"
        try stage.snapper.start()

        try stage.copyText(from: ["qr:\(link)", "Scan for the menu"], expecting: { $0 == link }, what: "a QR code with a caption")
        try stage.copyText(from: ["bar:SNAP-12345", "SNAP-12345"], expecting: { $0 == "SNAP-12345" }, what: "a bar code")

        let text = (1...10).map { "Line \($0) of a long page that happens to have a code on it" }
        try stage.copyText(
            from: text + ["qr:\(link)"],
            expecting: { $0.contains("Line 1 of a long page") && $0.contains("Line 10 of") && !$0.contains(link) },
            what: "a page of text with a code on it"
        )
        try stage.copyText(from: ["Only words here"], expecting: { $0 == "Only words here" }, what: "text without a code")
    }
}

private extension Stage {
    /// Shows `lines`, runs Copy text over all of them and checks the clipboard.
    func copyText(from lines: [String], expecting isRight: (String) -> Bool, what: String) throws {
        let page = Self.page
        try openPage(page, text: lines)
        let front = frontApp
        NSPasteboard.general.clearContents()
        let clipboard = NSPasteboard.general.changeCount

        let windows = snapper.windows.count
        Input.press(kVK_ANSI_5, [.maskCommand, .maskShift])
        try waitFor("the palette") { self.snapper.windows.count > windows }
        Input.press(kVK_ANSI_5)
        Input.press(kVK_Return)
        try waitFor("the area selector") { self.selectorIsOpen }
        Input.pause(0.3)
        Input.drag(from: CGPoint(x: page.minX + 4, y: page.minY + 4), to: CGPoint(x: page.maxX - 60, y: page.maxY - 4))

        // The first recognition after a start loads its models.
        try waitFor("something to be copied", timeout: 30) { NSPasteboard.general.changeCount != clipboard }
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        try expect(isRight(copied), "From \(what), Snapper copied “\(copied)”")
        note("From \(what): “\(copied.prefix(60))”")

        // By the time the status message has gone, a browser would have opened.
        try waitFor("the status message") { self.statusMessageIsShown }
        try waitFor("the status message to go") { !self.statusMessageIsShown }
        try expect(frontApp == front, "Another app came to the front after copying")
    }

    var statusMessageIsShown: Bool {
        snapper.windows.contains { $0.layer == Int(CGWindowLevelForKey(.statusWindow)) && $0.frame.height == 58 }
    }

    /// The owner of the frontmost normal window.
    var frontApp: pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return list?.first { $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowOwnerPID as String] as? pid_t
    }
}
