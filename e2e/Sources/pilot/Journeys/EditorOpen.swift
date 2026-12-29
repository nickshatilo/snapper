import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

extension Journey {
    static let editorOpen = Journey(name: "editor-open", title: "Open any image, and never lose the original") { stage in
        let snapper = stage.snapper
        let folder = stage.folder.appendingPathComponent("pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        func editor(_ name: String) throws -> Element { try snapper.wait(for: name, role: kAXWindowRole, timeout: 15) }

        let size = CGSize(width: 400, height: 240)
        let picture = page(size)
        try write(turned(picture), to: file("plan.tiff"), as: .tiff, orientation: .right)
        try write(picture, to: file("panel.png"), as: .png)
        // On their own, so both fit a narrow Finder window.
        let drops = folder.appendingPathComponent("drops")
        try FileManager.default.createDirectory(at: drops, withIntermediateDirectories: true)
        for name in ["window.png", "icon.png"] { try write(picture, to: drops.appendingPathComponent(name), as: .png) }
        try Data("Not a picture".utf8).write(to: file("notes.txt"))
        let original = try Data(contentsOf: file("plan.tiff"))

        // Finder's Open With starts Snapper with the file.
        try Shell.run("/usr/bin/open", ["-a", snapper.url.path, file("plan.tiff").path])
        let first = try editor("plan.tiff")
        stage.note("Opening a file started Snapper and showed it")
        let offered = NSWorkspace.shared.urlsForApplications(toOpen: file("plan.tiff")).compactMap { Bundle(url: $0)?.bundleIdentifier }
        try expect(offered.contains(Snapper.bundleID), "Open With doesn't offer Snapper: \(offered)")
        for type in [UTType.png, .jpeg, .tiff, .heic, .gif, .webP] {
            let app = NSWorkspace.shared.urlForApplication(toOpen: type).flatMap { Bundle(url: $0)?.bundleIdentifier }
            try expect(app != Snapper.bundleID, "Snapper became the default for \(type.identifier)")
        }
        stage.note("Open With offers Snapper, which isn't the default for any image")

        /// The name in the save panel, with or without its extension.
        func waitForSavePanel(_ name: String) throws {
            try waitFor("a save panel suggesting “\(name)”", timeout: 10) {
                snapper.find(name, role: kAXTextFieldRole) != nil
                    || snapper.find((name as NSString).deletingPathExtension, role: kAXTextFieldRole) != nil
            }
            Input.pause(0.5)
        }
        Input.press(kVK_ANSI_S, .maskCommand)
        try waitForSavePanel("plan edited.tiff")
        Input.press(kVK_Return)
        var saved: Pixels?
        try waitFor("the copy to be saved", timeout: 10) {
            saved = Pixels(file: file("plan edited.tiff"))
            return saved != nil
        }
        try expect(saved!.width == 400 && saved!.height == 240, "The rotated picture was saved as \(saved!.width) × \(saved!.height)")
        let wrong = saved!.mismatches(origin: .zero, scale: 1)
        try expect(wrong == 0, "\(wrong) pixels of the rotated picture are wrong")
        try expect(try Data(contentsOf: file("plan.tiff")) == original, "Saving changed the original")
        stage.note("The rotated picture is upright, and saving made a copy beside it")

        Input.press(kVK_ANSI_S, [.maskCommand, .maskShift])
        try waitForSavePanel("plan edited.tiff")
        // On a slow Mac the panel can miss the first letters, and then it would
        // save under another name.
        // It shows the name with or without its extension.
        func isNamed() -> Bool { ["plan.tiff", "plan"].contains { snapper.find($0, role: kAXTextFieldRole) != nil } }
        for _ in 0..<3 where !isNamed() {
            Input.press(kVK_ANSI_A, .maskCommand)
            Input.pause(0.3)
            Input.type("plan.tiff")
            Input.pause(0.5)
        }
        try expect(isNamed(), "The save panel didn't take the name")
        Input.press(kVK_Return)
        _ = try snapper.wait(for: "Replace", role: kAXButtonRole, timeout: 10)
        try expect(try Data(contentsOf: file("plan.tiff")) == original, "The original was replaced without asking")
        Input.press(kVK_Escape)
        try waitFor("the question to close") { snapper.find("Replace", role: kAXButtonRole) == nil }
        Input.press(kVK_Escape)
        Input.pause(0.5)
        try expect(try Data(contentsOf: file("plan.tiff")) == original, "Cancelling replaced the original")
        stage.note("Replacing the original asks first")

        Input.press(kVK_ANSI_O, .maskCommand)
        _ = try snapper.wait(for: "Choose an image to edit", timeout: 10)
        Input.pause(0.5)
        Input.press(kVK_ANSI_G, [.maskCommand, .maskShift])
        Input.pause(1)
        Input.type(file("panel.png").path)
        Input.pause(0.5)
        Input.press(kVK_Return)
        Input.pause(1)
        Input.press(kVK_Return)
        _ = try editor("panel.png")
        stage.note("⌘O opened a picture")

        // Finder on the left, an editor's right edge clear of it.
        let screen = NSScreen.screens[0].frame
        try Shell.run("/usr/bin/open", [drops.path])
        func icon(_ name: String) throws -> CGPoint {
            var frame = CGRect.zero
            try waitFor("“\(name)” in Finder", timeout: 15) {
                guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return false }
                let app = Element(AXUIElementCreateApplication(finder.processIdentifier))
                guard let window = app.first(where: { $0.role == kAXWindowRole && $0.title == drops.lastPathComponent }) else { return false }
                place(window, CGRect(x: 0, y: 40, width: 480, height: 420))
                frame = window.first(where: { [$0.title, $0.label, $0.value].contains(name) })?.frame ?? .zero
                return !frame.isEmpty
            }
            return CGPoint(x: frame.midX.rounded(), y: frame.midY.rounded())
        }
        place(first, CGRect(x: screen.width - 600, y: 120, width: 600, height: 400))
        _ = try icon("window.png")
        Input.pause(1)
        let target = first.frame
        Input.drag(from: try icon("window.png"), to: CGPoint(x: target.maxX - 40, y: target.midY), steps: 40, hold: 1)
        _ = try editor("window.png")
        stage.note("Dropping a picture on an editor opened it")

        // Finder is behind the new editor now.
        try Shell.run("/usr/bin/open", [drops.path])
        Input.pause(1)
        guard let process = snapper.process,
              let menuBarIcon = Element(AXUIElementCreateApplication(process.processIdentifier)).menuBarIcon?.frame else {
            throw Failure("Snapper has no menu bar icon")
        }
        Input.drag(from: try icon("icon.png"), to: CGPoint(x: menuBarIcon.midX.rounded(), y: menuBarIcon.midY.rounded()), steps: 40, hold: 1)
        _ = try editor("icon.png")
        stage.note("Dropping a picture on the menu bar icon opened it")

        try Shell.run("/usr/bin/open", ["-a", snapper.url.path, file("notes.txt").path])
        _ = try snapper.wait(for: "“notes.txt” isn’t an image Snapper can open", timeout: 10)
        // The message ignores clicks while it fades in.
        Input.pause(0.5)
        try snapper.wait(for: "OK", role: kAXButtonRole).click()
        try waitFor("the message to close") { snapper.find("“notes.txt” isn’t an image Snapper can open") == nil }
        try expect(snapper.find("notes.txt", role: kAXWindowRole) == nil, "A text file opened in an editor")
        stage.note("A text file got a short message")
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
    }

    /// The top left of the test page.
    private static func page(_ size: CGSize) -> CGImage {
        let context = context(Int(size.width), Int(size.height))
        context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
        Pattern.draw(CGRect(origin: .zero, size: size), in: context)
        return context.makeImage()!
    }

    /// Lying on its left side, as a phone stores a photo taken upright.
    private static func turned(_ image: CGImage) -> CGImage {
        let context = context(image.height, image.width)
        context.interpolationQuality = .none
        context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(image.height), ty: 0))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()!
    }

    private static func write(_ image: CGImage, to url: URL, as type: UTType, orientation: CGImagePropertyOrientation = .up) throws {
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure("Can't write \(url.path)")
        }
        CGImageDestinationAddImage(file, image, [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        try expect(CGImageDestinationFinalize(file), "Can't write \(url.path)")
    }

    private static func place(_ window: Element, _ frame: CGRect) {
        guard window.frame != frame else { return }
        var origin = frame.origin, size = frame.size
        AXUIElementSetAttributeValue(window.ref, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        AXUIElementSetAttributeValue(window.ref, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    }
}
