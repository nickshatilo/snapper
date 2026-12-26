import AppKit
import Carbon.HIToolbox
import CryptoKit

extension Journey {
    private static let settings: [String: Any] = [
        "filenamePattern": "Kept {date} {time}", "imageFormat": "tiff",
    ]

    /// Catches an update that forgets settings, History or shortcuts, or whose
    /// signature makes macOS take the permissions away.
    static let update = Journey(
        name: "update", title: "Replace the released Snapper with this one and carry on", settings: settings
    ) { stage in
        let app = stage.snapper, build = try setAside(app)
        defer { try? install(build.url, as: app) }
        let old = try Release.previous.download()
        let released = try signingRequirement(of: old)
        try install(old, as: app)
        try tiePermissions(to: released)
        defer { try? tiePermissions(to: nil) }
        let before = try useReleased(stage)

        try expect(app.quit(), "Snapper \(app.version) didn't quit")
        if !isSignedForRelease(build, stage) { try tiePermissions(to: nil) }
        try install(build.url, as: app)
        try app.start()
        try expectEverything(from: before, and: build, stage)
    }

    /// Catches a build that the released Snapper can't install through its own
    /// updater. The updater only trusts feeds signed with the release key, so
    /// this uses a copy of the released app that trusts a key made here and
    /// thrown away. The copy never leaves this Mac, and the build it installs
    /// is the unchanged one under test.
    static let updateInApp = Journey(
        name: "update-in-app", title: "Update the released Snapper from its menu and carry on", settings: settings
    ) { stage in
        let app = stage.snapper, build = try setAside(app)
        defer { try? install(build.url, as: app) }
        let key = Curve25519.Signing.PrivateKey()
        let port = 18_765
        let old = try Release.previous.download()
        let released = try signingRequirement(of: old)
        let copy = old.deletingLastPathComponent().appendingPathComponent("copy/Snapper.app")
        try Shell.run("/usr/bin/ditto", [old.path, copy.path])
        try trust(key.publicKey, feed: "http://127.0.0.1:\(port)/appcast.xml", in: copy)
        let feed = old.deletingLastPathComponent().appendingPathComponent("feed")
        try publish(build, in: feed, port: port, key: key)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", "\(port)", "--bind", "127.0.0.1", "--directory", feed.path]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }
        try waitFor("the local feed", timeout: 15) {
            (try? Shell.run("/usr/bin/curl", ["-fs", "-o", "/dev/null", "http://127.0.0.1:\(port)/appcast.xml"])) != nil
        }

        // The real released app does everything but the update itself.
        try install(old, as: app)
        try tiePermissions(to: released)
        defer { try? tiePermissions(to: nil) }
        let before = try useReleased(stage)
        try expect(app.quit(), "Snapper \(app.version) didn't quit")
        try tiePermissions(to: nil)
        try install(copy, as: app)
        try app.start()
        let process = app.process?.processIdentifier
        try app.chooseFromMenu("Check for Updates...")
        try app.wait(for: "Install Update", role: kAXButtonRole, timeout: 20).click()
        let relaunch = try app.wait(for: "Install and Relaunch", role: kAXButtonRole, timeout: 60)
        // The copy has a signature of its own. The update has to live up to
        // what macOS knows about the real released app.
        try tiePermissions(to: isSignedForRelease(build, stage) ? released : nil)
        let relaunching = Date()
        relaunch.click()
        try waitFor("the updated Snapper to start", timeout: 60) {
            guard let now = app.process else { return false }
            return now.processIdentifier != process && now.isFinishedLaunching
        }
        stage.time("Install and relaunch", Date().timeIntervalSince(relaunching))
        Input.pause(1) // As in `start`: its shortcut handler starts last.
        try expect(app.process?.bundleURL?.standardizedFileURL == app.url.standardizedFileURL, "Another copy of Snapper started")
        try expectEverything(from: before, and: build, stage)
    }

    // MARK: Before and after

