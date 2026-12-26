import AppKit

/// The copy of Snapper under test: starting it, reading its interface and
/// resetting what it stores.
final class Snapper {
    static let bundleID = "com.snapper.app"
    let url: URL
    var version: String {
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }

    init(url: URL) { self.url = url }

    var process: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first { !$0.isTerminated }
    }

    func start() throws {
        try Shell.run("/usr/bin/open", [url.path])
        try waitFor("Snapper to start", timeout: 20) { self.process?.isFinishedLaunching == true }
        // Its shortcut handler starts last.
        Input.pause(1)
    }

    /// Quits the way ⌘Q does, so Snapper can save. Returns false if it stayed open.
    @discardableResult
    func quit(timeout: Double = 5) -> Bool {
        guard let process else { return true }
        process.terminate()
        return (try? waitFor("Snapper to quit", timeout: timeout) { self.process == nil }) != nil
    }

    func kill() {
        process?.forceTerminate()
        _ = try? waitFor("Snapper to stop", timeout: 5) { self.process == nil }
    }

    /// Clears everything Snapper has stored for this account. The runner checks
    /// that this is a test account first.
    func reset(settings: [String: Any]) throws {
        kill()
        _ = try? Shell.run("/usr/bin/defaults", ["delete", Self.bundleID])
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Snapper")
        try? FileManager.default.removeItem(at: support)
        for (key, value) in settings {
            CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, Self.bundleID as CFString)
        }
        CFPreferencesAppSynchronize(Self.bundleID as CFString)
    }

    // MARK: Windows

    /// Snapper's windows on screen, front to back.
    var windows: [(name: String, frame: CGRect, layer: Int)] {
        guard let pid = process?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }.compactMap { info in
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (info[kCGWindowName as String] as? String ?? "", frame, info[kCGWindowLayer as String] as? Int ?? 0)
        }
    }

    /// The strip of thumbnails that appears after a capture.
    var thumbnails: CGRect? {
        windows.first { $0.frame.width == 240 && $0.layer == Int(CGWindowLevelForKey(.floatingWindow)) }?.frame
    }

    /// How many of its event taps every key press has to wait for.
    var keyboardTaps: Int {
        guard let pid = process?.processIdentifier else { return 0 }
        var count: UInt32 = 0
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: 256)
        guard CGGetEventTapList(UInt32(taps.count), &taps, &count) == .success else { return 0 }
        return taps.prefix(Int(count)).filter {
            $0.tappingProcess == pid && $0.enabled && $0.options == .defaultTap
                && $0.eventsOfInterest & (1 << CGEventType.keyDown.rawValue) != 0
        }.count
    }

    // MARK: Interface

    /// The first element, in any window or the menu bar, that matches.
    func find(_ label: String, role: String? = nil) -> Element? {
        find { (role == nil || $0.role == role) && [$0.title, $0.label, $0.value].contains(label) }
    }

    func find(where matches: (Element) -> Bool) -> Element? {
        guard let pid = process?.processIdentifier else { return nil }
        let app = Element(AXUIElementCreateApplication(pid))
        return app.first(where: matches) ?? app.menuBarIcon?.first(where: matches)
    }

    func wait(for label: String, role: String? = nil, timeout: Double = 5) throws -> Element {
        var found: Element?
        try waitFor("“\(label)” to appear", timeout: timeout) {
            found = self.find(label, role: role)
            return found != nil
        }
        return found!
    }

    /// Opens the menu bar icon's menu and clicks an item.
    func chooseFromMenu(_ item: String) throws {
        guard let pid = process?.processIdentifier,
              let icon = Element(AXUIElementCreateApplication(pid)).menuBarIcon else {
            throw Failure("Snapper has no menu bar icon")
        }
        icon.click()
        try wait(for: item, role: kAXMenuItemRole).click()
    }

    /// Everything a person could read or press, for the log of a failed run.
    var interface: String {
        guard let pid = process?.processIdentifier else { return "Snapper is not running" }
        return Element(AXUIElementCreateApplication(pid)).outline()
    }
}

/// Something in an app's interface, read through Accessibility.
struct Element {
    let ref: AXUIElement
    init(_ ref: AXUIElement) { self.ref = ref }

    private func read<T>(_ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    var role: String { read(kAXRoleAttribute) ?? "" }
    var subrole: String { read(kAXSubroleAttribute) ?? "" }
    var isEnabled: Bool { read(kAXEnabledAttribute) ?? false }
    var title: String { read(kAXTitleAttribute) ?? "" }
    var label: String { read(kAXDescriptionAttribute) ?? "" }
    var value: String { read(kAXValueAttribute) ?? "" }
    var children: [Element] { (read(kAXChildrenAttribute) as [AXUIElement]?)?.map(Element.init) ?? [] }

    var menuBarIcon: Element? {
        guard let bar: AXUIElement = read(kAXExtrasMenuBarAttribute) else { return nil }
        return Element(bar).children.first
    }

    var frame: CGRect {
        var position = CGPoint.zero, size = CGSize.zero
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(ref, kAXPositionAttribute as CFString, &value) == .success {
            AXValueGetValue(value as! AXValue, .cgPoint, &position)
        }
        if AXUIElementCopyAttributeValue(ref, kAXSizeAttribute as CFString, &value) == .success {
            AXValueGetValue(value as! AXValue, .cgSize, &size)
        }
        return CGRect(origin: position, size: size)
    }

    /// Clicks its middle with the real mouse.
    func click() { Input.click(CGPoint(x: frame.midX.rounded(), y: frame.midY.rounded())) }

    func first(depth: Int = 25, where matches: (Element) -> Bool) -> Element? {
        if matches(self) { return self }
        guard depth > 0 else { return nil }
        for child in children {
            if let found = child.first(depth: depth - 1, where: matches) { return found }
        }
        return nil
    }

    func outline(depth: Int = 0) -> String {
        guard depth < 25 else { return "" }
        let words = [title, label, value].filter { !$0.isEmpty }.joined(separator: " | ")
        return String(repeating: "  ", count: depth) + "\(role) \(words) \(frame)\n"
            + children.map { $0.outline(depth: depth + 1) }.joined()
    }
}
