import AppKit

/// A window showing the test page. Runs in its own process, so Snapper sees an
/// ordinary app.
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
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 24, y: 24 + index * 32),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black]
                )
            }
        }
    }
}
