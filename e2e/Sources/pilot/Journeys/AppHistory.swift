import AppKit

extension Journey {
    /// Catches captures that go missing over a restart, search that misses
    /// text or app names, a picture that comes back smaller or different, and
    /// files left behind after a capture is removed.
    static let history = Journey(
        name: "history", title: "Find, reopen and remove captures after a restart"
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 100, y: 100, width: 500, height: 360)
        let words = CGRect(x: 100, y: 480, width: 500, height: 120)
        let area = CGRect(x: 131, y: 143, width: 397, height: 251)
        let desktop = CGRect(x: 640, y: 120, width: 200, height: 160)
        try snapper.start()
        try stage.openPage(page)
        try stage.openPage(words, text: ["Quarterly walrus report", "Total 4821"])

        // Two captures with a file: one of text, and one that shows no app.
        try stage.captureArea(words)
        let text = try stage.nextSavedFile(after: [])
        try stage.captureArea(desktop)
        _ = try stage.nextSavedFile(after: [text])
        try waitFor("History to read the text", timeout: 90) { snapper.capturesInHistory(reading: "walrus") == 1 }

        // And one without.
        try expect(snapper.quit(), "Snapper didn't quit")
        snapper.change(["saveToFile": false])
        try snapper.start()
        try stage.captureArea(area)
        try waitFor("History to keep the unsaved capture", timeout: 10) {
            snapper.historyPictures.filter { $0.hasPrefix("thumbnails/") }.count == 3
        }
        try expect(stage.savedFiles.count == 2, "Save to File is off, but there are \(stage.savedFiles.count) files, not 2")

        try expect(snapper.quit(), "Snapper didn't quit")
        try snapper.start()
        try stage.openHistory()
        try stage.expectHistory(3, "after a restart")
        try stage.searchHistory("walrus", finds: 1)
        _ = try snapper.wait(for: "\(Int(words.width) * stage.scale) × \(Int(words.height) * stage.scale) px")
        // The test pages belong to an app called pilot; the desktop to none.
        try stage.searchHistory("pilot", finds: 2)

        // The newest comes first: the one without a file.
        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        try stage.expectPage(stage.reopenNewestCapture(), at: origin, size: area.size, what: "The reopened capture")

        let before = snapper.historyPictures
        let originals = before.filter { $0.hasPrefix("originals/") }
        try expect(originals.count == 1, "History keeps \(originals.count) full-size copies, not one for the only unsaved capture")
        let removed = Set([originals.first!, originals.first!.replacingOccurrences(of: "originals/", with: "thumbnails/")])
        try stage.openHistory()
        try snapper.wait(for: "Capture actions").click()
        try snapper.wait(for: "Remove from History", role: kAXMenuItemRole).click()
        try stage.expectHistory(1, "once the newest is removed")
        guard (try? waitFor("the files to go") { snapper.historyPictures == before.subtracting(removed) }) != nil else {
            let left = snapper.historyPictures
            throw Failure("Removing a capture left \(left.intersection(removed).sorted()) and took \(before.subtracting(removed).subtracting(left).sorted())")
        }
        try expect(stage.savedFiles.count == 2, "Removing a capture from History touched the saved files")
        stage.note("Its full-size copy and thumbnail are gone, and nothing else")
    }
}
