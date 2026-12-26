import AppKit

extension Journey {
    /// Catches a capture that is lost, or survives only as a thumbnail, when
    /// Snapper quits while it is still being kept.
    static let quitKeepsCaptures = Journey(
        name: "quit-keeps-captures", title: "Quit right after a capture without a file, and get it back",
        settings: ["saveToFile": false]
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 100, y: 100, width: 800, height: 560)
        // Nearly the whole page, so keeping it takes longer than showing it.
        let area = CGRect(x: 117, y: 111, width: 763, height: 531)
        try snapper.start()
        try stage.openPage(page)
        try stage.captureArea(area)
        try waitFor("the thumbnail", timeout: 10) { snapper.thumbnails != nil }
        let quitting = Date()
        try expect(snapper.quit(timeout: 15), "Snapper didn't quit within 15 s of a capture")
        stage.time("Quit right after a capture", Date().timeIntervalSince(quitting))
        try expect(stage.savedFiles.isEmpty, "Save to File is off, but there is a file")

        try snapper.start()
        try stage.openHistory()
        try stage.expectHistory(1, "after quitting at once")
        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        try stage.expectPage(stage.reopenNewestCapture(), at: origin, size: area.size, what: "The reopened capture")
    }

    /// Catches a quit that silently loses a capture no folder would take, and
    /// a Cancel that quits anyway or drops it.
    static let quitAsksFirst = Journey(
        name: "quit-asks-first", title: "Quit with a capture that couldn't be saved anywhere, and change your mind"
    ) { stage in
        let snapper = stage.snapper
        let originals = Snapper.support.appendingPathComponent("History/originals")
        let files = FileManager.default
        try files.createDirectory(at: originals, withIntermediateDirectories: true)
        func allowWriting(_ allowed: Bool) throws {
            for folder in [stage.captures, originals] {
                try files.setAttributes([.posixPermissions: allowed ? 0o755 : 0o555], ofItemAtPath: folder.path)
            }
        }
        try allowWriting(false)
        defer { try? allowWriting(true) }

        let page = CGRect(x: 100, y: 100, width: 500, height: 360)
        let area = CGRect(x: 131, y: 143, width: 397, height: 251)
        try snapper.start()
        try stage.openPage(page)
        try stage.captureArea(area)
        try snapper.waitForAlert("Couldn't Save Screenshot", timeout: 10)
        try snapper.wait(for: "OK", role: kAXButtonRole).click()
        try waitFor("the alert to close") { snapper.find("Couldn't Save Screenshot") == nil }
        try expect(stage.savedFiles.isEmpty && !snapper.historyPictures.contains { $0.hasPrefix("originals/") }, "The capture was saved after all")

        let process = snapper.process
        process?.terminate()
        guard (try? snapper.wait(for: "1 capture isn’t saved")) != nil else {
            throw Failure(snapper.process == nil ? "Snapper quit and lost the only copy without asking" : "Snapper neither quit nor asked")
        }
        stage.note("Snapper asked before losing the capture")
        try snapper.waitForAlert("1 capture isn’t saved")
        try snapper.wait(for: "Cancel", role: kAXButtonRole).click()
        try waitFor("the question to close") { snapper.find("1 capture isn’t saved") == nil }

        guard process?.isTerminated == false, let strip = snapper.thumbnails else {
            throw Failure("The capture's thumbnail is gone after Cancel")
        }
        // Below the buttons that appear under the pointer.
        Input.click(CGPoint(x: strip.midX, y: strip.midY + 30))
        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        try stage.expectPage(stage.copyFromEditor(), at: origin, size: area.size, what: "The capture after Cancel")
    }
}
