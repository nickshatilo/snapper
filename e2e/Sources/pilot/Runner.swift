import AppKit

enum Runner {
    static func run(_ arguments: [String]) -> Int32 {
        var names: [String] = [], app = "/Applications/Snapper.app", out = "e2e-results"
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--app": app = rest.popFirst() ?? app
            case "--out": out = rest.popFirst() ?? out
            default: names.append(argument)
            }
        }
        let unknown = names.filter { name in !journeys.contains { $0.name == name } }
        guard unknown.isEmpty else {
            print("No such journey: \(unknown.joined(separator: ", "))")
            return 64
        }
        if let problem = problem(app: app) {
            print(problem)
            return 69
        }

        let snapper = Snapper(url: URL(fileURLWithPath: app))
        let folder = URL(fileURLWithPath: out).standardizedFileURL
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        print("Snapper \(snapper.version), macOS \(system)")
        var results: [[String: Any]] = []
        for journey in journeys where names.isEmpty || names.contains(journey.name) {
            // Everything after this would fail and look like Snapper's fault.
            guard (try? waitFor("the pilot's permissions", timeout: 10) { Permission.pilotHasItsOwn }) != nil else {
                results.append(["name": journey.name, "title": journey.title, "passed": false, "failure": Permission.lost])
                print("\n\(Permission.lost). Stopping before \(journey.name).")
                break
            }
            results.append(run(journey, snapper: snapper, folder: folder.appendingPathComponent(journey.name)))
        }

        let failed = results.filter { $0["passed"] as? Bool != true }.count
        let report: [String: Any] = ["snapper": snapper.version, "macOS": system, "journeys": results]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: folder.appendingPathComponent("report.json"))
        }
        print("\n\(results.count - failed) passed, \(failed) failed. Proof is in \(folder.path)")
        return failed == 0 ? 0 : 1
    }

    /// Journeys erase Snapper's settings and History and take over the mouse,
    /// so they only run on an account kept for that.
    private static func problem(app: String) -> String? {
        let isCI = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
        guard isCI || NSUserName() == "snapper-test" else {
            return "This erases Snapper's settings and History. Run it from the snapper-test account."
        }
        guard FileManager.default.fileExists(atPath: app) else { return "There is no app at \(app)" }
        guard AXIsProcessTrusted() else { return "The pilot needs Accessibility permission." }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { return "The screen is locked." }
        return nil
    }

    private static func run(_ journey: Journey, snapper: Snapper, folder: URL) -> [String: Any] {
        print("\n\(journey.name): \(journey.title)")
        try? FileManager.default.removeItem(at: folder)
        var result: [String: Any] = ["name": journey.name, "title": journey.title]
        let start = Date()
        do {
            let stage = try Stage(snapper: snapper, folder: folder)
            let film = Film(to: folder.appendingPathComponent("video.mov"))
            defer {
                stage.close()
                film.stop()
                try? stage.log.joined(separator: "\n").write(
                    to: folder.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8
                )
                result["timings"] = stage.timings
            }
            do {
                try snapper.reset(settings: stage.settings.merging(journey.settings) { $1 })
                try journey.run(stage)
                // A crash after the last step is still a failure.
                try expect(snapper.process != nil, "Snapper is no longer running")
            } catch {
                stage.note("Failed: \(error)")
                _ = try? Shell.run("/usr/sbin/screencapture", ["-x", folder.appendingPathComponent("failure.png").path])
                try? snapper.interface.write(to: folder.appendingPathComponent("interface.txt"), atomically: true, encoding: .utf8)
                throw error
            }
            result["passed"] = true
        } catch {
            result["passed"] = false
            result["failure"] = "\(error)"
        }
        result["seconds"] = Date().timeIntervalSince(start)
        print(result["passed"] as? Bool == true ? "  Passed" : "  FAILED: \(result["failure"] ?? "")")
        return result
    }
}

/// A recording of the whole screen while a journey runs.
private final class Film {
    private let process = Process()

    init(to url: URL) {
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-v", "-x", url.path]
        // Reading from the terminal would stop it at once.
        process.standardInput = Pipe()
        // On macOS 26 the recorder can get stuck, and Snapper's own captures
        // then take seconds. Pictures of failures have to do there.
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26 else { return }
        try? process.run()
        Input.pause(1)
    }

    func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        // On macOS 26 the recorder sometimes never stops by itself.
        if !process.waitUntilExit(within: 10) { print("    The recorder had to be stopped; its video may be missing") }
    }
}
