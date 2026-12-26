import AppKit

extension Journey {
    /// Catches: the wrong window of two that overlap, a neighbour's or
    /// Snapper's pixels in the picture, a wrong size, a squeezed or missing
    /// shadow, and a shadow that stays when it is turned off.
    static let windowCapture = Journey(
        name: "window-capture", title: "Click one of two windows, with and without its shadow",
        settings: ["windowCaptureIncludeShadow": false]
    ) { stage in
        // The second window covers part of the first and reaches past its edge.
        let back = CGRect(x: 80, y: 90, width: 640, height: 480)
        let front = CGRect(x: 380, y: 300, width: 400, height: 304)

        func capture(clicking point: CGPoint) throws -> URL {
            let earlier = stage.savedFiles
            try stage.snapper.chooseFromMenu("Capture Window")
            try stage.waitForSelector()
            let clicked = Date()
            Input.click(point)
            let file = try stage.nextSavedFile(after: earlier)
            stage.time("Click to file", Date().timeIntervalSince(clicked))
            try stage.waitForSelectorToClose()
            return file
        }
        func expectShadow(_ file: URL, _ window: CGRect, what: String) throws {
            let picture = Pixels(file: file)!
            // The window is the only solid thing in the picture.
            var left = Int.max, right = -1, top = Int.max, bottom = -1, shadow = 0, bright = 0
            for y in 0..<picture.height {
                for x in 0..<picture.width {
                    let pixel = picture.rgba(x: x, y: y)
                    if pixel.a == 255 {
                        (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
                    } else if pixel.a > 0 {
                        shadow += 1
                        if max(pixel.r, pixel.g, pixel.b) > 40 { bright += 1 }
                    }
                }
            }
            try expect(right >= 0, "\(what) has no solid pixels")
            let solid = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            stage.note("\(what): \(picture.width) × \(picture.height) px, window at \(left), \(top)")
            try stage.expectPage(Pixels(file: file, crop: solid)!, at: .zero, size: window.size, what: "The window in \(what.lowercased())")
            try expect(shadow > 1000 && bottom < picture.height - 1, "\(what) has no shadow")
            try expect(bright == 0, "\(what) has \(bright) pixels around the window that aren't shadow")
        }

        try stage.openPage(back)
        try stage.openPage(front)
        try stage.snapper.start()
        let plainBack = try capture(clicking: CGPoint(x: 200, y: 200))
        try stage.expectPage(Pixels(file: plainBack)!, at: .zero, size: back.size, what: "The back window without a shadow")
        let plainFront = try capture(clicking: CGPoint(x: 600, y: 450))
        try stage.expectPage(Pixels(file: plainFront)!, at: .zero, size: front.size, what: "The front window without a shadow")

        try stage.restartSnapper("windowCaptureIncludeShadow", true)
        try expectShadow(try capture(clicking: CGPoint(x: 200, y: 200)), back, what: "The back window's picture")
        try expectShadow(try capture(clicking: CGPoint(x: 600, y: 450)), front, what: "The front window's picture")
    }
}
