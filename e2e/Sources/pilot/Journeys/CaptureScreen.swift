import AppKit
import Carbon.HIToolbox

extension Journey {
    /// Catches: Snapper's thumbnails, its palette or the pointer in the
    /// picture, a picture that isn't the whole screen, and shifted or scaled pixels.
    static let screenCapture = Journey(name: "screen-capture", title: "Capture the screen while Snapper's own windows are on it") { stage in
        // The page lies under everything, so any other window would show.
        let screen = stage.screen, visible = stage.visibleScreen
        try stage.snapper.start()
        try stage.openPage(screen)

        func capture(_ what: String) throws {
            let earlier = stage.savedFiles
            let pressed = Date()
            Input.press(kVK_ANSI_3, [.maskCommand, .maskShift])
            let file = try stage.nextSavedFile(after: earlier)
            stage.time("\(what): shortcut to file", Date().timeIntervalSince(pressed))
            let whole = Pixels(file: file)!
            let width = Int(screen.width) * stage.scale, height = Int(screen.height) * stage.scale
            try expect(whole.width == width && whole.height == height, "\(what) is \(whole.width) × \(whole.height) px, not \(width) × \(height)")
            let scale = CGFloat(stage.scale)
            let part = CGRect(x: visible.minX * scale, y: visible.minY * scale, width: visible.width * scale, height: visible.height * scale)
            try stage.expectPage(Pixels(file: file, crop: part)!, at: visible.origin, size: visible.size, what: what)
        }

        Input.move(to: CGPoint(x: visible.midX.rounded(), y: visible.midY.rounded()))
        try capture("The first picture")
        try waitFor("the thumbnail") { stage.snapper.thumbnails != nil }

        let before = stage.snapper.windows.count
        Input.press(kVK_ANSI_5, [.maskCommand, .maskShift])
        try waitFor("the palette") { stage.snapper.windows.count == before + 1 }
        try capture("The picture taken behind Snapper's windows")
        try expect(stage.snapper.windows.count == before + 1, "Snapper's windows left the screen, so this proved nothing")
    }
}