    private static let page = CGRect(x: 100, y: 100, width: 500, height: 360)
    private static let area = CGRect(x: 131, y: 143, width: 397, height: 251)
    private static let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)

    /// Uses the released app for a while. Returns the capture to reopen later.
    private static func useReleased(_ stage: Stage) throws -> URL {
        let app = stage.snapper
        // A shortcut of one's own, next to the usual one for areas.
        let own = CGEventFlags([.maskControl, .maskAlternate]).rawValue
        let usual = CGEventFlags([.maskCommand, .maskShift]).rawValue
        let bindings: [Any] = [
            "captureArea", ["keyCode": kVK_ANSI_4, "modifierRawValue": usual],
            "allInOneHUD", ["keyCode": kVK_ANSI_F, "modifierRawValue": own],
        ]
        app.change(["hotkeyBindings": try JSONSerialization.data(withJSONObject: bindings)])
        try app.start()
        stage.note("Started the released Snapper \(app.version)")
        let words = CGRect(x: 100, y: 480, width: 500, height: 120)
        try stage.openPage(words, text: ["Quarterly walrus report", "Total 4821"])
        try stage.openPage(page)
        try stage.captureArea(words)
        let text = try stage.nextSavedFile(after: [])
        try waitFor("History to read the text", timeout: 90) { app.capturesInHistory(reading: "walrus") == 1 }
        try allowIfAsked(stage)
        try stage.captureArea(area)
        let picture = try stage.nextSavedFile(after: [text])
        try stage.expectPage(stage.pixels(of: picture), at: origin, size: area.size, what: "The released Snapper's capture")
        try waitFor("History to hold both captures") { app.capturesInHistory() == 2 }
        return picture
    }

    private static func expectEverything(from picture: URL, and build: Snapper, _ stage: Stage) throws {
        let app = stage.snapper
        try expect(app.version == build.version, "Snapper is \(app.version) after the update, not \(build.version)")
        try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.url.path])
        let expected = try codeHash(build.url.path)
        try expect(codeHash(app.url.path) == expected, "The installed app isn't the build under test")
        guard let running = app.process?.processIdentifier, try codeHash("+\(running)") == expected else {
            throw Failure("The build under test is installed, but another one is running")
        }
        stage.note("Snapper \(app.version) is installed unchanged, and running")

        // A capture needs both permissions, and shows the settings in its file.
        let earlier = stage.savedFiles
        let file: URL
        do {
            try stage.captureArea(area)
            file = try stage.nextSavedFile(after: earlier)
        } catch {
            throw Failure("Captures stopped working after the update, as they do without permissions: \(error)")
        }
        try expect(
            file.lastPathComponent.hasPrefix("Kept ") && file.pathExtension == "tiff",
            "The update forgot the file name or format: \(file.lastPathComponent)"
        )
        try stage.expectPage(stage.pixels(of: file), at: origin, size: area.size, what: "A capture after the update")
        try waitFor("the thumbnail") { app.thumbnails != nil }
        let windows = app.windows.count
        Input.press(kVK_ANSI_F, [.maskControl, .maskAlternate])
        guard (try? waitFor("the palette") { app.windows.count > windows }) != nil else {
            throw Failure("The update forgot that ⌃⌥F opens the palette")
        }
        Input.press(kVK_Escape)
        try waitFor("the palette to close") { app.windows.count == windows }
        stage.note("Settings, shortcuts and permissions survived")
        try allowIfAsked(stage)

        try stage.openHistory()
        try stage.expectHistory(3, "after the update: two from before it and one since")
        try stage.searchHistory("walrus", finds: 1)
        try stage.searchHistory("no such capture", finds: 0)
        try stage.searchHistory(picture.lastPathComponent, finds: 1)
        try stage.expectPage(stage.reopenNewestCapture(), at: origin, size: area.size, what: "The capture from before the update")
    }

    /// Of an app, or of a running process given as "+123".
    private static func codeHash(_ code: String) throws -> String? {
        try Shell.run("/usr/bin/codesign", ["-dvvv", code]).split(separator: "\n").first { $0.hasPrefix("CDHash=") }.map(String.init)
    }

    // MARK: The released app

    private struct Release {
        let version: String
        let sha256: String

        /// What people update from. 2.0.2 left Intel Macs out, so they still
        /// have 1.8.0, the last release that runs there.
        #if arch(arm64)
        static let previous = Release(version: "2.0.2", sha256: "0b2e2d4e1d6541259124c2d29fa76db29e54c2e5e8db716d0b1ff0807c9f9a46")
        #else
        static let previous = Release(version: "1.8.0", sha256: "b11e64600dd2aa407c2c08743d831f59dd4fe991cc0ec7f516a628666afaae10")
        #endif

        static let signature = "-R=anchor apple generic and certificate leaf[subject.OU] = \"565U5492Q2\""

        /// Downloads the app to a new folder, and checks that it is the one
        /// released and that Apple notarized it.
        func download() throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("snapper-\(version)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let zip = folder.appendingPathComponent("Snapper.zip"), app = folder.appendingPathComponent("Snapper.app")
            let address = "https://github.com/nickshatilo/snapper/releases/download/v\(version)/Snapper-\(version).zip"
            try Shell.run("/usr/bin/curl", ["-fsSL", "--retry", "3", "-o", zip.path, address])
            let digest = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
            try expect(digest == sha256, "Snapper \(version) has checksum \(digest), not \(sha256)")
            try Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
            try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", Self.signature, app.path])
            try Shell.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
            return app
        }
    }

    /// A copy of the build under test, to install as the update and put back.
    private static func setAside(_ app: Snapper) throws -> Snapper {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("snapper-build-\(UUID().uuidString)/Snapper.app")
        try Shell.run("/usr/bin/ditto", [app.url.path, copy.path])
        return Snapper(url: copy)
    }

    /// Replaces the installed app where it is, as an update does. macOS asks
    /// about screen recording again when an app moves.
    private static func install(_ copy: URL, as app: Snapper) throws {
        try FileManager.default.removeItem(at: app.url)
        try Shell.run("/usr/bin/ditto", [copy.path, app.url.path])
    }

    /// macOS asks now and then whether an app may keep recording the screen,
    /// shortly after a capture. Answers as a person would, and says so.
    private static func allowIfAsked(_ stage: Stage) throws {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let owners = Set(list.filter { $0[kCGWindowLayer as String] as? Int != 0 }.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        for owner in owners where owner != stage.snapper.process?.processIdentifier {
            let app = Element(AXUIElementCreateApplication(owner))
            func question() -> Element? { app.first { $0.value.contains("bypass the system private") } }
            guard question() != nil, let allow = app.first(where: { $0.role == kAXButtonRole && $0.title == "Allow" }) else { continue }
            allow.click()
            try waitFor("macOS's question about screen recording to close") { question() == nil }
            stage.note("macOS asked whether Snapper \(stage.snapper.version) may keep recording the screen. Allowed it")
        }
    }

    /// Anyone can build Snapper, but only its developer can sign it.
    private static func isSignedForRelease(_ build: Snapper, _ stage: Stage) -> Bool {
        let signed = (try? Shell.run("/usr/bin/codesign", ["--verify", Release.signature, build.url.path])) != nil
        if !signed { stage.note("This build isn't signed for release, so whether permissions survive is NOT checked") }
        return signed
    }

    /// What macOS remembers about the app a permission was given to.
    private static func signingRequirement(of app: URL) throws -> Data {
        let lines = try Shell.run("/usr/bin/codesign", ["-d", "-r-", app.path]).split(separator: "\n")
        guard let line = lines.first(where: { $0.hasPrefix("designated => ") }) else {
            throw Failure("The released app has no signing requirement")
        }
        let file = app.deletingLastPathComponent().appendingPathComponent("requirement")
        try Shell.run("/usr/bin/csreq", ["-r", "=" + line.dropFirst("designated => ".count), "-b", file.path])
        return try Data(contentsOf: file)
    }

    /// GitHub's Macs get their permissions by name alone, which any signature
    /// passes. This adds what System Settings would have recorded, or clears it.
    private static func tiePermissions(to requirement: Data?) throws {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { return }
        let value = requirement.map { "X'" + $0.map { String(format: "%02x", $0) }.joined() + "'" } ?? "NULL"
        try Shell.run("/usr/bin/sudo", [
            "-n", "/usr/bin/sqlite3", "/Library/Application Support/com.apple.TCC/TCC.db",
            "UPDATE access SET csreq = \(value) WHERE client = '\(Snapper.bundleID)'",
        ])
        _ = try? Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/killall", "tccd"])
    }

    // MARK: The local feed

    /// Makes a copy of the released app trust `key` and look for updates at
    /// `feed`. Changing it breaks its signature, so it is signed again, with
    /// no identity: it can't pass for the real one.
    private static func trust(_ key: Curve25519.Signing.PublicKey, feed: String, in app: URL) throws {
        let file = app.appendingPathComponent("Contents/Info.plist")
        guard let info = NSMutableDictionary(contentsOf: file) else { throw Failure("The released app has no Info.plist") }
        info["SUPublicEDKey"] = key.rawRepresentation.base64EncodedString()
        info["SUFeedURL"] = feed
        info["NSAppTransportSecurity"] = ["NSAllowsArbitraryLoads": true]
        info["CFBundleVersion"] = "1" // The build under test may have the same number.
        try info.write(to: file)
        let sparkle = app.appendingPathComponent("Contents/Frameworks/Sparkle.framework")
        let parts = ["XPCServices/Downloader.xpc", "XPCServices/Installer.xpc", "Autoupdate", "Updater.app"]
        for part in parts.map({ sparkle.appendingPathComponent("Versions/B/\($0)") }) + [sparkle, app] {
            try Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", part.path])
        }
    }

    /// Writes the build and a feed for it, both signed as Sparkle's tools do.
    private static func publish(_ build: Snapper, in feed: URL, port: Int, key: Curve25519.Signing.PrivateKey) throws {
        try FileManager.default.createDirectory(at: feed, withIntermediateDirectories: true)
        let zip = feed.appendingPathComponent("Snapper.zip")
        try Shell.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", build.url.path, zip.path])
        let archive = try Data(contentsOf: zip)
        let info = NSDictionary(contentsOf: build.url.appendingPathComponent("Contents/Info.plist"))
        let item = """
        <?xml version="1.0" standalone="yes"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel><item>
        <title>Test build</title>
        <sparkle:version>\(info?["CFBundleVersion"] ?? "")</sparkle:version>
        <sparkle:shortVersionString>\(info?["CFBundleShortVersionString"] ?? "")</sparkle:shortVersionString>
        <enclosure url="http://127.0.0.1:\(port)/Snapper.zip" length="\(archive.count)" type="application/octet-stream" \
        sparkle:edSignature="\(try key.signature(for: archive).base64EncodedString())"/>
        </item></channel></rss>

        """
        let content = Data(item.utf8)
        let signature = try key.signature(for: content).base64EncodedString()
        let block = "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(content.count)\n-->\n"
        try (content + Data(block.utf8)).write(to: feed.appendingPathComponent("appcast.xml"))
    }
}
