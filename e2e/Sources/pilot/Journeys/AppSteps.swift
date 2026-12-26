import AppKit
import Carbon.HIToolbox

/// Steps the App… journeys share.
extension Stage {
    /// Presses the area shortcut and drags. Returns when the button was released.
    @discardableResult
    func captureArea(_ area: CGRect) throws -> Date {
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitFor("the area selector") {
            self.snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
        }
        return Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
    }

    /// Opens History from the menu, or brings its window back to the front.
    func openHistory() throws {
        try snapper.chooseFromMenu("History")
        let history = try snapper.wait(for: "Capture History", role: kAXWindowRole)
        // Behind another window it can be found, but not clicked.
        try waitFor("History to come to the front") {
            self.snapper.windows.first { $0.layer == 0 }?.frame == history.frame
        }
    }

    /// Searches History and waits for that many captures. `count` has to differ
    /// from what is listed before, or an unfinished search would pass.
    func searchHistory(_ text: String, finds count: Int) throws {
        Input.press(kVK_ANSI_F, .maskCommand)
        Input.press(kVK_ANSI_A, .maskCommand)
        Input.type(text)
        _ = try snapper.wait(for: text, role: kAXTextFieldRole)
        try expectHistory(count, "for “\(text)”")
    }

    func expectHistory(_ count: Int, _ why: String) throws {
        let status = count == 1 ? "1 capture" : "\(count) captures"
        try waitFor("History to list \(status) \(why)") { self.snapper.find(status, role: kAXStaticTextRole) != nil }
        note("History lists \(status) \(why)")
    }

    /// Opens the first capture History lists, the newest, in the editor and
    /// copies it there: what comes out is what a person gets back.
    func reopenNewestCapture() throws -> Pixels {
        try snapper.wait(for: "Capture actions").click()
        let open = try snapper.wait(for: "Open in Editor", role: kAXMenuItemRole)
        // History looks for the file in the background, so allow it a moment.
        guard (try? waitFor("the picture", timeout: 2) { open.isEnabled }) != nil else {
            throw Failure("History has no full-size picture of the capture: “Open in Editor” is disabled")
        }
        open.click()
        return try copyFromEditor()
    }

    /// Waits for the editor and copies its picture with the button there.
    func copyFromEditor() throws -> Pixels {
        _ = try snapper.wait(for: "Annotation Editor", role: kAXWindowRole)
        let clipboard = NSPasteboard.general.changeCount
        try snapper.wait(for: "Copy image", role: kAXButtonRole).click()
        // Copying empties the clipboard first, which already counts as a change.
        var copied: Pixels?
        try waitFor("the editor to copy the picture") {
            guard NSPasteboard.general.changeCount != clipboard, let data = NSPasteboard.general.data(forType: .png),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
            copied = CGImageSourceCreateImageAtIndex(source, 0, nil).flatMap(Pixels.init)
            return copied != nil
        }
        return copied!
    }
}

extension Snapper {
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Snapper")

    /// Changes settings while Snapper isn't running.
    func change(_ settings: [String: Any]) {
        for (key, value) in settings {
            CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, Self.bundleID as CFString)
        }
        CFPreferencesAppSynchronize(Self.bundleID as CFString)
    }

    /// Waits for an alert that can be answered: one still fading in ignores
    /// the mouse.
    func waitForAlert(_ message: String, timeout: Double = 5) throws {
        _ = try wait(for: message, timeout: timeout)
        var frame: CGRect?, since = Date()
        try waitFor("“\(message)” to be ready") {
            var active: CFTypeRef?
            if let pid = self.process?.processIdentifier {
                AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, &active)
            }
            let now = self.windows.first { $0.layer == Int(CGWindowLevelForKey(.modalPanelWindow)) }?.frame
            if now == nil || now != frame || active as? Bool != true { (frame, since) = (now, Date()) }
            return Date().timeIntervalSince(since) > 0.3
        }
    }

    /// The pictures History keeps itself, such as "originals/<id>.png".
    var historyPictures: Set<String> {
        let history = Self.support.appendingPathComponent("History")
        return Set(["originals", "thumbnails"].flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: history.appendingPathComponent(folder).path)) ?? [])
                .filter { $0.hasSuffix(".png") }.map { "\(folder)/\($0)" }
        })
    }

    /// How many captures History holds, or how many it has read `text` in.
    /// Asks its store, because nothing on screen says that reading is done.
    func capturesInHistory(reading text: String? = nil) -> Int? {
        let store = Self.support.appendingPathComponent("History/History.store").path
        let query = "SELECT count(*) FROM ZCAPTURERECORD" + (text.map { " WHERE ZOCRTEXT LIKE '%\($0)%'" } ?? "")
        let count = try? Shell.run("/usr/bin/sqlite3", ["-readonly", store, query])
        return count.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// What Activity Monitor shows as its memory, in MB.
    var memory: Double {
        guard let pid = process?.processIdentifier else { return 0 }
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0
    }
}

/// Memory the whole Mac uses, in MB. Screen pictures come from a macOS service
/// and may be counted there instead of in the app that holds on to them.
func memoryOfThisMac() -> Double {
    var pages = vm_statistics64()
    var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &pages) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
    }
    guard result == KERN_SUCCESS else { return 0 }
    let used = Double(pages.internal_page_count) - Double(pages.purgeable_count)
        + Double(pages.wire_count) + Double(pages.compressor_page_count)
    return used * Double(vm_kernel_page_size) / 1_048_576
}
