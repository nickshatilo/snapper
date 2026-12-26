import AppKit

/// Catches: unsaved captures dropped once the strip is full, a notice that is
/// missing or counts wrong, and a Save All that skips, repeats or mixes them up.
extension Journey {
    static let twentyFiveCaptures = Journey(
        name: "twenty-five-captures", title: "Take 25 captures without saving, then save them all",
        settings: ["saveToFile": false]
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 60, y: 80, width: 640, height: 560)
        // A different place and size each, so every file says which one it is.
        let areas = (0..<25).map { (index: Int) -> CGRect in
            let x = 84 + index % 5 * 97, y = 110 + index / 5 * 83
            return CGRect(x: x, y: y, width: 150 + index * 3, height: 100 + index % 7 * 4)
        }
        func noticeCount() -> Int? {
            snapper.find { $0.role == kAXStaticTextRole && $0.value.hasSuffix(" unsaved captures") }
                .flatMap { Int($0.value.prefix { $0.isNumber }) }
        }

        try snapper.start()
        try stage.openPage(page)
        let start = Date()
        for (index, area) in areas.enumerated() {
            do { try stage.captureArea(area) } catch { throw Failure("Capture \(index + 1) of 25: \(error)") }
        }
        stage.time("25 captures", Date().timeIntervalSince(start))
        try expect(stage.savedFiles.isEmpty, "Snapper saved files although Save to File is off")

        do {
            try waitFor("the notice") { noticeCount() == 25 }
        } catch {
            throw Failure(noticeCount().map { "The notice says \($0) unsaved captures after 25" } ?? "No notice about unsaved captures after 25")
        }
        stage.note("The notice says 25 unsaved captures")

        let clicked = Date()
        try snapper.wait(for: "Save All", role: kAXButtonRole).click()
        // Snapper takes the notice away when the last file is written.
        try waitFor("Save All to finish", timeout: 30) { noticeCount() == nil }
        stage.time("Save All", Date().timeIntervalSince(clicked))

        var files = stage.savedFiles
        try expect(files.count == 25, "Save All wrote \(files.count) files for 25 captures")
        var lost: [Int] = []
        for (index, area) in areas.enumerated() {
            let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
            let match = files.firstIndex { file in
                guard let pixels = Pixels(file: file) else { return false }
                return pixels.width == Int(area.width) * stage.scale && pixels.height == Int(area.height) * stage.scale
                    && pixels.mismatches(origin: origin, scale: stage.scale) == 0
            }
            if let match { files.remove(at: match) } else { lost.append(index + 1) }
        }
        try expect(lost.isEmpty, "No saved file matches capture \(lost.map(String.init).joined(separator: ", "))")
        stage.note("All 25 files match their captures")
    }
}
