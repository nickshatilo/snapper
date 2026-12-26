import AppKit
import Carbon.HIToolbox

/// Catches: marks, crops or covers that are lost, moved or see-through in the
/// saved file, a wrong crop size, and an editor that changes the original.
extension Journey {
    static let editAndSave = Journey(
        name: "edit-and-save", title: "Mark, crop and cover a capture, then save it",
        // One pixel per point, so the editor shows it at 100% on any display.
        settings: ["retina2x": false]
    ) { stage in
        let snapper = stage.snapper
        let page = CGRect(x: 100, y: 100, width: 800, height: 560)
        let area = CGRect(x: 160, y: 180, width: 420, height: 300)
        let note = CGRect(x: 240, y: 300, width: 260, height: 64)
        let secret = ["4829", "1736"]
        // Places in the capture, counting from its top left corner.
        let secretBox = note.offsetBy(dx: -area.minX, dy: -area.minY)
        let mark = CGRect(x: 60, y: 58, width: 290, height: 40)
        let crop = CGRect(x: 40, y: 40, width: 340, height: 210)
        let cover = secretBox.insetBy(dx: -6, dy: -6)

        /// Where the pattern of a picture's top left corner is on the page.
        let captured = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        let cropped = CGPoint(x: captured.x + crop.minX, y: captured.y + crop.minY)
        func inCrop(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -crop.minX, dy: -crop.minY) }

        try snapper.start()
        try stage.openPage(page)
        try stage.openPage(note, text: ["Card \(secret.joined(separator: " "))"])
        try stage.captureAndCopyArea(area)
        let original = try stage.nextSavedFile(after: [])
        let before = try stage.pixels(of: original)
        try expect(before.width == Int(area.width) && before.height == Int(area.height), "The capture is \(before.width) × \(before.height) px")
        let untouched = before.wrongPixels(origin: captured, except: [secretBox])
        try expect(untouched == 0, "The capture has \(untouched) pixels wrong before any editing")
        // Without this, a recogniser that reads nothing would pass the cover.
        let readable = try readText(in: original)
        try expect(secret.allSatisfy(readable.contains), "The text can't be read even before covering it: “\(readable)”")
        stage.note("The capture matches the page and its text is readable")

        Input.click(try stage.newestThumbnail())
        let window = try snapper.wait(for: "Annotation Editor", role: kAXWindowRole, timeout: 10)

        /// Where the editor shows the picture, found by its pixels.
        func findPicture(size: CGSize, origin: CGPoint, except: [CGRect]) throws -> CGPoint {
            var found: CGPoint?
            try waitFor("the editor to show the \(Int(size.width)) × \(Int(size.height)) picture", timeout: 10) {
                // Between the title bar and the tools.
                let canvas = CGRect(
                    x: window.frame.minX, y: window.frame.minY + 44,
                    width: window.frame.width, height: window.frame.height - 108
                )
                let middle = CGPoint(x: (canvas.midX - size.width / 2).rounded(), y: (canvas.midY - size.height / 2).rounded())
                found = try? stage.screenPicture("editor").findPicture(
                    size: size, origin: origin, near: middle, scale: stage.scale, except: except
                )
                return found != nil
            }
            return found!
        }
        func drag(_ rect: CGRect, in corner: CGPoint) {
            Input.drag(
                from: CGPoint(x: corner.x + rect.minX, y: corner.y + rect.minY),
                to: CGPoint(x: corner.x + rect.maxX, y: corner.y + rect.maxY)
            )
        }

        var corner = try findPicture(size: area.size, origin: captured, except: [secretBox])
        stage.note("The editor shows the capture at \(corner)")
        try snapper.wait(for: "Rectangle", role: kAXButtonRole).click()
        drag(mark, in: corner)
        try waitFor("the rectangle to become undoable") { snapper.find("Undo", role: kAXButtonRole)?.isEnabled == true }

        Input.press(kVK_ANSI_C)
        let apply = try snapper.wait(for: "Apply crop", role: kAXButtonRole)
        drag(crop, in: corner)
        _ = try snapper.wait(for: "\(Int(crop.width)) × \(Int(crop.height))", role: kAXStaticTextRole)
        apply.click()
        try waitFor("the crop to be applied") { snapper.find("Apply crop", role: kAXButtonRole) == nil }

        corner = try findPicture(size: crop.size, origin: cropped, except: [inCrop(secretBox), inCrop(mark).insetBy(dx: -4, dy: -4)])
        try snapper.wait(for: "Solid cover", role: kAXButtonRole).click()
        drag(inCrop(cover), in: corner)
        try waitFor("the cover to appear") {
            guard let screen = try? stage.screenPicture("editor") else { return false }
            let middle = CGPoint(x: corner.x + inCrop(cover).midX, y: corner.y + inCrop(cover).midY)
            // Dark is enough here. Whether it is solid is for the file to say.
            return screen.isBlack(CGRect(x: middle.x - 20, y: middle.y - 5, width: 40, height: 10).scaled(by: stage.scale), upTo: 60)
        }

