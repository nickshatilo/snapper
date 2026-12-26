import AppKit

/// A long page of numbered rows with the test pattern beside the numbers: as a
/// native list, and as a web page.
enum RowList {
    static let rows = 100
    /// Whole pattern cells, so a row's cells are its own.
    static let rowHeight = 40
    static let numbersWidth = 80
    static var height: Int { rows * rowHeight }

    static func view() -> NSView {
        let table = NSTableView()
        table.style = .plain
        table.headerView = nil
        table.rowHeight = CGFloat(rowHeight)
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: .init("row"))
        column.width = 2000
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.dataSource = source
        table.delegate = source
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        return scroll
    }

    /// Writes the page and its picture of the pattern, and returns the page.
    static func writeWebPage(in folder: URL) throws -> URL {
        let columns = 250, cells = height / Pattern.cell
        guard let context = CGContext(
            data: nil, width: columns, height: cells, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw Failure("Couldn't draw the web page's pattern") }
        // One pixel for each cell; the page enlarges it.
        for row in 0..<cells {
            for column in 0..<columns {
                context.setFillColor(Pattern.color(Pattern.bits(column: column, row: row)))
                context.fill(CGRect(x: column, y: cells - 1 - row, width: 1, height: 1))
            }
        }
        let png = context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        guard let png else { throw Failure("Couldn't draw the web page's pattern") }
        try png.write(to: folder.appendingPathComponent("pattern.png"))
        let numbers = (1...rows).map { "<p>\($0)</p>" }.joined()
        let page = folder.appendingPathComponent("rows.html")
        try """
        <!doctype html><meta charset="utf-8"><title>Snapper test rows</title><style>
        body { margin: 0; background: #fff }
        main { position: relative; height: \(height)px; overflow: hidden }
        img { position: absolute; width: \(columns * Pattern.cell)px; height: \(height)px; image-rendering: pixelated }
        div { position: absolute; width: \(numbersWidth)px; background: #fff }
        p { margin: 0; height: \(rowHeight)px; font: 18px/\(rowHeight)px -apple-system; text-align: center }
        </style><main><img src="pattern.png"><div>\(numbers)</div></main>
        """.write(to: page, atomically: true, encoding: .utf8)
        return page
    }

    private static let source = Source()

    private final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        func numberOfRows(in tableView: NSTableView) -> Int { rows }
        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? { RowView(row) }
    }

    private final class RowView: NSView {
        private let row: Int
        init(_ row: Int) {
            self.row = row
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            let context = NSGraphicsContext.current!.cgContext
            context.clip(to: bounds)
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(-row * rowHeight))
            Pattern.draw(CGRect(x: 0, y: row * rowHeight, width: Int(bounds.width), height: rowHeight), in: context)
            context.restoreGState()
            NSColor.white.setFill()
            CGRect(x: 0, y: 0, width: numbersWidth, height: rowHeight).fill()
            ("\(row + 1)" as NSString).draw(
                at: CGPoint(x: 24, y: 9), withAttributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black]
            )
        }
    }
}
