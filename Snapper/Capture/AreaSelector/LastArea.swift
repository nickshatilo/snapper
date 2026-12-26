import AppKit

/// The area captured last, kept across restarts so Return can repeat it.
struct LastArea: Codable, Equatable {
    struct Screen {
        /// Stays the same when the Mac restarts, unlike a display's number.
        let id: String
        /// AppKit global coordinates.
        let frame: CGRect

        static var connected: [Screen] {
            NSScreen.screens.compactMap { screen in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                      let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
                return Screen(id: CFUUIDCreateString(nil, uuid) as String, frame: screen.frame)
            }
        }
    }

    /// The display holding most of the area.
    private let screenID: String
    /// Counts down from that display's top left corner, so the area moves with
    /// the display when the arrangement changes.
    private let area: CGRect

    init?(_ rect: CGRect, on screens: [Screen]) {
        func share(_ screen: Screen) -> CGFloat {
            let part = screen.frame.intersection(rect)
            return part.width * part.height
        }
        guard let screen = screens.max(by: { share($0) < share($1) }), share(screen) > 0 else { return nil }
        screenID = screen.id
        area = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Where the area is now, or nil when its display isn't connected or part
    /// of it would be off the screens.
    func rect(on screens: [Screen]) -> CGRect? {
        guard let screen = screens.first(where: { $0.id == screenID }) else { return nil }
        let rect = CGRect(x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY, width: area.width, height: area.height)
        let covered = screens.reduce(CGFloat(0)) { sum, screen in
            let part = screen.frame.intersection(rect)
            return sum + part.width * part.height
        }
        return covered >= rect.width * rect.height - 0.5 ? rect : nil
    }

    static func load(from defaults: UserDefaults = .standard) -> LastArea? {
        defaults.data(forKey: Constants.Keys.lastArea).flatMap { try? JSONDecoder().decode(LastArea.self, from: $0) }
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Constants.Keys.lastArea)
    }
}
