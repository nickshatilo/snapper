import AppKit

/// Coordinates are collected once per gesture. Snapping stays four points
/// wide on screen regardless of the image scale.
struct CanvasAlignment {
    struct Result {
        var offset: CGPoint = .zero
        var vertical: CGFloat?
        var horizontal: CGFloat?

        func draw(in context: CGContext, bounds: CGRect, zoom: CGFloat) {
            guard vertical != nil || horizontal != nil else { return }
            context.saveGState()
            context.setStrokeColor(NSColor.systemPink.cgColor)
            context.setLineWidth(1 / zoom)
            if let x = vertical {
                context.move(to: CGPoint(x: x, y: bounds.minY))
                context.addLine(to: CGPoint(x: x, y: bounds.maxY))
            }
            if let y = horizontal {
                context.move(to: CGPoint(x: bounds.minX, y: y))
                context.addLine(to: CGPoint(x: bounds.maxX, y: y))
            }
            context.strokePath()
            context.restoreGState()
        }
    }

    private let xs: [CGFloat]
    private let ys: [CGFloat]

    init(bounds: CGRect, annotations: [any Annotation], excluding: Set<UUID> = []) {
        var frames = [bounds]
        for mark in annotations where mark.isVisible && !(mark is CropAnnotation) && !excluding.contains(mark.id) {
            frames.append(Self.frame(of: mark))
        }
        xs = frames.flatMap { [$0.minX, $0.midX, $0.maxX] }
        ys = frames.flatMap { [$0.minY, $0.midY, $0.maxY] }
    }

    static func frame(of mark: any Annotation) -> CGRect {
        let rect = AnnotationGeometry.selectionFrame(for: mark)
        let angle = AnnotationGeometry.selectionRotationRadians(for: mark)
        guard angle != 0 else { return rect }
        return rect.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .rotated(by: angle).translatedBy(x: -rect.midX, y: -rect.midY))
    }

    func snap(_ rect: CGRect, zoom: CGFloat) -> Result {
        let tolerance = 4 / zoom
        func nearest(_ targets: [CGFloat], _ anchors: [CGFloat]) -> (CGFloat, CGFloat?) {
            var match: CGFloat?
            var delta = CGFloat.infinity
            for target in targets {
                for anchor in anchors where abs(target - anchor) < abs(delta) {
                    delta = target - anchor
                    match = target
                }
            }
            return abs(delta) <= tolerance ? (delta, match) : (0, nil)
        }
        let (dx, x) = nearest(xs, [rect.minX, rect.midX, rect.maxX])
        let (dy, y) = nearest(ys, [rect.minY, rect.midY, rect.maxY])
        return Result(offset: CGPoint(x: dx, y: dy), vertical: x, horizontal: y)
    }
}

extension CanvasState {
    /// A snapshot copy keeps its ID. An independent document copy needs a
    /// new ID and a fresh step number, even across a mixed selection.
    func copies(of originals: [any Annotation], offset: CGPoint) -> [any Annotation] {
        var next = ToolManager.nextCounterValue(in: annotations)
        return originals.compactMap { mark in
            guard !(mark is CropAnnotation) else { return nil }
            let numbered = mark is CounterAnnotation || (mark as? ArrowAnnotation)?.stepNumber != nil
            let copy = AnnotationGeometry.translated(
                mark, by: offset, newID: UUID(), newStep: numbered ? next : nil
            )
            if numbered { next += 1 }
            return copy
        }
    }

    func nudgeSelection(by delta: CGPoint) -> Bool {
        let moved = selectedAnnotations().compactMap { original -> (any Annotation)? in
            guard !(original is CropAnnotation),
                  let copy = AnnotationGeometry.translated(original, by: delta) else { return nil }
            copy.zOrder = original.zOrder
            copy.isVisible = original.isVisible
            return copy
        }
        guard !moved.isEmpty else { return false }
        replaceAnnotations(moved, coalescingKey: "nudge")
        return true
    }

    func duplicateSelection() {
        let originals = selectedAnnotations()
        let offset = 12 / zoomLevel
        let frame = originals.reduce(CGRect.null) { $0.union(CanvasAlignment.frame(of: $1)) }
        let dx = frame.maxX + offset > CGFloat(imageWidth) ? -offset : offset
        let dy = frame.minY < offset ? offset : -offset
        insertCopies(copies(of: originals, offset: CGPoint(x: dx, y: dy)))
    }

    func insertCopies(_ copies: [any Annotation]) {
        guard !copies.isEmpty else { return }
        addAnnotations(copies)
        selectedAnnotationIDs = Set(copies.map(\.id))
        selectedAnnotationID = copies.last?.id
    }
}
