import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches a locked pin that blocks the app below it, can't be grabbed or
    /// unlocked again, or an unlocked one that lets clicks through.
    static let pinsClickThrough = Journey(name: "pins-click-through", title: "Use the app below a locked pin, then get the pin back") { stage in
        let snapper = stage.snapper
        let screen = NSScreen.screens[0].frame
        let file = stage.folder.appendingPathComponent("below.txt")
        let below = Process()
        below.executableURL = Bundle.main.executableURL
        // Pins appear in the middle of the screen.
        let page = CGRect(x: screen.midX - 300, y: screen.midY - 230, width: 600, height: 460)
        below.arguments = ["below", "\(Int(page.minX)),\(Int(page.minY)),600,460", file.path]
        func reached() -> (clicks: Int, scroll: Int) {
            let numbers = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: " ").compactMap { Int($0) }
            return numbers.count == 2 ? (numbers[0], numbers[1]) : (-1, -1)
        }
        func pin() -> (frame: CGRect, alpha: Double)? {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            for info in list where info[kCGWindowOwnerPID as String] as? pid_t == snapper.process?.processIdentifier {
                guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.floatingWindow)),
                      let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds), frame.size == CGSize(width: 200, height: 152) else { continue }
                return (frame, info[kCGWindowAlpha as String] as? Double ?? 1)
            }
            return nil
        }
        /// Low in the pin, away from its lock button and invisible title bar.
        func grip() throws -> CGPoint {
            guard let frame = pin()?.frame else { throw Failure("The pin is gone") }
            return CGPoint(x: frame.midX.rounded(), y: (frame.maxY - 40).rounded())
        }
        func expectClickBelow(_ why: String) throws {
            let before = reached().clicks
            Input.click(try grip())
            try waitFor("a click to reach the app below \(why)", timeout: 3) { reached().clicks == before + 1 }
        }
        func expectNoClickBelow(_ why: String) throws {
            let before = reached().clicks
            Input.click(try grip())
            Input.pause(0.5)
            try expect(reached().clicks == before, "A click went through \(why)")
        }
        func choose(_ item: String, holding flags: CGEventFlags = []) throws {
            Hand.rightClick(try grip(), flags)
            try snapper.wait(for: item, role: kAXMenuItemRole).click()
        }

        try snapper.start()
        try below.run()
        defer { below.terminate() }
        try waitFor("the app below", timeout: 10) { reached().clicks == 0 }
        Input.pause(0.5)

        let clipboard = NSPasteboard.general.changeCount
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitFor("the area selector") { snapper.windows.contains { $0.frame.width >= screen.width && $0.layer > 1000 } }
        Input.pause(0.3)
        let corner = CGPoint(x: page.minX.rounded() + 20, y: page.minY.rounded() + 20)
        Input.drag(from: corner, to: CGPoint(x: corner.x + 400, y: corner.y + 304))
        try waitFor("the capture", timeout: 10) { NSPasteboard.general.changeCount != clipboard && snapper.thumbnails != nil }
        Input.pause(0.5) // The thumbnail slides in.
        let thumbnail = try snapper.wait(for: "Screenshot", role: kAXImageRole).frame
        Input.move(to: CGPoint(x: thumbnail.midX.rounded(), y: thumbnail.midY.rounded()))
        try snapper.wait(for: "Pin", role: kAXButtonRole).click()
        try waitFor("the pin") { pin() != nil }

        try expectNoClickBelow("an unlocked pin")
        let clicked = pin()!.frame
        Input.press(kVK_RightArrow, .maskShift)
        try waitFor("an arrow key to move the clicked pin") { pin()?.frame == clicked.offsetBy(dx: 10, dy: 0) }
        Hand.scroll(-30)
        try waitFor("scrolling to fade the pin") { (pin()?.alpha ?? 1) < 0.9 }
        Hand.scroll(60)
        try waitFor("scrolling to bring the pin back") { (pin()?.alpha ?? 0) > 0.99 }

        // Back in the app below, closing the palette must not give the pin the keyboard.
        Input.click(CGPoint(x: page.minX.rounded() + 20, y: page.maxY.rounded() - 20))
        let windows = snapper.windows.count
        Input.press(kVK_ANSI_5, [.maskCommand, .maskShift])
        try waitFor("the palette") { snapper.windows.count > windows }
        Input.press(kVK_Escape)
        try waitFor("the palette to close") { snapper.windows.count == windows }
        let left = pin()!.frame
        Input.press(kVK_RightArrow, .maskShift)
        Input.pause(0.5)
        try expect(pin()?.frame == left, "The pin took the keyboard when the palette closed")
        stage.note("The pin has the keyboard after a click, and only then")

        try choose("Lock")
        _ = try snapper.wait(for: "Locked. Hold ⌘ to grab it.")
        try waitFor("the hint to leave") { snapper.find("Locked. Hold ⌘ to grab it.") == nil }

        let locked = pin()!
        try expectClickBelow("a locked pin")
        Hand.scroll(-60)
        try waitFor("scrolling to reach the app below", timeout: 3) { reached().scroll > 0 }
        let start = try grip()
        Input.drag(from: start, to: CGPoint(x: start.x + 60, y: start.y))
        Input.pause(0.5)
        try expect(pin()?.frame == locked.frame && pin()?.alpha == locked.alpha, "A locked pin moved or faded")
        stage.note("Clicks, scrolling and drags went to the app below")

        let clicks = reached().clicks
        try Hand.holdingCommand {
            Input.drag(from: start, to: CGPoint(x: start.x + 80, y: start.y + 30))
            try waitFor("⌘ to let the pin be moved") {
                guard let now = pin()?.frame else { return false }
                return abs(now.minX - locked.frame.minX - 80) <= 3 && abs(now.minY - locked.frame.minY - 30) <= 3
            }
        }
        try expect(reached().clicks == clicks, "Dragging the pin with ⌘ also clicked the app below")
        Input.pause(0.3)
        try expectClickBelow("after ⌘ was released")
        stage.note("⌘ grabbed the pin, and letting go released it")

        /// As quick as a person can be, and without moving the mouse between
        /// the key and the button.
        func expectQuickGrabAndRelease(_ how: String) throws {
            guard let from = pin()?.frame else { throw Failure("The pin is gone") }
            let point = try grip()
            Input.move(to: point)
            Input.pause(0.3)
            let before = reached().clicks
            Hand.command(down: true)
            Input.pause(0.05)
            Hand.dragAtOnce(from: point, by: CGVector(dx: -40, dy: -20))
            Input.pause(0.05)
            Hand.command(down: false)
            Input.pause(0.05)
            Hand.clickAtOnce(CGPoint(x: point.x - 40, y: point.y - 20))
            try waitFor("a click right after ⌘ was released to reach the app below \(how)", timeout: 3) { reached().clicks > before }
            Input.pause(0.3)
            try expect(reached().clicks == before + 1, "A quick ⌘-drag reached the app below \(how)")
            guard let now = pin()?.frame, abs(now.minX - from.minX + 40) <= 3, abs(now.minY - from.minY + 20) <= 3 else {
                throw Failure("A quick ⌘-drag didn't move the pin \(how): from \(from.origin) to \(pin().map { "\($0.frame.origin)" } ?? "nowhere")")
            }
            stage.note("A quick ⌘-drag and a click right after it went to the right places \(how)")
        }
        try expectQuickGrabAndRelease("with Accessibility")

        try expect(snapper.quit(), "Snapper didn't quit")
        if Permission.canChange {
            let keys: [Permission] = [.accessibility, .readKeys, .postKeys]
            defer { try? Permission.allow(keys, true) }
            try Permission.allow(keys, false)
            try snapper.start()
            try waitFor("the pin to return", timeout: 10) { pin() != nil }
            try expectClickBelow("a pin that came back locked, without Accessibility")
            try expectQuickGrabAndRelease("without Accessibility")
            try expect(snapper.quit(), "Snapper didn't quit")
        } else {
            stage.note("⌘ without Accessibility is NOT checked: it can only be taken away on GitHub's Macs")
        }
        try snapper.start()
        try waitFor("the pin to return", timeout: 10) { pin() != nil }
        try expectClickBelow("a pin that came back locked")

        try snapper.chooseFromMenu("Unlock Pin")
        Input.pause(0.3)
        try expectNoClickBelow("a pin unlocked from the menu bar")
        stage.note("A pin came back locked, and the menu bar unlocked it")

        try choose("Lock")
        Input.move(to: try grip())
        try Hand.holdingCommand {
            // Once it shows, in the corner. An image view hides what is in it
            // from Accessibility; VoiceOver has an Unlock action instead.
            Input.pause(0.3)
            guard let frame = pin()?.frame else { throw Failure("The pin is gone") }
            _ = try? Shell.run("/usr/sbin/screencapture", ["-x", stage.folder.appendingPathComponent("lock-button.png").path])
            Hand.click(CGPoint(x: frame.maxX - 22, y: frame.minY + 22), .maskCommand)
        }
        Input.pause(0.3)
        try expectNoClickBelow("a pin unlocked with its lock button")

        try choose("Lock")
        try Hand.holdingCommand { try choose("Close", holding: .maskCommand) }
        try waitFor("the pin to close") { pin() == nil }
        stage.note("⌘ reached the lock button and the menu")
    }
}

