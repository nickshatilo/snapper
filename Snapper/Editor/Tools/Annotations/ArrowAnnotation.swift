import AppKit

final class ArrowAnnotation: Annotation {
    let id: UUID
    let type: ToolType = .arrow
    var zOrder: Int = 0
    var isVisible: Bool = true

    let start: NSPoint
    let end: NSPoint
    let color: NSColor
    let strokeWidth: CGFloat
    let style: ArrowStyle
    let stepNumber: Int?

    var boundingRect: CGRect {
        let frame = CGRect(
            x: min(start.x, end.x) - 10,
            y: min(start.y, end.y) - 10,
            width: abs(end.x - start.x) + 20,
            height: abs(end.y - start.y) + 20
        )
        return stepNumber == nil ? frame : frame.union(CGRect(x: start.x - 16, y: start.y - 16, width: 32, height: 32))
    }

    init(
        id: UUID = UUID(),
        start: NSPoint,
        end: NSPoint,
        color: NSColor,
        strokeWidth: CGFloat,
        style: ArrowStyle,
        stepNumber: Int? = nil
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.color = color
        self.strokeWidth = strokeWidth
        self.style = style
        self.stepNumber = stepNumber
    }

    func render(in context: CGContext) {
        context.saveGState()
        context.setFillColor(color.cgColor)

        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(hypot(dx, dy), 0.001)
        let direction = CGPoint(x: dx / length, y: dy / length)
        let depth = min(headLength, length * 0.7)

        switch style {
        case .straight, .curved, .outlined:
            // Stop the round cap inside the head so only the triangle reaches the tip.
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(min(strokeWidth, depth / 4))
            context.setLineCap(.round)
            context.move(to: start)
            let base: CGPoint
            if style == .curved {
                // Split the quadratic at the head's base to preserve the original arc.
                let t = 1 - depth / length
                let control = curveControlPoint
                func interpolate(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                }
                let shaftControl = interpolate(start, control)
                base = interpolate(shaftControl, interpolate(control, end))
                context.addQuadCurve(to: base, control: shaftControl)
            } else {
                base = CGPoint(x: end.x - direction.x * depth, y: end.y - direction.y * depth)
                context.addLine(to: base)
            }
            context.strokePath()
            drawHead(from: base, in: context)

        case .tapered:
            let normal = CGPoint(x: -direction.y, y: direction.x)
            let baseWidth = min(max(strokeWidth * 2.2, 6), length * 0.55)
            let neckWidth = min(max(strokeWidth * 0.55, 1.4), baseWidth / 4)
            let neckOffset = depth * 0.72
            let neck = CGPoint(
                x: end.x - direction.x * neckOffset,
                y: end.y - direction.y * neckOffset
            )

            let p1 = CGPoint(x: start.x + normal.x * baseWidth / 2, y: start.y + normal.y * baseWidth / 2)
            let p2 = CGPoint(x: start.x - normal.x * baseWidth / 2, y: start.y - normal.y * baseWidth / 2)
            let p3 = CGPoint(x: neck.x - normal.x * neckWidth / 2, y: neck.y - normal.y * neckWidth / 2)
            let p4 = CGPoint(x: neck.x + normal.x * neckWidth / 2, y: neck.y + normal.y * neckWidth / 2)

            context.move(to: p1)
            context.addLine(to: p2)
            context.addLine(to: p3)
            context.addLine(to: end)
            context.addLine(to: p4)
            context.closePath()
            context.fillPath()
        }

        if let stepNumber {
            CounterAnnotation(position: start, value: stepNumber, style: .numbers, color: color).render(in: context)
        }
        context.restoreGState()
    }

    private func drawHead(from base: CGPoint, in context: CGContext) {
        let dx = base.x - end.x
        let dy = base.y - end.y
        // Coordinates are fractions of the head's depth along and across its axis.
        func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            CGPoint(x: end.x + dx * along - dy * across, y: end.y + dy * along + dx * across)
        }

        context.move(to: end)
        context.addLine(to: point(1, 0.42))
        context.addLine(to: point(1, -0.42))
        context.closePath()
        if style == .outlined {
            context.move(to: point(0.36, 0))
            context.addLine(to: point(0.86, 0.21))
            context.addLine(to: point(0.86, -0.21))
            context.closePath()
        }
        context.fillPath(using: .evenOdd)
    }

    private var headLength: CGFloat { max(strokeWidth * 4, 15) }

    private var curveControlPoint: CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(hypot(dx, dy), 0.001)
        let normal = CGPoint(x: -dy / length, y: dx / length)
        let curvature = min(max(length * 0.22, 10), length * 0.4, 72)
        return CGPoint(
            x: (start.x + end.x) / 2 + normal.x * curvature,
            y: (start.y + end.y) / 2 + normal.y * curvature
        )
    }

    func hitTest(point: CGPoint) -> Bool {
        let tolerance = AnnotationGeometry.strokeHitTolerance
        if stepNumber != nil, hypot(point.x - start.x, point.y - start.y) <= 16 + tolerance { return true }
        // Arrowhead: anything within the head's reach of the tip.
        if hypot(point.x - end.x, point.y - end.y) <= headLength + tolerance {
            return true
        }

        let shaftHalfWidth: CGFloat
        switch style {
        case .tapered:
            shaftHalfWidth = max(strokeWidth * 2.2, 6) / 2
        default:
            shaftHalfWidth = strokeWidth / 2
        }

        let shaft: [CGPoint]
        if style == .curved {
            let control = curveControlPoint
            let samples = 24
            shaft = (0...samples).map { step in
                let t = CGFloat(step) / CGFloat(samples)
                let u: CGFloat = 1 - t
                let a: CGFloat = u * u
                let b: CGFloat = 2 * u * t
                let c: CGFloat = t * t
                let x: CGFloat = a * start.x + b * control.x + c * end.x
                let y: CGFloat = a * start.y + b * control.y + c * end.y
                return CGPoint(x: x, y: y)
            }
        } else {
            shaft = [start, end]
        }
        return AnnotationGeometry.distance(from: point, toPolyline: shaft) <= shaftHalfWidth + tolerance
    }

    func duplicate() -> any Annotation {
        let copy = ArrowAnnotation(
            id: id,
            start: start,
            end: end,
            color: color,
            strokeWidth: strokeWidth,
            style: style,
            stepNumber: stepNumber
        )
        copy.zOrder = zOrder
        copy.isVisible = isVisible
        return copy
    }
}

extension CanvasState {
    func toggleStep() {
        guard let arrow = selectedAnnotation() as? ArrowAnnotation else { return }
        let number = arrow.stepNumber == nil ? ToolManager.nextCounterValue(in: annotations) : nil
        let updated = ArrowAnnotation(id: arrow.id, start: arrow.start, end: arrow.end,
                                      color: arrow.color, strokeWidth: arrow.strokeWidth,
                                      style: arrow.style, stepNumber: number)
        updated.zOrder = arrow.zOrder
        updated.isVisible = arrow.isVisible
        replaceAnnotation(updated)
    }
}
