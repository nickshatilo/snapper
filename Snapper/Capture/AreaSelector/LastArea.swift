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

    private let screenID: String
    /// Counts down from the display's top left corner, so the area moves with
    /// the display when the arrangement changes.
    private let area: CGRect

    /// Nil for an area across displays, which belongs to none of them.
    init?(_ rect: CGRect, on screens: [Screen]) {
        guard let screen = screens.first(where: { Self.fits(rect, in: $0) }) else { return nil }
        screenID = screen.id
        area = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Where the area is now, or nil when its display isn't connected or has
    /// become too small for it.
    func rect(on screens: [Screen]) -> CGRect? {
        guard let screen = screens.first(where: { $0.id == screenID }) else { return nil }
        let rect = CGRect(x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY, width: area.width, height: area.height)
        return Self.fits(rect, in: screen) ? rect : nil
    }

    private static func fits(_ rect: CGRect, in screen: Screen) -> Bool {
        // Adding and subtracting positions may round a little.
        screen.frame.insetBy(dx: -0.01, dy: -0.01).contains(rect)
    }

    static func load(from defaults: UserDefaults = .standard) -> LastArea? {
        defaults.data(forKey: Constants.Keys.lastArea).flatMap { try? JSONDecoder().decode(LastArea.self, from: $0) }
    }

    /// Nil forgets the area before, which is no longer the last one.
    static func save(_ lastArea: LastArea?, to defaults: UserDefaults = .standard) {
        defaults.set(lastArea.flatMap { try? JSONEncoder().encode($0) }, forKey: Constants.Keys.lastArea)
    }
}
