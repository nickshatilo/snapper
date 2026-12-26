import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches a thumbnail that takes seconds, a capture that is dropped, and
    /// full-size pictures that stay in memory. Its limits are far above normal:
    /// the numbers are for reading, and only something broken fails.
    static let speedAndLongUse = Journey(
        name: "speed-and-long-use", title: "Take 200 captures, and time the first 30"
    ) { stage in
        let snapper = stage.snapper
        let screen = NSScreen.screens[0].frame
        var pressed = Date.distantPast
        func capture() {
            // Snapper takes two presses within a quarter of a second as one.
            Input.pause(max(0, 0.35 - Date().timeIntervalSince(pressed)))
            pressed = Date()
            Input.press(kVK_ANSI_3, [.maskCommand, .maskShift])
        }
        func waitForFile(_ number: Int) throws {
            // Snapper takes the next capture once this one has its file.
            try waitFor("capture \(number) to be saved", timeout: 10) { stage.savedFiles.count == number }
        }
        try snapper.start()
        try stage.openPage(screen, text: ["Snapper long use"])
        let before = memoryOfThisMac()
        func recordMemory(_ when: String) {
            stage.record("Snapper's memory \(when)", snapper.memory, unit: "MB")
            stage.record("The Mac's memory \(when), above the start", memoryOfThisMac() - before, unit: "MB")
        }
        recordMemory("before")

        var times: [Double] = [], fromPress: [Double] = []
        for number in 1...30 {
            // Watched from the side, as it can appear before the keys are up.
            var appeared: Date?
            let watching = DispatchGroup()
            DispatchQueue.global(qos: .userInteractive).async(group: watching) {
                _ = try? waitFor("thumbnail \(number)", timeout: 10) { snapper.thumbnails != nil }
                if snapper.thumbnails != nil { appeared = Date() }
            }
            capture()
            let released = Date()
            watching.wait()
            guard let appeared else { throw Failure("Waited 10 s for thumbnail \(number)") }
            times.append(max(0, appeared.timeIntervalSince(released)))
            fromPress.append(appeared.timeIntervalSince(pressed))
            try waitForFile(number)
            // Each thumbnail has to appear from nothing to be timed.
            let strip = snapper.thumbnails!
            Input.move(to: CGPoint(x: strip.midX, y: strip.minY + 70))
            try snapper.wait(for: "Dismiss", role: kAXButtonRole).click()
            try waitFor("thumbnail \(number) to go") { snapper.thumbnails == nil }
        }
        let sorted = times.sorted()
        stage.time("Letting go of the shortcut to thumbnail, median of 30", (sorted[14] + sorted[15]) / 2)
        stage.time("Letting go of the shortcut to thumbnail, slowest of 30", sorted[29])
        stage.time("Pressing the first key to thumbnail, median of 30", fromPress.sorted()[15])
        stage.time("Pressing the first key to thumbnail, slowest of 30", fromPress.max()!)
        recordMemory("after 30 captures")

        for number in 31...200 {
            capture()
            try waitForFile(number)
        }
        recordMemory("after 200 captures")
        stage.record("Captures read by then", Double(snapper.capturesInHistory(reading: "") ?? 0), unit: "of 200")
        try waitFor("History to hold all 200 captures") { snapper.capturesInHistory() == 200 }

        // Pictures wait in memory for their text to be read. Clearing History
        // gives that up, so what is left after it is never given back.
        try snapper.chooseFromMenu("Settings...")
        try snapper.wait(for: "History", role: kAXButtonRole).click()
        try snapper.wait(for: "Clear All History", role: kAXButtonRole).click()
        try snapper.wait(for: "Clear All", role: kAXButtonRole).click()
        try waitFor("History to be cleared", timeout: 15) { snapper.capturesInHistory() == 0 }
        let all = 200 * 4 * screen.width * screen.height * CGFloat(stage.scale * stage.scale) / 1_048_576
        let settled = (try? waitFor("the memory", timeout: 30) {
            max(snapper.memory, memoryOfThisMac() - before) < all * 0.75
        }) != nil
        recordMemory("once History is cleared")

        try expect(sorted[29] < 5, String(format: "The slowest of 30 thumbnails took %.1f s", sorted[29]))
        try expect(settled, String(format: "Memory stays up after 200 captures, as if most pictures (%.0f MB) are kept", all))
        let sizes = Set(try stage.savedFiles.suffix(3).map { file -> String in
            guard let pixels = Pixels(file: file) else { throw Failure("\(file.lastPathComponent) can't be read") }
            return "\(pixels.width) × \(pixels.height)"
        })
        try expect(sizes == ["\(Int(screen.width) * stage.scale) × \(Int(screen.height) * stage.scale)"], "The last captures are \(sizes)")
        // 200 pictures of the same page are no proof of anything.
        for file in stage.savedFiles.dropLast() { try? FileManager.default.removeItem(at: file) }
    }
}
