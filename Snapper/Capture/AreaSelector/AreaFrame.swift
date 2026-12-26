import CoreGraphics

/// A drawn area that stays open so it can be moved and resized before the
/// capture. AppKit coordinates, so y counts up.
struct AreaFrame: Equatable {
    /// The sides a drag moves: -1 for left or bottom, 1 for right or top.
    /// Neither moves the whole area.
    struct Grip: Equatable {
        var x = 0
        var y = 0

        var resizes: Bool { x != 0 || y != 0 }
    }

    private static let minimumSide: CGFloat = 6
    private static let reach: CGFloat = 8

    let rect: CGRect

    /// Anything smaller is a click that slipped, not an area.
    static func isLargeEnough(_ rect: CGRect) -> Bool {
        rect.width > 5 && rect.height > 5
    }

    /// What pressing the mouse at `point` takes hold of; nil outside the area.
    func grip(at point: CGPoint) -> Grip? {
        guard rect.insetBy(dx: -Self.reach, dy: -Self.reach).contains(point) else { return nil }
        func side(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int {
            // A small area keeps a middle to move it by.
            let inside = min(Self.reach, (high - low) / 4)
            return value < low + inside ? -1 : value > high - inside ? 1 : 0
        }
        return Grip(x: side(point.x, rect.minX, rect.maxX), y: side(point.y, rect.minY, rect.maxY))
    }

    /// The part of `rect` that a capture can show.
    static func visiblePart(of rect: CGRect, on screens: [CGRect]) -> CGRect? {
        let parts = screens.map { $0.intersection(rect) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.reduce(CGRect.null) { $0.union($1) }
    }

    /// Some of the area always stays on one of the `screens`, to be captured
    /// and to be dragged back by.
    func dragged(_ grip: Grip, by offset: CGPoint, within screens: [CGRect]) -> AreaFrame {
        let result = dragged(grip, by: offset, inside: screens.reduce(CGRect.null) { $0.union($1) })
        guard !screens.contains(where: { Self.isLargeEnough($0.intersection(result.rect)) }) else { return result }

        let target = result.rect
        let width = min(Self.minimumSide, target.width), height = min(Self.minimumSide, target.height)
        if grip.resizes {
            // Only the held sides give way, on the screen the area is on.
            func share(_ screen: CGRect) -> CGFloat {
                let part = screen.intersection(rect)
                return part.width * part.height
            }
            guard let screen = screens.max(by: { share($0) < share($1) }) else { return self }
            let left = grip.x < 0 ? min(target.minX, screen.maxX - width) : target.minX
            let right = grip.x > 0 ? max(target.maxX, screen.minX + width) : target.maxX
            let bottom = grip.y < 0 ? min(target.minY, screen.maxY - height) : target.minY
            let top = grip.y > 0 ? max(target.maxY, screen.minY + height) : target.maxY
            return AreaFrame(rect: CGRect(x: left, y: bottom, width: right - left, height: top - bottom))
        }
        let nearest = screens.map { screen in
            CGPoint(
                x: min(max(target.minX, screen.minX + width - target.width), screen.maxX - width),
                y: min(max(target.minY, screen.minY + height - target.height), screen.maxY - height)
            )
        }.min { hypot($0.x - target.minX, $0.y - target.minY) < hypot($1.x - target.minX, $1.y - target.minY) }
        return AreaFrame(rect: CGRect(origin: nearest ?? rect.origin, size: target.size))
    }

    private func dragged(_ grip: Grip, by offset: CGPoint, inside bounds: CGRect) -> AreaFrame {
        guard grip.resizes else {
            return AreaFrame(rect: rect.offsetBy(
                dx: min(max(offset.x, bounds.minX - rect.minX), bounds.maxX - rect.maxX),
                dy: min(max(offset.y, bounds.minY - rect.minY), bounds.maxY - rect.maxY)
            ))
        }
        func edges(_ side: Int, _ low: CGFloat, _ high: CGFloat, _ offset: CGFloat,
                   _ lowest: CGFloat, _ highest: CGFloat) -> (CGFloat, CGFloat) {
            switch side {
            case -1: return (max(lowest, min(low + offset, high - Self.minimumSide)), high)
            case 1: return (low, min(highest, max(high + offset, low + Self.minimumSide)))
            default: return (low, high)
            }
        }
        let (left, right) = edges(grip.x, rect.minX, rect.maxX, offset.x, bounds.minX, bounds.maxX)
        let (bottom, top) = edges(grip.y, rect.minY, rect.maxY, offset.y, bounds.minY, bounds.maxY)
        return AreaFrame(rect: CGRect(x: left, y: bottom, width: right - left, height: top - bottom))
    }
}
