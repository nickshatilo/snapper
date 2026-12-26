import AppKit

/// A window as it was on screen when a capture was taken, used to tell which
/// app the capture shows.
struct ScreenWindow {
    let ownerPID: pid_t
    let appName: String?
    let layer: Int
    /// CG top-left global points.
    let frame: CGRect

    /// App windows on screen, front to back. The desktop, Dock, menu bar and
    /// other system layers are left out, and so is Snapper's own floating UI,
    /// which captures never contain.
    static func onScreen() -> [ScreenWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
        return info.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = window[kCGWindowLayer as String] as? Int, (0..<dockLayer).contains(layer),
                  !ScreenCaptureService.isOwnOverlayWindow(ownerPID: pid, layer: layer, ownPID: ownPID),
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return ScreenWindow(
                ownerPID: pid, appName: window[kCGWindowOwnerName as String] as? String, layer: layer, frame: frame
            )
        }
    }

    /// The app with the most visible area in `rect`, or nil when more of it is
    /// desktop. `windows` are front to back.
    static func appFilling(_ rect: CGRect, windows: [ScreenWindow]) -> String? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        var visible: [(window: ScreenWindow, frame: CGRect)] = []
        for window in windows {
            let frame = window.frame.intersection(rect)
            guard frame.width > 0, frame.height > 0 else { continue }
            visible.append((window, frame))
            // Nothing behind a window that covers the whole area can show.
            if frame == rect { break }
        }

        // The window edges cut the area into cells that each show one window.
        let xs = Set(visible.flatMap { [$0.frame.minX, $0.frame.maxX] } + [rect.minX, rect.maxX]).sorted()
        let ys = Set(visible.flatMap { [$0.frame.minY, $0.frame.maxY] } + [rect.minY, rect.maxY]).sorted()
        var areas: [pid_t: CGFloat] = [:]
        var desktop: CGFloat = 0
        for (left, right) in zip(xs, xs.dropFirst()) {
            for (top, bottom) in zip(ys, ys.dropFirst()) {
                let center = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
                let area = (right - left) * (bottom - top)
                if let front = visible.first(where: { $0.frame.contains(center) }) {
                    areas[front.window.ownerPID, default: 0] += area
                } else {
                    desktop += area
                }
            }
        }
        guard let largest = areas.max(by: { $0.value < $1.value }), largest.value > desktop else { return nil }
        return visible.first { $0.window.ownerPID == largest.key }?.window.appName
    }

    /// The app the user was in, as far as a picture of the whole screen shows:
    /// the owner of the frontmost normal window, else of a floating one, or nil
    /// with only the desktop.
    static func frontmostApp(windows: [ScreenWindow]) -> String? {
        // Some apps keep tiny helper windows that nobody can see.
        let visible = windows.filter { $0.frame.width > 50 && $0.frame.height > 50 }
        return (visible.first { $0.layer == 0 } ?? visible.first)?.appName
    }
}
