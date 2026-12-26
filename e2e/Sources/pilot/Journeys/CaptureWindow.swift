import AppKit

extension Journey {
    private static let back = CGRect(x: 80, y: 90, width: 640, height: 480)
    // Covers part of the other one and reaches past its edge.
    private static let front = CGRect(x: 380, y: 300, width: 400, height: 304)

    /// Catches: the wrong window of two that overlap, a neighbour's or
    /// Snapper's pixels in the picture, a wrong size, a squeezed or cut off
    /// shadow, a shadow that stays when it is turned off, and a cursor that
    /// changes the size.
    static let windowCapture = Journey(
        name: "window-capture", title: "Click one of two windows, with and without its shadow",
        settings: ["windowCaptureIncludeShadow": false]
    ) { stage in
        // Where a cursor reaches past the window.
        let corners = [CGPoint(x: front.maxX - 3, y: front.maxY - 3), CGPoint(x: front.minX + 3, y: front.minY + 3)]
        try stage.openPage(back, shadow: true)
        try stage.openPage(front, shadow: true)
        try stage.snapper.start()
        let plainBack = try stage.captureWindow(clicking: CGPoint(x: 200, y: 200))
        try stage.expectPage(Pixels(file: plainBack)!, at: .zero, size: back.size, what: "The back window without a shadow")
        let plainFront = try stage.captureWindow(clicking: CGPoint(x: 600, y: 450))
        try stage.expectPage(Pixels(file: plainFront)!, at: .zero, size: front.size, what: "The front window without a shadow")

        try stage.restartSnapper("windowCaptureIncludeShadow", true)
        try stage.expectShadow(try stage.captureWindow(clicking: CGPoint(x: 200, y: 200)), back, what: "The back window's picture")
        try stage.expectShadow(try stage.captureWindow(clicking: CGPoint(x: 600, y: 450)), front, what: "The front window's picture")

        try stage.restartSnapper("includeCursor", true)
        for corner in corners {
            try stage.expectShadow(try stage.captureWindow(clicking: corner), front, cursor: corner, what: "The picture with the cursor")
        }
        try stage.restartSnapper("windowCaptureIncludeShadow", false)
        for corner in corners {
            guard let plain = Pixels(file: try stage.captureWindow(clicking: corner)) else { throw Failure("The picture can't be read") }
            try expect(
                plain.width == Int(front.width) * stage.scale && plain.height == Int(front.height) * stage.scale,
                "The picture with the cursor and no shadow is \(plain.width) × \(plain.height) px"
            )
            // Room for the whole cursor, and far less than a page that moved.
            let wrong = plain.mismatches(origin: .zero, scale: stage.scale)
            stage.note("With the cursor and no shadow, \(wrong) pixels aren't the page")
            try expect((1...600 * stage.scale * stage.scale).contains(wrong), "The picture with the cursor and no shadow has \(wrong) wrong pixels")
        }
    }

    /// Catches: a shadow measured wrong for the windows where that is hardest.
    static let windowShadow = Journey(
        name: "window-shadow", title: "Capture tiny, whole-screen, ordinary and Retina windows with their shadow",
        settings: ["windowCaptureIncludeShadow": true]
    ) { stage in
        try stage.snapper.start()

        let tiny = CGRect(x: 120, y: 140, width: 56, height: 52)
        try stage.openPage(tiny, shadow: true)
        try stage.expectShadow(try stage.captureWindow(clicking: CGPoint(x: 140, y: 160)), tiny, what: "The tiny window's picture")

        // Another app's window, with a title bar and round corners.
        let page = stage.folder.appendingPathComponent("page.txt")
        try "An ordinary window".write(to: page, atomically: true, encoding: .utf8)
        func editor() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first { !$0.isTerminated }
        }
        stage.whenDone { editor()?.forceTerminate() }
        try Shell.run("/usr/bin/open", ["-a", "TextEdit", page.path])
        var window: CGRect?
        try waitFor("TextEdit's window", timeout: 20) {
            let now = editor().flatMap { stage.windows(of: $0.processIdentifier).first?.frame }
            defer { window = now }
            Input.pause(0.3)
            return now != nil && now == window
        }
        let point = CGPoint(x: window!.midX.rounded(), y: window!.midY.rounded())
        let shadow = try stage.captureWindow(clicking: point)
        try stage.restartSnapper("windowCaptureIncludeShadow", false)
        try stage.expectInside(shadow, try stage.captureWindow(clicking: point), what: "The ordinary window's picture")

        try stage.restartSnapper("windowCaptureIncludeShadow", true)
        try stage.openPage(stage.screen, shadow: true)
        let middle = CGPoint(x: stage.screen.midX.rounded(), y: stage.screen.midY.rounded())
        try stage.expectShadow(try stage.captureWindow(clicking: middle), stage.screen, what: "The whole-screen window's picture")

