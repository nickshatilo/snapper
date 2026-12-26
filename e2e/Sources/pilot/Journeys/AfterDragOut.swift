import AppKit
import UniformTypeIdentifiers

/// Catches: a thumbnail that drags out nothing, a small preview or the wrong
/// picture, one that a drag removes, a drag that moves the saved file away, and
/// a file whose name, format or contents don't agree.
extension Journey {
    static let dragOutSaved = Journey(name: "drag-out-saved", title: "Drag a saved capture into an app and a Finder window") { stage in
        // The two journeys capture different places, so neither can pass with
        // a file the other one left behind.
        try dragOut(stage, area: CGRect(x: 91, y: 117, width: 420, height: 308), isSaved: true)
    }

    static let dragOutUnsaved = Journey(
        name: "drag-out-unsaved", title: "Drag a capture that has no file into an app and a Finder window",
        // Not the format of History's copy, nor of the clipboard's first picture.
        settings: ["saveToFile": false, "imageFormat": "tiff"]
    ) { stage in
        try dragOut(stage, area: CGRect(x: 142, y: 163, width: 412, height: 316), isSaved: false)
    }

    private static func dragOut(_ stage: Stage, area: CGRect, isSaved: Bool) throws {
        let page = CGRect(x: 60, y: 80, width: 640, height: 480)
        try stage.snapper.start()
        try stage.openPage(page)
        // Snapper's previews are at most 300 px wide, so one of those is noticed.
        try stage.captureAndCopyArea(area)
        if isSaved { _ = try stage.nextSavedFile(after: []) }
        _ = try stage.newestThumbnail()
        let saved = stage.savedFiles

        let problems = Problems(stage)
        func check(_ files: [URL], from place: String) throws {
            for file in files {
                guard let pixels = Pixels(file: file) else { throw Failure("\(place) got “\(file.lastPathComponent)”, which isn't a picture") }
                // Many apps go by the name, and refuse a file that isn't what it says.
                let kind = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(CGImageSourceGetType) as String?
                let named = UTType(filenameExtension: file.pathExtension)?.identifier
                problems.attempt {
                    try expect(kind == named, "\(place) got “\(file.lastPathComponent)”, but what is in it is \(kind ?? "unknown")")
                }
                try stage.expectPage(
                    pixels, at: CGPoint(x: area.minX - page.minX, y: area.minY - page.minY), size: area.size,
                    what: "\(place)'s \(file.lastPathComponent)"
                )
            }
        }

        func checkName(_ name: String, from place: String) throws {
            if isSaved {
                try expect(name == saved.first?.lastPathComponent, "\(place) got “\(name)”, not \(saved.map(\.lastPathComponent))")
            } else {
                let shape = #"^Snapper \d{4}-\d\d-\d\d at \d\d\.\d\d\.\d\d\.tiff$"#
                try expect(name.range(of: shape, options: .regularExpression) != nil, "\(place) got “\(name)”, not the name a save would give it")
            }
        }

        func dragThumbnail(to point: CGPoint) throws {
            try expect(stage.snapper.thumbnails != nil, "The thumbnail is gone after it was dragged once")
            let thumbnail = try stage.newestThumbnail()
            Input.move(to: thumbnail)
            // Its buttons show that it has noticed the mouse.
            _ = try stage.snapper.wait(for: "Pin", role: kAXButtonRole)
            let drags = NSPasteboard(name: .drag).changeCount
            Input.drag(from: thumbnail, to: point, steps: 60, hold: 0.7)
            try expect(NSPasteboard(name: .drag).changeCount != drags, "Dragging the thumbnail didn't start a drag")
        }

        // Both places are checked even if the first fails: they take a
        // dragged picture in different ways, so one says little of the other.
        problems.attempt {
            let target = try DropTarget(folder: stage.folder.appendingPathComponent("app"))
            defer { target.close() }
            try dragThumbnail(to: target.middle)
            let files = try target.wait()
            stage.note("The app was offered \(target.offered)")
            try expect(!files.isEmpty, "The app got no file or picture from the drag, only \(target.offered)")
            try check(files, from: "The app")
            try checkName(files[0].lastPathComponent, from: "The app")
        }
        problems.attempt {
            let target = try DropTarget(folder: stage.folder.appendingPathComponent("pictures"), takesFiles: false)
            defer { target.close() }
            try dragThumbnail(to: target.middle)
            let files = try target.wait()
            try expect(files.count == 2, "The app that takes only pictures got \(files.map(\.lastPathComponent)), not a PNG and a TIFF")
            try check(files, from: "The app that takes only pictures")
        }
        problems.attempt {
            let upload = try UploadPage(folder: stage.folder.appendingPathComponent("upload"))
            defer { upload.close() }
            try dragThumbnail(to: upload.middle)
            let got = try upload.wait()
            stage.note("The upload field in Safari got \(got)")
            try checkName(got[0], from: "The upload field")
            let scale = CGFloat(stage.scale)
            try expect(got[2] == "\(Int(area.width * scale))" && got[3] == "\(Int(area.height * scale))", "The upload field got a picture of \(got[2]) × \(got[3]) px")
        }
        problems.attempt {
            // Its own name, so a window left from the other journey isn't used.
            let name = isSaved ? "Saved drops" : "Unsaved drops"
            let window = try FinderWindow(folder: stage.folder.appendingPathComponent(name))
            defer { window.close() }
            try dragThumbnail(to: window.middle)
            do {
                try waitFor("Finder", timeout: 10) { !window.files.isEmpty && window.files.allSatisfy { Pixels(file: $0) != nil } }
            } catch {
                let names = window.files.map(\.lastPathComponent)
                throw Failure(names.isEmpty ? "Dropping the thumbnail in a Finder window made no file"
                    : "Dropping the thumbnail in a Finder window made \(names), not a picture")
            }
            let offered = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
            stage.note("Finder was offered \(offered.map(\.path))")
            try check(window.files, from: "Finder")
            try expect(window.files.count == 1, "Finder got \(window.files.map(\.lastPathComponent))")
            try checkName(window.files[0].lastPathComponent, from: "Finder")
            // Terminal gets the path, which has to lead somewhere.
            try expect(offered.count == 1 && Pixels(file: offered[0]) != nil, "The path on offer leads to no picture")
            if isSaved { try expect(offered.first?.path == saved.first?.path, "The path on offer isn't the saved file's") }
        }
        problems.attempt {
            let now = stage.savedFiles
            try expect(now == saved, "The save folder had \(saved.map(\.lastPathComponent)) before the drags and \(now.map(\.lastPathComponent)) after")
        }
        try problems.finish()
    }
}

