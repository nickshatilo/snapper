import AppKit

/// What System Settings lets Snapper do. Only GitHub's Macs allow changing it
/// from here. Snapper mustn't be running.
enum Permission: String {
    case screenRecording = "kTCCServiceScreenCapture"
    case accessibility = "kTCCServiceAccessibility"
    /// These two come with Accessibility, or can be given on their own.
    case readKeys = "kTCCServiceListenEvent"
    case postKeys = "kTCCServicePostEvent"

    static let all: [Permission] = [.screenRecording, .accessibility, .readKeys, .postKeys]
    static let canChange = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"

    static func allow(_ permissions: [Permission], _ allowed: Bool) throws {
        guard canChange else { return }
        let services = permissions.map { "'\($0.rawValue)'" }.joined(separator: ", ")
        try Shell.run("/usr/bin/sudo", [
            "-n", "/usr/bin/sqlite3", "/Library/Application Support/com.apple.TCC/TCC.db",
            "UPDATE access SET auth_value = \(allowed ? 2 : 0) WHERE client = '\(Snapper.bundleID)' AND service IN (\(services))",
        ])
        // Restarting the service that knows them can cost the pilot its own.
        for attempt in 1...3 {
            _ = try? Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/killall", "tccd"])
            if (try? waitFor("the pilot's own permissions", timeout: 5) { pilotHasItsOwn }) != nil { return }
            print("    The pilot lost its own permissions (\(attempt) of 3)")
        }
        throw Failure(lost)
    }

    static let lost = "The pilot lost its own permissions, so nothing can be said about Snapper"

    /// Asks by using one: what the system says can lag behind.
    static var pilotHasItsOwn: Bool {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            return AXIsProcessTrusted()
        }
        return !Element(AXUIElementCreateApplication(finder.processIdentifier)).role.isEmpty
    }
}
