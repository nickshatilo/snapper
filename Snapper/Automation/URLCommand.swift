import Foundation

/// What a snapper:// link asks for. Any web page can open one, so a link can
/// only open a window or start a capture that needs a person to choose what is
/// in it. The whole screen needs nobody, so no link captures it.
enum URLCommand: Equatable {
    case capture(CaptureMode)
    case history
    case settings

    static let scheme = "snapper"

    /// Anything unexpected in a link makes all of it unknown.
    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.scheme, let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        switch host + (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path) {
        case "capture/area": self = .capture(.area)
        case "capture/window": self = .capture(.window)
        case "capture/scroll": self = .capture(.scroll)
        case "capture/text": self = .capture(.ocr)
        case "history": self = .history
        case "settings": self = .settings
        default: return nil
        }
    }
}
