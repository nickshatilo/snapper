import AppKit

extension Journey {
    /// Catches setup that doesn't appear, can't be finished, comes back, or
    /// leaves Snapper unable to capture. The permissions were granted before
    /// Snapper started, so this can't see what a person sees while granting.
    static let firstLaunch = Journey(name: "first-launch", title: "Finish setup on a new Mac, then capture") { stage in
        let snapper = stage.snapper
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        func pictures() -> Set<URL> {
            let files = (try? FileManager.default.contentsOfDirectory(at: desktop, includingPropertiesForKeys: nil)) ?? []
            return Set(files.filter { $0.pathExtension == "png" })
        }
        try snapper.reset(settings: [:])

        try snapper.start()
        _ = try snapper.wait(for: "Set up Snapper")
        stage.note("Setup appeared. Its permissions were granted in advance, not by this journey")
        // It says “Continue Anyway” while a permission is missing.
        try snapper.wait(for: "Continue", role: kAXButtonRole).click()
        _ = try snapper.wait(for: "Your shortcuts")
        // Newer versions invite a first capture before setup can be finished.
        if snapper.find("Finish Setup", role: kAXButtonRole) == nil {
            try snapper.wait(for: "Continue", role: kAXButtonRole).click()
        }
        try snapper.wait(for: "Finish Setup", role: kAXButtonRole).click()
        try waitFor("setup to close") { snapper.find("Welcome to Snapper", role: kAXWindowRole) == nil }
        stage.note("Setup is finished")

        let page = CGRect(x: 100, y: 100, width: 500, height: 360)
        let area = CGRect(x: 131, y: 143, width: 397, height: 251)
        try stage.openPage(page)
        // Without settings, captures go to the Desktop.
        let before = pictures()
        try stage.captureArea(area)
        try waitFor("the first thumbnail", timeout: 10) { snapper.thumbnails != nil }
        var saved: URL?
        try waitFor("a capture on the Desktop", timeout: 10) {
            saved = pictures().subtracting(before).first { Pixels(file: $0) != nil }
            return saved != nil
        }
        defer { try? FileManager.default.removeItem(at: saved!) }
        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        try stage.expectPage(stage.pixels(of: saved!), at: origin, size: area.size, what: "The first capture")

        try expect(snapper.quit(), "Snapper didn't quit")
        try snapper.start()
        try expect(snapper.find("Welcome to Snapper", role: kAXWindowRole) == nil, "Setup came back after it was finished")
        stage.note("Setup didn't come back")
    }
}
