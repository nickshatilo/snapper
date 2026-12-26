import AppKit

/// Both catch: missing, repeated or reordered rows, a seam even one pixel off,
/// a capture that stops before the end, and Snapper's Stop panel in the picture.
extension Journey {
    static let scrollList = Journey(name: "scroll-list", title: "Capture a whole native list by scrolling") { stage in
        let visible = stage.visibleScreen
        let page = CGRect(x: 60, y: visible.minY + 10, width: 800, height: visible.height - 20).integral
        try stage.snapper.start()
        try stage.openPage(page, text: [Page.listArgument])
        try captureRows(stage, shown: waitForRows(stage, of: "the list"), of: "The list")
    }

    static let scrollSafari = Journey(name: "scroll-safari", title: "Capture a whole web page in Safari by scrolling") { stage in
        let visible = stage.visibleScreen
        let page = try RowList.writeWebPage(in: stage.folder)
        try stage.snapper.start()
        func safari() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first { !$0.isTerminated }
        }
        stage.whenDone { safari()?.forceTerminate() }
        try Shell.run("/usr/bin/open", ["-a", "Safari", page.path])
        var window: AXUIElement?
        try waitFor("Safari's window", timeout: 30) {
            guard let pid = safari()?.processIdentifier else { return false }
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMainWindowAttribute as CFString, &value)
            window = value.map { $0 as! AXUIElement }
            return window != nil
        }
        var origin = CGPoint(x: 60, y: visible.minY + 10), size = CGSize(width: 860, height: visible.height - 20)
        AXUIElementSetAttributeValue(window!, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        AXUIElementSetAttributeValue(window!, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        let shown: CGRect
        do {
            shown = try waitForRows(stage, of: "the web page")
        } catch {
            // On GitHub's macOS 26 Macs Safari draws no page at all, not even
            // plain text. An error or half a page still fails.
            guard isBlank(CGRect(origin: origin, size: size), stage) else { throw error }
            return stage.note("NOT CHECKED: Safari draws nothing on this Mac")
        }
        try captureRows(stage, shown: shown, of: "The web page")
    }

    /// Whether Safari's window has one plain colour where its page should be.
    private static func isBlank(_ window: CGRect, _ stage: Stage) -> Bool {
        // Clear of the toolbar, which fades into the page, and the scroll bar.
        let scale = CGFloat(stage.scale)
        let page = CGRect(x: window.minX + 40, y: window.minY + 160, width: window.width - 80, height: window.height - 200)
        guard let picture = Pixels(
            file: beforePicture(stage),
            crop: CGRect(x: page.minX * scale, y: page.minY * scale, width: page.width * scale, height: page.height * scale)
        ) else { return false }
        let first = picture.rgba(x: 0, y: 0)
        return (0..<picture.height).allSatisfy { y in (0..<picture.width).allSatisfy { picture.rgba(x: $0, y: y) == first } }
    }

    private static func beforePicture(_ stage: Stage) -> URL { stage.folder.appendingPathComponent("before.png") }

    /// Drags over the rows on screen, lets Snapper scroll to the end, and
    /// checks the picture against the whole page.
    private static func captureRows(_ stage: Stage, shown: CGRect, of what: String) throws {
        stage.note("Rows are on screen at \(shown)")
        // Clear of the scroll bar and of rounded window corners.
        let area = CGRect(x: shown.minX + 20, y: shown.minY + 8, width: 700, height: shown.height - 24)
        let origin = CGPoint(x: area.minX - shown.minX, y: area.minY - shown.minY)
        // What stays below the area when the page is at its end is never in it.
        let expected = CGFloat(RowList.height) - origin.y - (shown.maxY - area.maxY)

        try stage.snapper.chooseFromMenu("Capture Scroll")
        try stage.waitForSelector()
        let released = Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        var alert: String?
        try waitFor("the scrolling capture to finish", timeout: 90) {
            alert = stage.snapper.alert
            return alert != nil || stage.snapper.thumbnails != nil
        }
        // A capture that stopped early shows its thumbnail first.
        if alert == nil { _ = try? waitFor("a warning", timeout: 1) { alert = stage.snapper.alert; return alert != nil } }
        stage.time("Release to thumbnail", Date().timeIntervalSince(released))
        try expect(stage.snapper.thumbnails != nil, "\(what) wasn't captured: \(alert ?? "no warning")")
        let file = try stage.nextSavedFile(after: [])
        try expectRows(file, origin: origin, size: CGSize(width: area.width, height: expected), stage, what: what)
        try expect(alert == nil, "\(what) is complete, but Snapper warned: \(alert ?? "")")
    }

    /// Finds the page's first rows on the screen, once they have stopped moving.
    private static func waitForRows(_ stage: Stage, of what: String) throws -> CGRect {
        let picture = beforePicture(stage)
        var last: CGRect?, found: CGRect?
        try waitFor("\(what) to be drawn, before using Snapper", timeout: 30) {
            guard (try? Shell.run("/usr/sbin/screencapture", ["-x", picture.path])) != nil,
                  let screen = Pixels(file: picture) else { return false }
            let now = rows(in: screen, scale: stage.scale)
            if now != nil, now == last { found = now }
            last = now
            return found != nil
        }
        return found!
    }

    /// Where the page's top left corner is, in points, and how far down it shows.
    private static func rows(in screen: Pixels, scale: Int) -> CGRect? {
        let cell = Pattern.cell * scale, first = RowList.numbersWidth / Pattern.cell
        func matches(_ x: Int, _ y: Int, _ column: Int, _ row: Int) -> Bool {
            // Opposite corners of a cell, so only the exact place matches.
            for corner in [0, cell - 1] {
                let px = x + column * cell + corner, py = y + row * cell + corner
                guard px < screen.width, py < screen.height,
                      screen.bits(x: px, y: py) == Pattern.bits(column: column, row: row) else { return false }
            }
            return true
        }
        for y in 0..<max(0, screen.height - 10 * cell) {
            for x in 0..<max(0, screen.width - (first + 10) * cell) {
                guard (0..<100).allSatisfy({ matches(x, y, first + $0 % 10, $0 / 10) }) else { continue }
                var bottom = y
                // Ten columns: the desktop below can look like one of them.
                while bottom < screen.height, (first..<first + 10).allSatisfy({
                    screen.bits(x: x + $0 * cell + cell / 2, y: bottom) == Pattern.bits(column: $0, row: (bottom - y) / cell)
                }) { bottom += 1 }
                var right = x + first * cell
                let line = y + cell / 2
                while right < screen.width, screen.bits(x: right, y: line) == Pattern.bits(column: (right - x) / cell, row: 0) { right += 1 }
                let points = CGFloat(scale)
                return CGRect(
                    x: CGFloat(x) / points, y: CGFloat(y) / points,
                    width: CGFloat(right - x) / points, height: CGFloat(bottom - y) / points
                )
            }
        }
        return nil
    }

    /// Reads which part of the page each line of the picture shows, so a wrong
    /// one says which row is missing or repeated.
    private static func expectRows(_ file: URL, origin: CGPoint, size: CGSize, _ stage: Stage, what: String) throws {
        let scale = stage.scale, cell = Pattern.cell * scale
        let left = RowList.numbersWidth - Int(origin.x), width = Int(size.width) - left
        let whole = Pixels(file: file)!
        try expect(whole.width == Int(size.width) * scale, "\(what)'s picture is \(whole.width) px wide, not \(Int(size.width) * scale)")
        // Without the numbers, which aren't part of the pattern.
        let picture = Pixels(file: file, crop: CGRect(x: left * scale, y: 0, width: width * scale, height: whole.height))!

        let columns = 0..<(width / Pattern.cell - 1)
        func code(_ bit: (Int) -> Int) -> String { String(decoding: columns.map { UInt8(48 + bit($0)) }, as: UTF8.self) }
        let firstColumn = RowList.numbersWidth / Pattern.cell
        var places: [String: Int] = [:]
        for row in 0..<RowList.height / Pattern.cell {
            places[code { Pattern.bits(column: firstColumn + $0, row: row) }] = row
        }
        let shown = (0..<picture.height).map { y in places[code { picture.bits(x: $0 * cell + cell / 2, y: y) }] }
        func row(_ place: Int) -> Int { place / (RowList.rowHeight / Pattern.cell) + 1 }

        let start = Int(origin.y) * scale
        if let y = shown.indices.first(where: { shown[$0] != (start + $0) / cell }) {
            let after = y == 0 ? "At the top" : "After row \(row((start + y - 1) / cell)), \(y) px down,"
            guard let place = shown[y] else { throw Failure("\(what): \(after) there is something that isn't the page") }
            // The next cell to begin says by exactly how much the page jumped.
            if let next = shown.indices.first(where: { $0 > y && shown[$0] != place }), let begins = shown[next] {
                let jump = begins * cell - (start + next)
                throw Failure("\(what): \(after) \(abs(jump)) px are \(jump > 0 ? "missing" : "repeated"), going on with row \(row(place))")
            }
            throw Failure("\(what): \(after) comes row \(row(place))")
        }
        let height = Int(size.height) * scale
        try expect(picture.height == height, "\(what) ends in row \(row(shown.last!!)) of \(RowList.rows), \(picture.height) px tall, not \(height)")
        try stage.expectPage(
            picture, at: CGPoint(x: CGFloat(RowList.numbersWidth), y: origin.y),
            size: CGSize(width: CGFloat(width), height: size.height), what: "\(what)'s picture"
        )
        stage.note("\(what): \(RowList.rows) rows, each once and in order")
    }
}