/// A Finder window on a new, empty folder, away from the thumbnails.
private final class FinderWindow {
    private let folder: URL
    private let window: Element

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Shell.run("/usr/bin/open", [folder.path])
        var found: Element?
        try waitFor("a Finder window", timeout: 15) {
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return false }
            found = Element(AXUIElementCreateApplication(finder.processIdentifier)).children.first {
                $0.role == kAXWindowRole && $0.title == folder.lastPathComponent
            }
            return found != nil
        }
        window = found!
        var corner = CGPoint(x: 60, y: 60), size = CGSize(width: 640, height: 400)
        AXUIElementSetAttributeValue(window.ref, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &corner)!)
        AXUIElementSetAttributeValue(window.ref, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
        try waitFor("the Finder window to move") { self.window.frame.origin == corner && self.window.frame.width <= 660 }
    }

    /// Right of the sidebar, where the folder's files are.
    var middle: CGPoint { CGPoint(x: (window.frame.minX + window.frame.width * 0.7).rounded(), y: (window.frame.midY + 30).rounded()) }

    var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    func close() {
        window.first { $0.subrole == kAXCloseButtonSubrole }?.click()
    }
}

/// An app that accepts files and pictures, as a chat or mail window does, or
/// only pictures. It runs in its own process and keeps what it was given.
final class DropTarget {
    private static let frame = CGRect(x: 80, y: 120, width: 420, height: 300)
    private let folder: URL
    private let process = Process()
    let middle = CGPoint(x: frame.midX, y: frame.midY)

    init(folder: URL, takesFiles: Bool = true) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.executableURL = Bundle.main.executableURL
        process.arguments = [takesFiles ? "drop" : "drop-pictures", folder.path]
        try process.run()
        let pid = process.processIdentifier
        do {
            try waitFor("the app that accepts drops", timeout: 10) {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
                return list?.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid } == true
            }
        } catch {
            close()
            throw error
        }
    }

    var offered: String { (try? String(contentsOf: folder.appendingPathComponent("offered.txt"), encoding: .utf8)) ?? "nothing" }

    /// What it was given, once it has written everything down.
    func wait() throws -> [URL] {
        do {
            try waitFor("a drop", timeout: 10) { FileManager.default.fileExists(atPath: self.folder.appendingPathComponent("offered.txt").path) }
        } catch {
            throw Failure("Dropping the thumbnail on an app that accepts files and pictures did nothing")
        }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "offered.txt" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func close() { process.terminate() }

    static func run(folder: URL, takesFiles: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: CGRect(x: frame.minX, y: NSScreen.screens[0].frame.height - frame.maxY, width: frame.width, height: frame.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = DropView(folder, takesFiles: takesFiles)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        app.run()
        exit(0)
    }

    private final class DropView: NSView {
        private let folder: URL
        private let takesFiles: Bool
        init(_ folder: URL, takesFiles: Bool) {
            self.folder = folder
            self.takesFiles = takesFiles
            super.init(frame: .zero)
            registerForDraggedTypes(takesFiles ? [.fileURL, .png, .tiff] : [.png, .tiff])
        }
        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let pasteboard = sender.draggingPasteboard
            let files = !takesFiles ? [] : pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            for file in files {
                try? FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
            }
            if files.isEmpty {
                // Apps differ in which kind of picture they take, so take all.
                for (type, name) in [(NSPasteboard.PasteboardType.png, "picture.png"), (.tiff, "picture.tiff")] {
                    try? pasteboard.data(forType: type)?.write(to: folder.appendingPathComponent(name))
                }
            }
            let types = (pasteboard.types ?? []).map(\.rawValue).joined(separator: ", ")
            try? types.write(to: folder.appendingPathComponent("offered.txt"), atomically: true, encoding: .utf8)
            return true
        }
    }
}
