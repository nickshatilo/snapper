import AppKit
import Carbon.HIToolbox

extension Journey {
    static let areaCapture = Journey(
        name: "area-capture", title: "Press the shortcut and drag an area", run: captureArea
    )
    /// With freezing off the picture is taken after the drag, by other code.
    static let areaCaptureLive = Journey(
        name: "area-capture-live", title: "Drag an area without freezing the screen",
        settings: ["freezeScreen": false], run: captureArea
    )

    private static func captureArea(_ stage: Stage) throws {
        let page = CGRect(x: 100, y: 100, width: 800, height: 560)
        let area = CGRect(x: 163, y: 187, width: 421, height: 303)
        try stage.snapper.start()
        try stage.openPage(page)
        NSPasteboard.general.clearContents()
        let clipboard = NSPasteboard.general.changeCount

        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitFor("the area selector") { stage.snapper.windows.contains { $0.frame.width >= NSScreen.screens[0].frame.width } }
        stage.note("Area selector is open")
        Input.pause(0.3)
        let released = Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))

        try waitFor("the thumbnail", timeout: 10) { stage.snapper.thumbnails != nil }
        stage.time("Release to thumbnail", Date().timeIntervalSince(released))

        let origin = CGPoint(x: area.minX - page.minX, y: area.minY - page.minY)
        let file = try stage.nextSavedFile(after: [])
        try stage.expectPage(stage.pixels(of: file), at: origin, size: area.size, what: "The saved file")

        try expect(NSPasteboard.general.changeCount != clipboard, "Nothing was copied")
        let data = NSPasteboard.general.data(forType: .png)
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        guard let copied = source.flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }).flatMap(Pixels.init) else {
            throw Failure("The clipboard has no picture: \(NSPasteboard.general.types ?? [])")
        }
        try stage.expectPage(copied, at: origin, size: area.size, what: "The copied picture")
    }
}
