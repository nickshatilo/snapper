import AppKit

final class HighlighterAnnotation: Annotation {
    let id: UUID
    let type: ToolType = .highlighter
    var zOrder: Int = 0
    var isVisible: Bool = true

    let start: NSPoint
    let end: NSPoint
    let color: NSColor
    let strokeWidth: CGFloat

    var boundingRect: CGRect {
        CGRect(
            x: min(start.x, end.x) - strokeWidth,
            y: min(start.y, end.y) - strokeWidth,
            width: abs(end.x - start.x) + strokeWidth * 2,
            height: abs(end.y - start.y) + strokeWidth * 2
        )
    }

    init(
        id: UUID = UUID(),
        start: NSPoint,
        end: NSPoint,
        color: NSColor,
        strokeWidth: CGFloat
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.color = color
        self.strokeWidth = strokeWidth
    }

    func render(in context: CGContext) {
        context.saveGState()
        // A translucent wash stays visible on dark captures, where multiply
        // would leave black pixels unchanged.
        context.setBlendMode(.normal)
        context.setStrokeColor(color.withAlphaComponent(0.32 * color.alphaComponent).cgColor)
        context.setLineWidth(strokeWidth)
        context.setLineCap(.butt)

        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        context.restoreGState()
    }

    func hitTest(point: CGPoint) -> Bool {
        AnnotationGeometry.distance(from: point, toSegmentFrom: start, to: end)
            <= strokeWidth / 2 + AnnotationGeometry.strokeHitTolerance
    }

    func duplicate() -> any Annotation {
        let copy = HighlighterAnnotation(
            id: id,
            start: start,
            end: end,
            color: color,
            strokeWidth: strokeWidth
        )
        copy.zOrder = zOrder
        copy.isVisible = isVisible
        return copy
    }
}