/// What `Input` can't do yet.
private enum Hand {
    private static let source = CGEventSource(stateID: .hidSystemState)

    static func holdingCommand(_ action: () throws -> Void) rethrows {
        command(down: true)
        Input.pause(0.3)
        defer {
            command(down: false)
            Input.pause(0.3)
        }
        try action()
    }

    static func command(down: Bool) {
        let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Command), keyDown: down)
        event?.flags = down ? .maskCommand : []
        event?.post(tap: .cghidEventTap)
    }

    /// The mouse is already there, so the first thing apps hear is the button.
    static func dragAtOnce(from start: CGPoint, by distance: CGVector) {
        post(.leftMouseDown, start, .maskCommand)
        for step in 1...10 {
            Input.pause(0.012)
            let part = CGFloat(step) / 10
            post(.leftMouseDragged, CGPoint(x: (start.x + distance.dx * part).rounded(), y: (start.y + distance.dy * part).rounded()), .maskCommand)
        }
        Input.pause(0.03)
        post(.leftMouseUp, CGPoint(x: start.x + distance.dx, y: start.y + distance.dy), .maskCommand)
    }

    static func clickAtOnce(_ point: CGPoint, _ flags: CGEventFlags = []) {
        post(.leftMouseDown, point, flags)
        Input.pause(0.03)
        post(.leftMouseUp, point, flags)
    }

    static func click(_ point: CGPoint, _ flags: CGEventFlags) {
        post(.mouseMoved, point, flags)
        Input.pause(0.1)
        clickAtOnce(point, flags)
    }

    static func rightClick(_ point: CGPoint, _ flags: CGEventFlags) {
        Input.move(to: point)
        Input.pause(0.1)
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            post(type, point, flags, button: .right)
            Input.pause(0.03)
        }
    }

    private static func post(_ type: CGEventType, _ point: CGPoint, _ flags: CGEventFlags, button: CGMouseButton = .left) {
        let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        if button == .left { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }

    /// Below zero shows what is further down.
    static func scroll(_ points: Int32) {
        CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}

/// An app that writes down how often it was clicked and how far it scrolled.
/// Runs in its own process, like `Page`.
enum BelowPage {
    static func run(frame: CGRect, file: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = BelowWindow(
            contentRect: CGRect(x: frame.minX, y: NSScreen.screens[0].frame.height - frame.maxY, width: frame.width, height: frame.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: frame.size))
        let list = ListView(frame: CGRect(x: 0, y: 0, width: frame.width, height: 3000))
        func write() {
            try? "\(list.clicks) \(Int(scroll.contentView.bounds.minY))".write(to: file, atomically: true, encoding: .utf8)
        }
        list.onClick = write
        scroll.documentView = list
        scroll.contentView.postsBoundsChangedNotifications = true
        let token = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { _ in write() }
        window.contentView = scroll
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        write()
        withExtendedLifetime(token) { app.run() }
        exit(0)
    }

    private final class BelowWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private final class ListView: NSView {
        var clicks = 0
        var onClick = {}
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            clicks += 1
            onClick()
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            dirtyRect.fill()
            for row in 0..<100 {
                ("Row \(row)" as NSString).draw(at: CGPoint(x: 24, y: row * 30 + 6), withAttributes: [.foregroundColor: NSColor.black])
            }
        }
    }
}
