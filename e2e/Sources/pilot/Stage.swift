import AppKit

struct Journey {
    let name: String
    let title: String
    /// Settings the journey starts from, on top of `Stage.settings`.
    var settings: [String: Any] = [:]
    let run: (Stage) throws -> Void
}

/// What one journey works with: a freshly reset Snapper, a folder for proof and
/// the pages it opened.
final class Stage {
    let snapper: Snapper
    let folder: URL
    let captures: URL
    private(set) var log: [String] = []
    private(set) var timings: [String: Double] = [:]
    private var pages: [Process] = []
    private var endings: [() -> Void] = []
    private let started = Date()

    init(snapper: Snapper, folder: URL) throws {
        self.snapper = snapper
        self.folder = folder
        captures = folder.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
    }

    /// The updater's question on the second launch would cover other journeys.
    var settings: [String: Any] {
        ["hasLaunchedBefore": true, "saveDirectory": captures.path, "SUEnableAutomaticChecks": false]
    }
    var scale: Int { Int(NSScreen.screens[0].backingScaleFactor) }

    func note(_ line: String) {
        let text = String(format: "%6.2f  %@", Date().timeIntervalSince(started), line)
        log.append(text)
        print("    " + text)
    }

    func time(_ name: String, _ seconds: Double) {
        timings[name] = seconds
        note(String(format: "%@: %.0f ms", name, seconds * 1000))
    }

    /// Records a number that isn't a time.
    func record(_ name: String, _ value: Double, unit: String) {
        timings["\(name) (\(unit))"] = value
        note(String(format: "%@: %.0f %@", name, value, unit))
    }

    /// Opens the test page, or a page of text, and waits until it is in front.
    func openPage(_ frame: CGRect, text: [String] = [], shadow: Bool = false, hidesMenuBar: Bool = false) throws {
        let page = Process()
        page.executableURL = Bundle.main.executableURL
        page.arguments = ["page", "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"] + text
        page.environment = ProcessInfo.processInfo.environment.merging(["PILOT_KEYS": keysFile.path]) { $1 }
        if shadow { page.environment?["PAGE_SHADOW"] = "1" }
        if hidesMenuBar { page.environment?["PAGE_HIDES_MENU_BAR"] = "1" }
        try page.run()
        pages.append(page)
        try waitFor("the test page to come to the front", timeout: 10) {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == page.processIdentifier
                || Self.frontmostPID() == page.processIdentifier
        }
        Input.pause(0.5)
    }

    /// NSWorkspace only refreshes with a run loop, so ask the window list too.
    private static func frontmostPID() -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return list?.first { $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowOwnerPID as String] as? pid_t
    }

    private var keysFile: URL { folder.appendingPathComponent("keys.txt") }

    /// The codes of the keys that reached the pages so far.
    var keysOnPage: [Int] {
        ((try? String(contentsOf: keysFile, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int($0) }
    }

    var savedFiles: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: captures, includingPropertiesForKeys: nil)) ?? [])
            // A save is written under another name first, "….png.sb-…".
            .filter { !$0.lastPathComponent.hasPrefix(".") && !$0.lastPathComponent.contains(".sb-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The next file Snapper saves, once it is completely written.
    func nextSavedFile(after earlier: [URL], timeout: Double = 10) throws -> URL {
        var file: URL?
        try waitFor("a saved capture", timeout: timeout) {
            file = self.savedFiles.first { !earlier.contains($0) && Pixels(file: $0) != nil }
            return file != nil
        }
        return file!
    }

    /// The picture in a file, which may only just have been written.
    func pixels(of file: URL) throws -> Pixels {
        var pixels: Pixels?
        try waitFor("“\(file.lastPathComponent)” to be a readable picture") {
            pixels = Pixels(file: file)
            return pixels != nil
        }
        return pixels!
    }

    /// Fails unless the image is exactly the page at `origin`.
    func expectPage(_ pixels: Pixels, at origin: CGPoint, size: CGSize, what: String) throws {
        let expected = CGSize(width: size.width * CGFloat(scale), height: size.height * CGFloat(scale))
        try expect(
            pixels.width == Int(expected.width) && pixels.height == Int(expected.height),
            "\(what) is \(pixels.width) × \(pixels.height) px, not \(Int(expected.width)) × \(Int(expected.height))"
        )
        let wrong = pixels.mismatches(origin: origin, scale: scale)
        guard wrong > 0 else { return note("\(what): all \(pixels.width * pixels.height) pixels match") }
        if let actual = pixels.findOrigin(near: origin, scale: scale), actual != origin {
            throw Failure("\(what) is shifted by \(actual.x - origin.x), \(actual.y - origin.y) pt")
        }
        throw Failure("\(what) has \(wrong) of \(pixels.width * pixels.height) pixels wrong")
    }

    /// Runs after the failure picture is taken, unlike a journey's `defer`.
    func whenDone(_ action: @escaping () -> Void) { endings.append(action) }

    func close() {
        endings.forEach { $0() }
        pages.forEach { $0.terminate() }
        snapper.kill()
    }
}