        // Last, as it becomes the main display. It goes away with the journey.
        guard let retina = RetinaDisplay(stage) else { return stage.note("NOT CHECKED: this Mac refuses a Retina display") }
        stage.whenDone { _ = retina }
        let page2x = CGRect(x: 200, y: 150, width: 400, height: 304)
        try stage.openPage(page2x, shadow: true)
        // Some Macs go back to their own display, unnoticed by this process.
        let seen = stage.folder.appendingPathComponent("retina.png")
        try Shell.run("/usr/sbin/screencapture", ["-x", seen.path])
        guard Pixels(file: seen)?.width == 2560 else { return stage.note("NOT CHECKED: this Mac doesn't keep a Retina display as its main one") }
        let file = try stage.captureWindow(clicking: CGPoint(x: page2x.midX, y: page2x.midY))
        try stage.expectShadow(file, page2x, scale: 2, what: "The Retina window's picture")

        try stage.restartSnapper("includeCursor", true)
        let corner = CGPoint(x: page2x.maxX - 3, y: page2x.maxY - 3)
        try stage.expectShadow(
            try stage.captureWindow(clicking: corner), page2x, scale: 2, cursor: corner, what: "The Retina picture with the cursor"
        )
    }
}

private extension Stage {
    func captureWindow(clicking point: CGPoint) throws -> URL {
        let earlier = savedFiles
        try snapper.chooseFromMenu("Capture Window")
        try waitForSelector()
        let clicked = Date()
        Input.click(point)
        let file = try nextSavedFile(after: earlier)
        time("Click to file", Date().timeIntervalSince(clicked))
        try waitForSelectorToClose()
        return file
    }

    func windows(of pid: pid_t? = nil) -> [(id: CGWindowID, frame: CGRect)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return (list ?? []).compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0, pid == nil || info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (id, frame)
        }
    }

    /// Fails unless the picture is the page exactly, with nothing but shadow
    /// around it, and the same as the picture macOS itself makes of it.
    func expectShadow(_ file: URL, _ window: CGRect, scale: Int? = nil, cursor: CGPoint? = nil, what: String) throws {
        let scale = scale ?? self.scale
        guard let picture = Pixels(file: file) else { throw Failure("\(what) can't be read") }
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
        note("\(what): \(picture.width) × \(picture.height) px, window at \(left), \(top)")
        if cursor == nil {
            let solid = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            guard let page = Pixels(file: file, crop: solid) else { throw Failure("\(what) can't be read") }
            try expect(
                page.width == Int(window.width) * scale && page.height == Int(window.height) * scale,
                "The window in \(what.lowercased()) is \(page.width) × \(page.height) px, not \(Int(window.width) * scale) × \(Int(window.height) * scale)"
            )
            let wrong = page.mismatches(origin: .zero, scale: scale)
            try expect(wrong == 0, "The window in \(what.lowercased()) has \(wrong) wrong pixels")
            try expect(shadow > 1000 && bottom < picture.height - 1, "\(what) has no shadow")
            try expect(bright == 0, "\(what) has \(bright) pixels around the window that aren't shadow")
        }

        guard let id = windows().first(where: { $0.frame == window })?.id else { throw Failure("\(what): its window is gone") }
        let reference = folder.appendingPathComponent("system.png")
        try Shell.run("/usr/sbin/screencapture", ["-x", "-l\(id)", reference.path])
        guard let system = Pixels(file: reference) else { throw Failure("macOS made no picture of the window") }
        try expect(
            picture.width == system.width && picture.height == system.height,
            "\(what) is \(picture.width) × \(picture.height) px, but macOS makes it \(system.width) × \(system.height)"
        )
        let near = cursor.map { point -> CGRect in
            let edge = CGFloat(system.width - Int(window.width) * scale) / 2
            let x = (point.x - window.minX) * CGFloat(scale) + edge, y = (point.y - window.minY) * CGFloat(scale) + edge
            let reach = CGFloat(40 * scale)
            return CGRect(x: x - reach, y: y - reach, width: 2 * reach, height: 2 * reach)
        }
        var drawn = 0, wrong = 0
        for y in 0..<picture.height {
            for x in 0..<picture.width {
                let ours = picture.rgba(x: x, y: y), theirs = system.rgba(x: x, y: y)
                guard max(abs(ours.r - theirs.r), abs(ours.g - theirs.g), abs(ours.b - theirs.b), abs(ours.a - theirs.a)) > 6 else { continue }
                if near?.contains(CGPoint(x: x, y: y)) == true { drawn += 1 } else { wrong += 1 }
            }
        }
        try expect(wrong == 0, "\(what) has \(wrong) pixels unlike macOS's own picture")
        try expect(cursor == nil || drawn > 20, "\(what) has no cursor")
        note("\(what): the same as macOS's own picture\(cursor == nil ? "" : ", but for the cursor")")
    }

    /// Fails unless one picture shows the window of the other at the same size,
    /// with an equal margin on both sides.
    func expectInside(_ file: URL, _ plain: URL, what: String) throws {
        guard let picture = Pixels(file: file), let window = Pixels(file: plain) else { throw Failure("\(what) can't be read") }
        let extra = picture.width - window.width
        note("\(what): \(picture.width) × \(picture.height) px, the window \(window.width) × \(window.height)")
        try expect(extra > 20 && extra == picture.height - window.height, "\(what) has \(extra) and \(picture.height - window.height) px of shadow")
        // The shadow hangs down, so the window is a little above the middle.
        let fewest = (0...extra / 2).map { top -> Int in
            var wrong = 0
            for y in stride(from: 0, to: window.height, by: 3) {
                for x in stride(from: 0, to: window.width, by: 3) {
                    let a = window.rgba(x: x, y: y), b = picture.rgba(x: x + extra / 2, y: y + top)
                    if a.a == 255, max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) > 6 { wrong += 1 }
                }
            }
            return wrong
        }.min()!
        // The text cursor blinks.
        try expect(fewest < 60, "\(what) isn't the window at its own size: \(fewest) pixels differ")
    }
}