        Input.press(kVK_ANSI_S, .maskCommand)
        let saved = try stage.nextSavedFile(after: [original])
        let after = try stage.pixels(of: saved)
        try expect(
            after.width == Int(crop.width) && after.height == Int(crop.height),
            "The saved file is \(after.width) × \(after.height) px, not the crop's \(Int(crop.width)) × \(Int(crop.height))"
        )
        stage.note("The saved file has the crop's size")

        // The cover first: a see-through one is the worst way to be wrong.
        let hidden = inCrop(cover)
        try expect(after.isBlack(hidden), "The cover isn't solid black in the saved file, so what is under it can be recovered")
        let leaked = try readText(in: saved)
        try expect(!secret.contains(where: leaked.contains), "The covered text can still be read in the saved file: “\(leaked)”")
        stage.note("The covered text is gone from the saved file")

        let missing = after.missingOutline(inCrop(mark))
        try expect(missing == 0, "The rectangle is missing or moved in the saved file: \(missing) of its pixels aren't red")
        let line = inCrop(mark).insetBy(dx: -3, dy: -3), inside = inCrop(mark).insetBy(dx: 3, dy: 3)
        let changed = after.wrongPixels(origin: cropped, except: [hidden], line: (line, inside))
        try expect(changed == 0, "\(changed) pixels away from the marks no longer match the page")
        stage.note("The rectangle is in place and every other pixel matches the page")

        let kept = Pixels(file: original)?.wrongPixels(origin: captured, except: [secretBox])
        try expect(kept == 0, "Saving the edit changed the original capture")
    }
}

extension CGRect {
    func scaled(by scale: Int) -> CGRect { applying(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))) }

    fileprivate func holds(_ x: Int, _ y: Int) -> Bool {
        CGFloat(x) >= minX && CGFloat(x) < maxX && CGFloat(y) >= minY && CGFloat(y) < maxY
    }
}

extension Pixels {
    /// How many pixels differ from the page, leaving out some places and the
    /// ring between two rectangles. One pixel per point.
    func wrongPixels(origin: CGPoint, except: [CGRect], line: (outer: CGRect, inner: CGRect)? = nil) -> Int {
        var count = 0
        for y in 0..<height {
            for x in 0..<width where !except.contains(where: { $0.holds(x, y) }) {
                if let line, line.outer.holds(x, y), !line.inner.holds(x, y) { continue }
                let column = (Int(origin.x) + x) / Pattern.cell, row = (Int(origin.y) + y) / Pattern.cell
                if bits(x: x, y: y) != Pattern.bits(column: column, row: row) { count += 1 }
            }
        }
        return count
    }

    /// Whether every pixel is black, with nothing showing through.
    func isBlack(_ rect: CGRect, upTo limit: Int = 2) -> Bool {
        for y in max(0, Int(rect.minY))..<min(height, Int(rect.maxY)) {
            for x in max(0, Int(rect.minX))..<min(width, Int(rect.maxX)) {
                let pixel = rgba(x: x, y: y)
                if max(pixel.r, pixel.g, pixel.b) > limit || pixel.a != 255 { return false }
            }
        }
        return true
    }

    /// How many pixels along a rectangle's edges aren't Snapper's red, which
    /// is brighter than any colour on the page.
    func missingOutline(_ rect: CGRect) -> Int {
        func isRed(_ x: Int, _ y: Int) -> Bool {
            let pixel = rgba(x: x, y: y)
            return pixel.r > 235 && pixel.g < 110 && pixel.b < 110
        }
        var missing = 0
        for x in Int(rect.minX)..<Int(rect.maxX) {
            for y in [Int(rect.minY), Int(rect.maxY) - 1] where !isRed(x, y) { missing += 1 }
        }
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in [Int(rect.minX), Int(rect.maxX) - 1] where !isRed(x, y) { missing += 1 }
        }
        return missing
    }

    /// Where on the screen, in points, a picture of the page is shown at 100%.
    func findPicture(size: CGSize, origin: CGPoint, near: CGPoint, scale: Int, except: [CGRect], reach: Int = 24) -> CGPoint? {
        func matches(_ corner: CGPoint) -> Bool {
            var checked = 0, wrong = 0
            for y in stride(from: 0, to: Int(size.height), by: 7) {
                for x in stride(from: 0, to: Int(size.width), by: 7) where !except.contains(where: { $0.holds(x, y) }) {
                    let across = (Int(corner.x) + x) * scale + scale / 2, down = (Int(corner.y) + y) * scale + scale / 2
                    guard across >= 0, across < width, down >= 0, down < height else { return false }
                    checked += 1
                    let column = (Int(origin.x) + x) / Pattern.cell, row = (Int(origin.y) + y) / Pattern.cell
                    if bits(x: across, y: down) != Pattern.bits(column: column, row: row) { wrong += 1 }
                }
            }
            return checked > 0 && wrong * 50 < checked
        }
        for distance in 0...reach {
            for dy in -distance...distance {
                for dx in -distance...distance where max(abs(dx), abs(dy)) == distance {
                    let corner = CGPoint(x: near.x + CGFloat(dx), y: near.y + CGFloat(dy))
                    if matches(corner) { return corner }
                }
            }
        }
        return nil
    }
}
