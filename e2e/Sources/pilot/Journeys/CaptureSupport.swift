import AppKit

/// Steps the capture journeys share.
extension Stage {
    /// The main display. Asked for each time: a journey can change its size.
    var screen: CGRect { CGDisplayBounds(CGMainDisplayID()) }

    /// The part between the menu bar and the Dock, counting down from the top.
    var visibleScreen: CGRect {
        let visible = NSScreen.screens[0].visibleFrame
        return CGRect(x: visible.minX, y: screen.height - visible.maxY, width: visible.width, height: visible.height)
    }

    /// Waits until Snapper covers the screen to let a person choose, and has
    /// the keyboard and mouse.
    func waitForSelector() throws {
        try waitFor("Snapper's selector to cover the screen") {
            self.snapper.windows.contains { $0.layer > 1000 && $0.frame.width >= self.screen.width }
        }
        try waitFor("Snapper to come to the front") { self.snapper.isInFront }
    }

    func waitForSelectorToClose() throws {
        try waitFor("Snapper's selector to close") { !self.snapper.windows.contains { $0.layer > 1000 } }
    }

    /// Starts Snapper again with one setting changed.
    func restartSnapper(_ key: String, _ value: Any) throws {
        try expect(snapper.quit(), "Snapper didn't quit")
        CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, Snapper.bundleID as CFString)
        CFPreferencesAppSynchronize(Snapper.bundleID as CFString)
        try snapper.start()
    }
}

extension Snapper {
    var isInFront: Bool {
        guard let pid = process?.processIdentifier else { return false }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, &value)
        return value as? Bool == true
    }

    /// The words of a warning that is on screen.
    var alert: String? {
        guard windows.contains(where: { $0.layer == Int(CGWindowLevelForKey(.modalPanelWindow)) }),
              let pid = process?.processIdentifier else { return nil }
        var words: [String] = []
        _ = Element(AXUIElementCreateApplication(pid)).first { element in
            if element.role == kAXStaticTextRole, !element.value.isEmpty { words.append(element.value) }
            return false
        }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}