/// A 2x display that exists only in software, as none of GitHub's Macs has a
/// Retina one. macOS has no public way to add one.
private final class RetinaDisplay {
    private let display: NSObject

    init?(_ stage: Stage) {
        guard let descriptorType = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let settingsType = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeType: AnyClass = NSClassFromString("CGVirtualDisplayMode"),
              let displayType: AnyClass = NSClassFromString("CGVirtualDisplay") else { return nil }

        func create(_ type: AnyClass) -> NSObject? { (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject }
        let descriptor = descriptorType.init()
        let values: [String: Any] = [
            "queue": DispatchQueue.global(), "name": "Pilot", "maxPixelsWide": 2560, "maxPixelsHigh": 1600,
            "productID": 1, "vendorID": 1, "serialNum": 1, "sizeInMillimeters": NSSize(width: 300, height: 190),
        ]
        values.forEach { descriptor.setValue($1, forKey: $0) }

        typealias InitMode = @convention(c) (NSObject, Selector, UInt32, UInt32, Double) -> NSObject?
        let initMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard let blank = create(modeType), blank.responds(to: initMode), let made = blank.method(for: initMode),
              let mode = unsafeBitCast(made, to: InitMode.self)(blank, initMode, 1280, 800, 60) else { return nil }
        let settings = settingsType.init()
        settings.setValue(1, forKey: "hiDPI")
        settings.setValue([mode], forKey: "modes")

        let initDisplay = NSSelectorFromString("initWithDescriptor:")
        guard let display = create(displayType)?.perform(initDisplay, with: descriptor)?.takeUnretainedValue() as? NSObject,
              display.perform(NSSelectorFromString("applySettings:"), with: settings) != nil,
              let id = display.value(forKey: "displayID") as? CGDirectDisplayID else { return nil }
        self.display = display

        // It can start in a mode of one pixel per point.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        func isReady() -> Bool {
            // Displays change only while events are handled.
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            guard let mode = CGDisplayCopyDisplayMode(id) else { return false }
            if mode.pixelWidth == 2 * mode.width { return CGMainDisplayID() == id }
            let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
            if let retina = modes.first(where: { $0.pixelWidth == 2 * $0.width && $0.width == 1280 }) {
                CGDisplaySetDisplayMode(id, retina, nil)
            }
            return false
        }
        let old = CGMainDisplayID()
        _ = try? waitFor("the new display", timeout: 5) { CGDisplayCopyDisplayMode(id) != nil }
        // Some Macs make their own display the main one again a moment later.
        for _ in 0..<3 {
            var change: CGDisplayConfigRef?
            CGBeginDisplayConfiguration(&change)
            CGConfigureDisplayOrigin(change, id, 0, 0)
            CGConfigureDisplayOrigin(change, old, 1280, 0)
            CGCompleteDisplayConfiguration(change, .forSession)
            guard (try? waitFor("the Retina display", timeout: 6, isReady)) != nil else { continue }
            // The menu bar has to move there too.
            Input.pause(2)
            if isReady() { return }
        }
        let last = CGDisplayCopyDisplayMode(id)
        stage.note("The new display is \(last.map { "\($0.width) × \($0.height) pt, \($0.pixelWidth) px wide" } ?? "missing")\(CGMainDisplayID() == id ? "" : ", and not the main one")")
        return nil
    }
}
