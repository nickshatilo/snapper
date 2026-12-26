import AppKit

final class SpotlightAnnotation: Annotation {
    let id: UUID
    let type: ToolType = .spotlight
    var zOrder: Int = 0
    var isVisible: Bool = true

    let rect: CGRect
    let dimOpacity: CGFloat

    var boundingRect: CGRect { .infinite }

    init(id: UUID = UUID(), rect: CGRect, dimOpacity: CGFloat) {
        self.id = id
        self.rect = rect
        self.dimOpacity = dimOpacity
    }

    func render(in context: CGContext) {
        Self.dim(around: [self], in: context)
    }

    /// Draws annotations in order. Spotlights share one dim layer, drawn at the
    /// topmost of them, so that one spotlight never darkens another.
    static func render(_ annotations: [any Annotation], in context: CGContext) {
        let spotlights = annotations.compactMap { $0 as? SpotlightAnnotation }
        for annotation in annotations {
            guard annotation is SpotlightAnnotation else {
                annotation.render(in: context)
                continue
            }
            if annotation === spotlights.last { dim(around: spotlights, in: context) }
        }
    }

    private static func dim(around spotlights: [SpotlightAnnotation], in context: CGContext) {
        context.saveGState()

        // Get canvas bounds from the clip bounding box
        let canvasBounds = context.boundingBoxOfClipPath

        // Dim everything except the spotlight rects. The even-odd clips keep
        // the pixels inside them untouched — a `.clear` fill here would erase
        // the already-composited base image, not just the dim layer. One clip
        // per rect, since a shared path would dim where two overlap.
        for spotlight in spotlights {
            context.addRect(canvasBounds)
            context.addRect(spotlight.rect)
            context.clip(using: .evenOdd)
        }
        let opacity = spotlights.map(\.dimOpacity).max() ?? 0
        context.setFillColor(NSColor.black.withAlphaComponent(opacity).cgColor)
        context.fill(canvasBounds)

        context.restoreGState()
    }

    func hitTest(point: CGPoint) -> Bool {
        rect.contains(point)
    }

    func duplicate() -> any Annotation {
        let copy = SpotlightAnnotation(
            id: id,
            rect: rect,
            dimOpacity: dimOpacity
        )
        copy.zOrder = zOrder
        copy.isVisible = isVisible
        return copy
    }
}
