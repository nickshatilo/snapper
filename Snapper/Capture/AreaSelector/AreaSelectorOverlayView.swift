import AppKit

final class AreaSelectorOverlayView: NSView {
    var frozenImage: CGImage?
    var showsMagnifier = false
    /// Snapshot of this overlay's screen that the magnifier samples from.
    var magnifierSource: FrozenScreenSnapshot.Display?

    private var selectionRect: NSRect?
    private var selectionPixelSize: CGSize?
    private var selectionHint: String?
    private var lastArea: (rect: CGRect, hint: String?)?
    private var magnifierView: MagnifierView?

    private let overlayColor = NSColor.black.withAlphaComponent(0.3)
    private let selectionBorderColor = NSColor.white
    private let hintFont = NSFont.systemFont(ofSize: 12)
    private let dimensionFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
    private let magnifierInset: CGFloat = 16

    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        if let frozenImage {
            context.draw(frozenImage, in: bounds)
        } else {
            context.clear(bounds)
        }

        if let rect = selectionRect {
            // Leave the selection undimmed without redrawing the frozen display.
            context.beginPath()
            context.addRect(bounds)
            context.addRect(rect)
            context.setFillColor(overlayColor.cgColor)
            context.fillPath(using: .evenOdd)
            drawFrame(rect, in: context)
            drawDimensionLabel(context: context, rect: rect)
        } else if let lastArea {
            drawLastArea(lastArea.rect, hint: lastArea.hint, in: context)
        }
    }

    private func drawLastArea(_ rect: CGRect, hint: String?, in context: CGContext) {
        guard rect.intersects(bounds) else { return }
        // Two colours, so it shows on light and dark alike.
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.stroke(rect.insetBy(dx: -1, dy: -1), width: 1)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
        context.stroke(rect, width: 1)
        guard let hint else { return }
        drawLabel(NSAttributedString(string: hint, attributes: [
            .font: hintFont, .foregroundColor: NSColor.white,
        ]), for: rect.intersection(bounds), in: context)
    }

    private func drawFrame(_ rect: CGRect, in context: CGContext) {
        guard !rect.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        context.stroke(rect.insetBy(dx: -1, dy: -1), width: 2)
        context.setStrokeColor(selectionBorderColor.cgColor)
        context.stroke(rect, width: 1)

        let side = min(9, rect.width / 3, rect.height / 3)
        guard side >= 4 else { return }
        context.setFillColor(selectionBorderColor.cgColor)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                let handle = CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
                context.addPath(CGPath(roundedRect: handle, cornerWidth: 2, cornerHeight: 2, transform: nil))
            }
        }
        context.fillPath()
    }

    private func drawDimensionLabel(context: CGContext, rect: CGRect) {
        let scale = window?.backingScaleFactor ?? 2.0
        let w: Int
        let h: Int
        if let selectionPixelSize {
            w = Int(selectionPixelSize.width.rounded())
            h = Int(selectionPixelSize.height.rounded())
        } else {
            w = Int(rect.width * scale)
            h = Int(rect.height * scale)
        }
        let text = NSMutableAttributedString(string: "\(w) × \(h) px", attributes: [
            .font: dimensionFont,
            .foregroundColor: NSColor.white,
        ])
        if let selectionHint {
            text.append(NSAttributedString(string: "   " + selectionHint, attributes: [
                .font: hintFont,
                .foregroundColor: NSColor.white.withAlphaComponent(0.75),
            ]))
        }
        drawLabel(text, for: rect, in: context)
    }

    private func drawLabel(_ text: NSAttributedString, for rect: CGRect, in context: CGContext) {
        let size = text.size()

        let horizontalPadding: CGFloat = 10
        let verticalPadding: CGFloat = 5
        let gap: CGFloat = 13

        // Below the selection when there is room, else above it, else inside
        // along its bottom edge, so the label is never clipped off-screen.
        let belowY = rect.minY - size.height - gap
        let aboveY = rect.maxY + gap
        let labelY: CGFloat
        if belowY - verticalPadding >= bounds.minY {
            labelY = belowY
        } else if aboveY + size.height + verticalPadding <= bounds.maxY {
            labelY = aboveY
        } else {
            labelY = rect.minY + gap
        }
        let labelX = max(
            bounds.minX + horizontalPadding,
            min(rect.midX - size.width / 2, bounds.maxX - size.width - horizontalPadding)
        )

        let bgRect = NSRect(
            x: labelX - horizontalPadding,
            y: labelY - verticalPadding,
            width: size.width + horizontalPadding * 2,
            height: size.height + verticalPadding * 2
        )
        context.setFillColor(NSColor(white: 0.075, alpha: 0.94).cgColor)
        let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        context.addPath(bgPath)
        context.fillPath()

        text.draw(at: NSPoint(x: labelX, y: labelY))
    }

    /// `hint` follows the size in the label.
    func setSelectionRect(_ rect: CGRect?, pixelSize: CGSize?, hint: String? = nil) {
        guard selectionRect != rect || selectionPixelSize != pixelSize || selectionHint != hint else { return }
        selectionRect = rect
        selectionPixelSize = pixelSize
        selectionHint = hint
        needsDisplay = true
    }

    func showLastArea(_ rect: CGRect, hint: String?) {
        guard lastArea?.rect != rect || lastArea?.hint != hint else { return }
        lastArea = (rect, hint)
        needsDisplay = true
    }

    func clear() {
        lastArea = nil
        setSelectionRect(nil, pixelSize: nil)
        needsDisplay = true
    }

    func setMagnifierPointInScreen(_ point: NSPoint?) {
        guard let point else {
            magnifierView?.isHidden = true
            return
        }
        updateMagnifier(atScreenPoint: point)
    }

    private func updateMagnifier(atScreenPoint screenPoint: NSPoint) {
        guard showsMagnifier, let window, let magnifierSource else {
            magnifierView?.isHidden = true
            return
        }

        let magnifier = ensureMagnifierView()
        let point = NSPoint(
            x: screenPoint.x - window.frame.origin.x,
            y: screenPoint.y - window.frame.origin.y
        )

        magnifier.update(at: screenPoint, from: magnifierSource)
        magnifier.isHidden = false

        var frame = magnifier.frame
        frame.origin = NSPoint(
            x: point.x + magnifierInset,
            y: point.y + magnifierInset
        )
        if frame.maxX > bounds.maxX {
            frame.origin.x = point.x - magnifierInset - frame.width
        }
        if frame.maxY > bounds.maxY {
            frame.origin.y = point.y - magnifierInset - frame.height
        }
        frame.origin.x = max(bounds.minX, min(frame.origin.x, bounds.maxX - frame.width))
        frame.origin.y = max(bounds.minY, min(frame.origin.y, bounds.maxY - frame.height))
        magnifier.frame = frame
    }

    private func ensureMagnifierView() -> MagnifierView {
        if let magnifierView {
            return magnifierView
        }
        let magnifier = MagnifierView(frame: .zero)
        magnifier.isHidden = true
        addSubview(magnifier)
        magnifierView = magnifier
        return magnifier
    }
}
