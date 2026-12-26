import AppKit

/// Catches: a pin that shows the wrong pixels, won't move, forgets its place or
/// picture when Snapper quits, or comes back after it was closed.
extension Journey {
    static let pins = Journey(name: "pins", title: "Pin a capture, move it, and restart Snapper") { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 60, y: 80, width: 640, height: 560)
        // On the page's grid, so its squares stay sharp at the pin's half size.
        let area = CGRect(x: 100, y: 120, width: 400, height: 304)
        let size = CGSize(width: 200, height: 152)
        func pin() -> CGRect? {
            snapper.windows.first { $0.layer == Int(CGWindowLevelForKey(.floatingWindow)) && $0.frame.size == size }?.frame
        }
        /// Clear of the window's rounded corners and its title bar.
        func inside(_ frame: CGRect) -> CGRect { frame.insetBy(dx: 32, dy: 32) }

        try snapper.start()
        try stage.openPage(page)
        try stage.captureAndCopyArea(area)
        Input.move(to: try stage.newestThumbnail())
        try snapper.wait(for: "Pin", role: kAXButtonRole).click()
        try waitFor("the pin") { pin() != nil }
        let first = pin()!
        stage.note("Pinned at \(first)")

        // Not under the thumbnails or the Dock on the smallest screen.
        let move = CGVector(dx: -150, dy: 130)
        func drag(by part: String, at grip: CGPoint) throws {
            Input.drag(from: grip, to: CGPoint(x: grip.x + move.dx, y: grip.y + move.dy))
            do {
                try waitFor("the pin to move") {
                    guard let now = pin() else { return false }
                    return abs(now.minX - first.minX - move.dx) <= 3 && abs(now.minY - first.minY - move.dy) <= 3
                }
            } catch {
                throw Failure("Dragging the pin by its \(part) didn't move it with the mouse: it went from \(first.origin) to \(pin().map { "\($0.origin)" } ?? "nowhere")")
            }
        }
        /// The pin's menu is missing from Snapper's accessibility tree, so look
        /// under the points it covers, and go by position if that fails too.
        func clickInMenu(_ item: String) throws {
            var menu: CGRect?
            try waitFor("the pin's menu") {
                menu = snapper.windows.first { $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) }?.frame
                return menu != nil
            }
            guard let menu, let pid = snapper.process?.processIdentifier else { return }
            let app = AXUIElementCreateApplication(pid)
            for y in stride(from: menu.maxY - 5, to: menu.minY, by: -5) {
                var found: AXUIElement?
                AXUIElementCopyElementAtPosition(app, Float(menu.midX), Float(y), &found)
                guard let element = found.map(Element.init), element.role == kAXMenuItemRole, element.title == item,
                      menu.contains(element.frame), element.frame.height > 0 else { continue }
                stage.note("Found “\(item)” in the pin's menu by its label")
                // Not where it was found: the menu's edge answers for it too.
                return element.click()
            }
            stage.note("“\(item)” in the pin's menu has no label to find, so clicking where it is")
            Input.click(CGPoint(x: menu.midX.rounded(), y: (menu.maxY - 17).rounded()))
        }
        let problems = Problems(stage)
        problems.attempt { try drag(by: "middle", at: CGPoint(x: first.midX.rounded(), y: first.midY.rounded())) }
        problems.attempt {
            // Its invisible title bar can move it too. The rest needs it moved.
            if pin() == first { try drag(by: "top edge", at: CGPoint(x: first.midX.rounded(), y: first.minY + 10)) }
            let placed = pin()!
            stage.note("Dragged to \(placed)")

            let before = try stage.screenPicture("pin-before")
            let wrong = before.wrongCells(in: inside(placed), of: placed, scale: stage.scale, origin: CGPoint(x: area.minX - page.minX, y: area.minY - page.minY))
            try expect(wrong == 0, "The pin doesn't show the capture: \(wrong) of its squares have the wrong colour")

            try expect(snapper.quit(), "Snapper didn't quit")
            try snapper.start()
            do { try waitFor("the pin to return", timeout: 10) { pin() != nil } } catch {
                throw Failure("The pin didn't come back after a restart")
            }
            let returned = pin()!
            problems.attempt {
                try expect(returned == placed, "After a restart the pin is at \(returned.origin), not where it was left, \(placed.origin)")
                let after = try stage.screenPicture("pin-after")
                let changed = after.differences(from: before, in: inside(placed).scaled(by: stage.scale))
                try expect(changed == 0, "\(changed) of the pin's pixels changed after a restart")
                stage.note("The pin came back in the same place with the same pixels")
            }

            Input.rightClick(CGPoint(x: returned.midX.rounded(), y: returned.midY.rounded()))
            try clickInMenu("Close")
            do { try waitFor("the pin to close") { pin() == nil } } catch {
                throw Failure("Choosing Close in the pin's menu didn't close it")
            }
            try expect(snapper.quit(), "Snapper didn't quit")
            try snapper.start()
            // Pins return while Snapper starts, before its menu bar icon is ready.
            try expect(pin() == nil, "The closed pin came back after a restart")
            stage.note("The closed pin stayed closed")
        }
        try problems.finish()
    }
}

private extension Pixels {
    /// How many squares of a page shown at half size have the wrong colour in
    /// their middle. `frame` is where the picture is on the screen.
    func wrongCells(in rect: CGRect, of frame: CGRect, scale: Int, origin: CGPoint) -> Int {
        let half = Pattern.cell / 2
        var wrong = 0
        for y in stride(from: 0, to: Int(frame.height), by: half) {
            for x in stride(from: 0, to: Int(frame.width), by: half) {
                let middle = CGPoint(x: frame.minX + CGFloat(x + half / 2), y: frame.minY + CGFloat(y + half / 2))
                guard rect.contains(middle) else { continue }
                let column = (Int(origin.x) + x * 2) / Pattern.cell, row = (Int(origin.y) + y * 2) / Pattern.cell
                if bits(x: Int(middle.x) * scale, y: Int(middle.y) * scale) != Pattern.bits(column: column, row: row) { wrong += 1 }
            }
        }
        return wrong
    }

    func differences(from other: Pixels, in rect: CGRect) -> Int {
        guard width == other.width, height == other.height else { return width * height }
        var count = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let a = rgba(x: x, y: y), b = other.rgba(x: x, y: y)
                if max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) > 2 { count += 1 }
            }
        }
        return count
    }
}
