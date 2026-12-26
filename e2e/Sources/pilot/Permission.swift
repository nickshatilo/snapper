import Foundation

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
        _ = try? Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/killall", "tccd"])
    }
}
