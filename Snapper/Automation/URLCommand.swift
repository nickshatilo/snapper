import Foundation

/// What a snapper:// link asks for. Any web page can open one, so a link only
/// chooses between things a person can see happen, and anything unexpected in
/// it makes the whole link unknown.
enum URLCommand: Equatable {
    case capture(CaptureMode, seconds: Int? = nil)
    case history
    case settings

    static let scheme = "snapper"
    /// Shorter would leave too little time to press Escape.
    private static let countdownSeconds = 3...60

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.scheme, let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
        let command = host + (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path)
        if command == "capture/timer", let query = parts.queryItems {
            guard query.count == 1, query[0].name == "seconds", let seconds = query[0].value.flatMap({ Int($0) }),
                  Self.countdownSeconds.contains(seconds) else { return nil }
            self = .capture(.fullscreen, seconds: seconds)
            return
        }
        guard parts.query == nil else { return nil }
        switch command {
        case "capture/area": self = .capture(.area)
        case "capture/window": self = .capture(.window)
        case "capture/scroll": self = .capture(.scroll)
        case "capture/text": self = .capture(.ocr)
        // The others wait for a person to choose something. The whole screen
        // needs nobody, so a link gets the countdown, which can be cancelled.
        case "capture/screen", "capture/timer":
            self = .capture(.fullscreen, seconds: Self.countdownSeconds.lowerBound)
        case "history": self = .history
        case "settings": self = .settings
        default: return nil
        }
    }
}
