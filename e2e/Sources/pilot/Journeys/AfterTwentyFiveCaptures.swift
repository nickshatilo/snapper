import AppKit

/// Catches: captures without a file that are dropped once Quick Access is full,
/// a notice that is missing or counts wrong, a Save All that skips, repeats or
/// mixes them up, and copies in History that are missing, small or wrong.
extension Journey {
    static let twentyFiveCaptures = Journey(
        name: "twenty-five-captures", title: "Take 25 captures without saving, and lose none",
        settings: ["saveToFile": false]
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 60, y: 80, width: 640, height: 560)
        // A different place and size each, so every picture says which it is,
        // and wider than Snapper's 300 px previews, so those don't count.
        let areas = (0..<25).map { (index: Int) -> CGRect in
            let x = 84 + index % 5 * 55, y = 110 + index / 5 * 75
            return CGRect(x: x, y: y, width: 310 + index * 3, height: 180 + index % 7 * 4)
        }
        let places = areas.map { $0.offsetBy(dx: -page.minX, dy: -page.minY) }
        let originals = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Snapper/History/originals")
        func copies() -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(at: originals, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "png" }
        }
        func noticeCount() -> Int? {
            snapper.find { $0.role == kAXStaticTextRole && $0.value.hasSuffix(" unsaved captures") }
                .flatMap { Int($0.value.prefix { $0.isNumber }) }
        }

        try snapper.start()
        try stage.openPage(page)
        let start = Date()
        for (index, area) in areas.enumerated() {
            do { try stage.captureAndCopyArea(area) } catch { throw Failure("Capture \(index + 1) of 25: \(error)") }
        }
        stage.time("25 captures", Date().timeIntervalSince(start))
        try expect(stage.savedFiles.isEmpty, "Snapper saved files although Save to File is off")

        // Two ways to keep its promise. Up to 2.0.2 all 25 stay in Quick Access
        // behind a notice. Later, History keeps a full-size copy of each.
        do {
            try waitFor("the captures to be kept", timeout: 15) { copies().count == 25 || noticeCount() == 25 }
        } catch {
            throw Failure("Captures were lost: after 25, \(noticeCount().map { "the notice counts \($0)" } ?? "there is no notice") and History has \(copies().count) full-size copies")
        }
        let files: [URL], place: String
        if copies().count == 25 {
            stage.note("Saw: a full-size copy of all 25 in History")
            try waitFor("the notice to stay away, with every capture in History") { noticeCount() == nil }
            (files, place) = (copies(), "History")
        } else {
            stage.note("Saw: the notice, counting all 25")
            let clicked = Date()
            try snapper.wait(for: "Save All", role: kAXButtonRole).click()
            // Snapper takes the notice away when the last file is written.
            try waitFor("Save All to finish", timeout: 30) { noticeCount() == nil }
            stage.time("Save All", Date().timeIntervalSince(clicked))
            (files, place) = (stage.savedFiles, "The save folder")
        }

        try expect(files.count == 25, "\(place) has \(files.count) files for 25 captures")
        let lost = capturesWithoutFile(places, files: files, scale: stage.scale)
        try expect(lost.isEmpty, "\(place) has no correct full-size picture of capture \(lost.map(String.init).joined(separator: ", "))")
        stage.note("\(place) has a correct full-size picture of all 25")

        let shown = try stage.capturesInQuickAccess(places)
        try expect(shown == Array(6...25), "Quick Access shows captures \(shown), not the newest 20")
        stage.note("Quick Access shows the newest 20")
    }
}

/// The captures, counting from 1, that no file shows exactly. Each file counts once.
func capturesWithoutFile(_ places: [CGRect], files: [URL], scale: Int) -> [Int] {
    var pictures = files.compactMap { Pixels(file: $0) }
    return places.indices.filter { index in
        let place = places[index]
        guard let match = pictures.firstIndex(where: {
            $0.width == Int(place.width) * scale && $0.height == Int(place.height) * scale
                && $0.mismatches(origin: place.origin, scale: scale) == 0
        }) else { return true }
        pictures.remove(at: match)
        return false
    }.map { $0 + 1 }
}

private extension Stage {
    /// Scrolls through Quick Access and says which captures it shows, counting
    /// from 1, by the pixels of their thumbnails.
    func capturesInQuickAccess(_ places: [CGRect]) throws -> [Int] {
        guard let strip = snapper.thumbnails else { return [] }
        Input.move(to: CGPoint(x: strip.midX, y: strip.midY))
        var shown = Set<Int>(), last: [CGRect] = []
        for _ in 0..<100 {
            var frames: [CGRect] = [], since = Date()
            try waitFor("Quick Access to stop scrolling") {
                let now = self.thumbnailFrames()
                if now != frames { (frames, since) = (now, Date()) }
                return Date().timeIntervalSince(since) > 0.15
            }
            // Nothing moved, so this is the end.
            if frames == last { return shown.sorted() }
            last = frames
            let screen = try screenPicture("quick-access")
            for frame in frames where strip.insetBy(dx: -1, dy: -1).contains(frame) {
                guard let index = screen.thumbnail(in: frame, of: places, scale: scale) else {
                    throw Failure("Quick Access shows a thumbnail at \(frame) that matches none of the captures")
                }
                shown.insert(index + 1)
            }
            Input.scroll(-100)
        }
        throw Failure("Quick Access never stopped scrolling")
    }

    private func thumbnailFrames() -> [CGRect] {
        func collect(_ element: Element, depth: Int) -> [CGRect] {
            if element.role == kAXImageRole, element.label == "Screenshot" { return [element.frame] }
            return depth == 0 ? [] : element.children.flatMap { collect($0, depth: depth - 1) }
        }
        guard let pid = snapper.process?.processIdentifier else { return [] }
        return Element(AXUIElementCreateApplication(pid)).children
            .filter { $0.role != kAXMenuBarRole }.flatMap { collect($0, depth: 20) }
    }
}

extension Pixels {
    /// Which place on the page the thumbnail in `frame` shows. Leaves out its
    /// top, where its buttons appear under the mouse, and its rounded corners.
    func thumbnail(in frame: CGRect, of places: [CGRect], scale: Int) -> Int? {
        places.firstIndex { place in
            let zoom = min(frame.width / place.width, frame.height / place.height)
            guard abs(place.width * zoom - frame.width) < 4, abs(place.height * zoom - frame.height) < 4 else { return false }
            var checked = 0, wrong = 0
            for y in stride(from: Int(frame.minY) + 48, to: Int(frame.maxY) - 12, by: 3) {
                for x in stride(from: Int(frame.minX) + 12, to: Int(frame.maxX) - 12, by: 3) {
                    let across = place.midX + (CGFloat(x) + 0.5 - frame.midX) / zoom
                    let down = place.midY + (CGFloat(y) + 0.5 - frame.midY) / zoom
                    let cell = CGFloat(Pattern.cell)
                    // Scaling blends colours where two squares meet.
                    guard abs(across.truncatingRemainder(dividingBy: cell) - cell / 2) < 2,
                          abs(down.truncatingRemainder(dividingBy: cell) - cell / 2) < 2 else { continue }
                    checked += 1
                    if bits(x: x * scale, y: y * scale) != Pattern.bits(column: Int(across / cell), row: Int(down / cell)) { wrong += 1 }
                }
            }
            return checked > 50 && wrong * 10 < checked
        }
    }
}
