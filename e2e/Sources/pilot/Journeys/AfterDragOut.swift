import AppKit

/// Catches: a thumbnail that drags out nothing, a small preview or the wrong
/// picture, one that a drag removes, and a drag that moves the saved file away.
extension Journey {
    static let dragOutSaved = Journey(name: "drag-out-saved", title: "Drag a saved capture into an app and a Finder window") { stage in
        try dragOut(stage)
        try expect(stage.savedFiles.count == 1, "Dragging the capture out took its file away from the save folder")
    }

    static let dragOutUnsaved = Journey(
        name: "drag-out-unsaved", title: "Drag a capture that has no file into an app and a Finder window",
        settings: ["saveToFile": false]
    ) { stage in
        try dragOut(stage)
        try expect(stage.savedFiles.isEmpty, "Snapper saved a file although Save to File is off")
    }

    private static func dragOut(_ stage: Stage) throws {
        let page = CGRect(x: 60, y: 80, width: 640, height: 480)
        let area = CGRect(x: 91, y: 117, width: 300, height: 220)
        try stage.snapper.start()
        try stage.openPage(page)
        try stage.captureArea(area)

        func check(_ files: [URL], from place: String) throws {
            for file in files {
                guard let pixels = Pixels(file: file) else { throw Failure("\(place) got “\(file.lastPathComponent)”, which isn't a picture") }
                try stage.expectPage(
                    pixels, at: CGPoint(x: area.minX - page.minX, y: area.minY - page.minY), size: area.size,
                    what: "\(place)'s \(file.lastPathComponent)"
                )
            }
        }

        // Both places are checked even if the first fails: they take a
        // dragged picture in different ways, so one says little of the other.
        var problems: [String] = []
        func attempt(_ step: () throws -> Void) {
            do { try step() } catch {
                stage.note("Failed: \(error)")
                problems.append("\(error)")
            }
        }

        attempt {
            let target = try DropTarget(folder: stage.folder.appendingPathComponent("app"))
            defer { target.close() }
            Input.drag(from: try stage.newestThumbnail(), to: target.middle, steps: 60, hold: 0.7)
            let files = try target.wait()
            stage.note("The app was offered \(target.offered)")
            try expect(!files.isEmpty, "The app got no file or picture from the drag, only \(target.offered)")
            try check(files, from: "The app")
        }
        attempt {
            let window = try FinderWindow(folder: stage.folder.appendingPathComponent("finder"))
            defer { window.close() }
            Input.drag(from: try stage.newestThumbnail(), to: window.middle, steps: 60, hold: 0.7)
            do {
                try waitFor("Finder", timeout: 10) { !window.files.isEmpty && window.files.allSatisfy { Pixels(file: $0) != nil } }
            } catch {
                let names = window.files.map(\.lastPathComponent)
                throw Failure(names.isEmpty ? "Dropping the thumbnail in a Finder window made no file"
                    : "Dropping the thumbnail in a Finder window made \(names), not a picture")
            }
            try check(window.files, from: "Finder")
        }
        try expect(problems.isEmpty, problems.joined(separator: "; "))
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

/// An app that accepts files and pictures, as a chat or mail window does. It
/// runs in its own process and keeps what it was given.
final class DropTarget {
    private static let frame = CGRect(x: 80, y: 120, width: 420, height: 300)
    private let folder: URL
    private let process = Process()
    let middle = CGPoint(x: frame.midX, y: frame.midY)

    init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["drop", folder.path]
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

    static func run(folder: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: CGRect(x: frame.minX, y: NSScreen.screens[0].frame.height - frame.maxY, width: frame.width, height: frame.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = DropView(folder)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        app.run()
        exit(0)
    }

    private final class DropView: NSView {
        private let folder: URL
        init(_ folder: URL) {
            self.folder = folder
            super.init(frame: .zero)
            registerForDraggedTypes([.fileURL, .png, .tiff])
        }
        required init?(coder: NSCoder) { fatalError() }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let pasteboard = sender.draggingPasteboard
            let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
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
