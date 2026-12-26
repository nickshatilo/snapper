import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

extension Journey {
    /// Catches: HEIC files that are another format inside, the wrong size or
    /// colours, shadows that turn solid, and a quality setting that is ignored.
    static let formatHEIC = Journey(
        name: "format-heic", title: "Save captures as HEIC",
        settings: ["imageFormat": "heic", "SUEnableAutomaticChecks": false]
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 100, y: 100, width: 800, height: 560)
        // On the page's 8 pt grid, so the middle of every cell is easy to find.
        let area = CGRect(x: 164, y: 188, width: 400, height: 304)
        let place = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        func waitForSelector() throws {
            try waitFor("the selector") {
                snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width && $0.layer > 1000 }
            }
            Input.pause(0.5)
        }
        func captureArea() throws {
            Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
            try waitForSelector()
            Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        }
        func expectHEIC(_ file: URL) throws {
            let type = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
            try expect(file.pathExtension == "heic" && type == UTType.heic.identifier, "\(file.lastPathComponent) is \(type ?? "no picture")")
        }
        /// Compression blends colours where two cells meet, so ask their middles.
        func expectArea(_ file: URL) throws {
            try expectHEIC(file)
            let pixels = try stage.pixels(of: file), cell = Pattern.cell * stage.scale
            let size = CGSize(width: pixels.width, height: pixels.height)
            try expect(size == CGSize(width: area.width * CGFloat(stage.scale), height: area.height * CGFloat(stage.scale)), "The picture is \(size)")
            var wrong = 0
            let columns = pixels.width / cell, rows = pixels.height / cell
            for row in 0..<rows {
                for column in 0..<columns {
                    let found = pixels.bits(x: column * cell + cell / 2, y: row * cell + cell / 2)
                    if found != Pattern.bits(column: column + Int(place.x) / Pattern.cell, row: row + Int(place.y) / Pattern.cell) { wrong += 1 }
                }
            }
            try expect(wrong == 0, "\(wrong) of \(rows * columns) cells have the wrong colour")
        }
        func restart(_ settings: [String: Any]) throws {
            try expect(snapper.quit(), "Snapper didn't quit")
            for (key, value) in settings {
                CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, Snapper.bundleID as CFString)
            }
            CFPreferencesAppSynchronize(Snapper.bundleID as CFString)
            try snapper.start()
        }
        func bytes(_ file: URL) throws -> Int { try Data(contentsOf: file).count }

        try snapper.start()
        try stage.openPage(page, shadow: true)
        try captureArea()
        let fine = try stage.nextSavedFile(after: [])
        try expectArea(fine)
        stage.note("An area was saved as HEIC with the right colours")

        var earlier = stage.savedFiles
        try snapper.chooseFromMenu("Capture Window")
        try waitForSelector()
        Input.click(CGPoint(x: 300, y: 300))
        let window = try stage.nextSavedFile(after: earlier)
        try expectHEIC(window)
        let picture = try stage.pixels(of: window)
        var soft = 0, bright = 0, solid = 0
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                let pixel = picture.rgba(x: x, y: y)
                if pixel.a > 250 { solid += 1 }
                // Leaves out the blend right at the window's edge.
                if (3..<200).contains(pixel.a) {
                    soft += 1
                    if max(pixel.r, pixel.g, pixel.b) > 60 { bright += 1 }
                }
            }
        }
        let expected = Int(page.width * page.height) * stage.scale * stage.scale
        stage.note("The window's picture has \(solid) solid and \(soft) see-through pixels")
        try expect(abs(solid - expected) < expected / 100, "\(solid) pixels are solid, not the window's \(expected)")
        try expect(soft > 1000 && picture.rgba(x: 0, y: 0).a < 10, "The shadow isn't see-through")
        try expect(bright * 50 < soft, "\(bright) of the shadow's pixels aren't dark")

        try restart(["jpegQuality": 0.1])
        earlier = stage.savedFiles
        try captureArea()
        let small = try stage.nextSavedFile(after: earlier)
        try expectHEIC(small)
        let sizes = (try bytes(fine), try bytes(small))
        stage.note("\(sizes.0) bytes at 90%, \(sizes.1) at 10%")
        try expect(sizes.1 * 10 < sizes.0 * 9, "The quality setting made no difference")

        // Saved by hand, the name decides.
        try restart(["saveToFile": false, "imageFormat": "png", "jpegQuality": 0.9])
        earlier = stage.savedFiles
        try captureArea()
        try waitFor("the thumbnail", timeout: 10) { snapper.thumbnails != nil }
        // Its buttons show only under the mouse.
        Input.pause(0.5)
        Input.move(to: CGPoint(x: snapper.thumbnails!.midX, y: snapper.thumbnails!.midY))
        try snapper.wait(for: "Save…", role: kAXButtonRole).click()
        _ = try snapper.wait(for: "Cancel", role: kAXButtonRole, timeout: 10)
        Input.pause(0.5)
        Input.press(kVK_ANSI_G, [.maskCommand, .maskShift])
        Input.pause(1)
        Input.type(stage.captures.path)
        Input.pause(0.5)
        Input.press(kVK_Return)
        Input.pause(1)
        Input.press(kVK_ANSI_A, .maskCommand)
        Input.type("by hand.heic")
        Input.press(kVK_Return)
        let named = try stage.nextSavedFile(after: earlier, timeout: 15)
        try expect(named.lastPathComponent == "by hand.heic", "It was saved as \(named.lastPathComponent)")
        try expectArea(named)
        stage.note("Save… wrote HEIC for a name ending in .heic")
    }
}
