import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: missed, reordered or misread lines, small text that is skipped,
    /// and text that gets lost in a large, mostly empty area.
    static let copyText = Journey(
        name: "copy-text", title: "Copy the text of a whole, mostly empty screen",
        settings: ["hotkeyBindings": copyTextShortcut]
    ) { stage in
        let lines = [
            "Meeting notes for Thursday",
            "Write to hello@example.com",
            "https://example.com/guide/start",
            "11\tSmall print can be read too",
            "The last line ends here",
        ]
        let expected = lines.map { String($0.split(separator: "\t").last!) }

        let display = CGMainDisplayID()
        let original = CGDisplayCopyDisplayMode(display)
        defer { _ = CGDisplaySetDisplayMode(display, original, nil) }
        try useLargestMode(of: display, stage)

        let screen = stage.screen
        try stage.snapper.start()
        try stage.openPage(screen, text: lines, hidesMenuBar: true)

        func copy(from start: CGPoint, to end: CGPoint, _ what: String) throws -> [String] {
            NSPasteboard.general.clearContents()
            let clipboard = NSPasteboard.general.changeCount
            let windows = stage.snapper.windows.count
            Input.press(kVK_ANSI_T, [.maskControl, .maskAlternate])
            try stage.waitForSelector()
            let released = Input.drag(from: start, to: end)
            try waitFor("text from \(what) on the clipboard", timeout: 30) {
                NSPasteboard.general.changeCount != clipboard && NSPasteboard.general.string(forType: .string) != nil
            }
            stage.time("Release to text from \(what)", Date().timeIntervalSince(released))
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            stage.note("From \(what): \(text.replacingOccurrences(of: "\n", with: " / "))")
            // Snapper is ready for the next capture once its notice shows.
            try waitFor("Snapper's notice that it copied") { stage.snapper.windows.count > windows }
            try waitFor("the notice to go") { stage.snapper.windows.count == windows }
            return text.components(separatedBy: "\n")
        }
        func check(_ copied: [String], _ what: String) throws {
            for (index, line) in expected.enumerated() {
                try expect(index < copied.count, "From \(what), line \(index + 1), “\(line)”, wasn't copied")
                try expect(copied[index] == line, "From \(what), line \(index + 1) was copied as “\(copied[index])”, not “\(line)”")
            }
            try expect(copied.count == expected.count, "From \(what), extra text was copied: \(copied.dropFirst(expected.count).joined(separator: " / "))")
        }

        // The same words from a small area say whether the size is to blame.
        let small = try copy(from: CGPoint(x: 8, y: 8), to: CGPoint(x: 408, y: 208), "a small area")
        let whole = try copy(from: CGPoint(x: 1, y: 1), to: CGPoint(x: screen.maxX - 2, y: screen.maxY - 2), "the whole screen")
        try check(small, "a small area")
        try check(whole, "the whole screen")
    }

    private static var copyTextShortcut: Any {
        let flags = CGEventFlags([.maskControl, .maskAlternate])
        let bindings: [Any] = ["ocrCapture", ["keyCode": kVK_ANSI_T, "modifierRawValue": flags.rawValue]]
        return (try? JSONSerialization.data(withJSONObject: bindings)) ?? Data()
    }

    private static func useLargestMode(of display: CGDirectDisplayID, _ stage: Stage) throws {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
        let sizes = Set(modes.map { "\($0.width)×\($0.height)@\($0.pixelWidth / max(1, $0.width))x" }).sorted()
        stage.note("Display modes: \(sizes.joined(separator: ", "))")
        guard let largest = modes.max(by: { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }),
              let current = CGDisplayCopyDisplayMode(display),
              largest.pixelWidth * largest.pixelHeight > current.pixelWidth * current.pixelHeight else { return }
        try expect(CGDisplaySetDisplayMode(display, largest, nil) == .success, "The display refused its largest mode")
        try waitFor("the display to change size") {
            CGDisplayCopyDisplayMode(display)?.pixelWidth == largest.pixelWidth && Int(stage.screen.width) == largest.width
        }
        stage.note("Using \(largest.width) × \(largest.height) pt, \(largest.pixelWidth) × \(largest.pixelHeight) px")
    }
}
