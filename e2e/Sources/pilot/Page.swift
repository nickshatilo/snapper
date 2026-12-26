import AppKit
import CoreImage

/// A window showing the test page. Runs in its own process, so Snapper sees an
/// ordinary app. A line of text that starts with `qr:` or `bar:` is drawn as a
/// code instead.
enum Page {
    static func run(frame: CGRect, text: [String]) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let screenHeight = NSScreen.screens[0].frame.height
        let window = PageWindow(
            contentRect: CGRect(x: frame.minX, y: screenHeight - frame.maxY, width: frame.width, height: frame.height),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.title = "Snapper test page"
        window.hasShadow = ProcessInfo.processInfo.environment["PAGE_SHADOW"] != nil
        window.colorSpace = .sRGB
        // Text on top of the pattern must not darken the pixels around it.
        window.hasShadow = text.isEmpty
        window.contentView = text.isEmpty ? PatternView() : TextView(text)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        app.run()
        exit(0)
    }

    private final class PageWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }

        /// Writes down every key that reaches the page.
        override func keyDown(with event: NSEvent) {
            guard let path = ProcessInfo.processInfo.environment["PILOT_KEYS"] else { return }
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            guard let file = FileHandle(forWritingAtPath: path) else { return }
            file.seekToEndOfFile()
            file.write(Data("\(event.keyCode)\n".utf8))
            try? file.close()
        }
    }

    private final class PatternView: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            Pattern.draw(bounds, in: NSGraphicsContext.current!.cgContext)
        }
    }

    private final class TextView: NSView {
        private let lines: [String]
        init(_ lines: [String]) {
            self.lines = lines
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
            var y: CGFloat = 24
            for line in lines {
                if let code = Self.code(line) {
                    let size = CGSize(width: code.width * 4, height: code.height * 4)
                    let image = NSImage(cgImage: code, size: size)
                    NSGraphicsContext.current?.imageInterpolation = .none
                    image.draw(
                        in: CGRect(origin: CGPoint(x: 24, y: y), size: size), from: .zero,
                        operation: .copy, fraction: 1, respectFlipped: true, hints: nil
                    )
                    y += size.height + 16
                } else {
                    (line as NSString).draw(
                        at: CGPoint(x: 24, y: y),
                        withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black]
                    )
                    y += 32
                }
            }
        }

        private static func code(_ line: String) -> CGImage? {
            for (prefix, name) in [("qr:", "CIQRCodeGenerator"), ("bar:", "CICode128BarcodeGenerator")] where line.hasPrefix(prefix) {
                let filter = CIFilter(name: name)
                filter?.setValue(Data(line.dropFirst(prefix.count).utf8), forKey: "inputMessage")
                return filter?.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
            }
            return nil
        }
    }
}
