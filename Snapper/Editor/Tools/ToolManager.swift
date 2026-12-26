import AppKit

@Observable
final class ToolManager {
    var currentTool: ToolType = .textSelect {
        didSet {
            // However a tool was chosen, its group's button shows it next.
            if let group = ToolGroup.containing(currentTool) { groupTools[group] = currentTool }
        }
    }
    private(set) var groupTools: [ToolGroup: ToolType] = [:]
    var strokeColor: NSColor = .systemRed {
        didSet {
            // Keep fill color in sync with stroke hue when fill is enabled.
            guard let fill = fillColor else { return }
            let alpha = fill.alphaComponent
            fillColor = strokeColor.withAlphaComponent(alpha)
        }
    }
    var strokeWidth: CGFloat = 3.0
    var highlighterWidth: CGFloat = 20
    var fillColor: NSColor? = nil
    var fillOpacity: CGFloat = 0.3 {
        didSet {
            let clampedOpacity = min(max(fillOpacity, 0), 1)
            guard let fill = fillColor else { return }
            fillColor = fill.withAlphaComponent(clampedOpacity)
        }
    }
    var fontSize: CGFloat = 16
    var fontName: String = "Helvetica"
    var arrowStyle: ArrowStyle = .straight
    var cornerRadius: CGFloat = 0
    var isDashed: Bool = false
    var blurIntensity: CGFloat = 10
    var pixelateBlockSize: CGFloat = 10
    var spotlightDimOpacity: CGFloat = 0.6
    var counterStyle: CounterStyle = .numbers

    // Active drawing state
    private var activeAnnotation: (any Annotation)?
    private var dragStartPoint: NSPoint?
    private var pencilPoints: [NSPoint] = []

    func tool(for group: ToolGroup) -> ToolType { groupTools[group] ?? group.tools[0] }

    func restoreGroupTools(_ tools: [ToolType]) {
        for tool in tools {
            if let group = ToolGroup.containing(tool) { groupTools[group] = tool }
        }
    }

    /// Next counter number, derived from the counters currently on the canvas
    /// so undo/delete of a counter is reflected in the next one placed.
    static func nextCounterValue(in annotations: [any Annotation]) -> Int {
        annotations.reduce(0) { highest, item in
            let value = (item as? CounterAnnotation)?.value ?? (item as? ArrowAnnotation)?.stepNumber ?? 0
            return max(highest, value)
        } + 1
    }

    func mouseDown(at point: NSPoint, canvasState: CanvasState) {
        dragStartPoint = point

        switch currentTool {
        case .textSelect:
            break
        case .ocr:
            break
        case .hand:
            break
        case .pencil:
            pencilPoints = [point]
        case .text:
            let annotation = TextAnnotation(
                position: point,
                text: TextAnnotation.placeholderText,
                fontName: fontName,
                fontSize: fontSize,
                color: strokeColor
            )
            canvasState.addAnnotation(annotation)
            canvasState.selectedAnnotationID = annotation.id
            canvasState.selectedAnnotationIDs = [annotation.id]
        case .counter:
            // A click places a badge. Dragging turns the same gesture into a leader arrow.
            activeAnnotation = CounterAnnotation(
                position: point, value: Self.nextCounterValue(in: canvasState.annotations),
                style: counterStyle, color: strokeColor
            )
            if let activeAnnotation { canvasState.annotations.append(activeAnnotation) }
        default:
            break
        }
    }

    func mouseDragged(to point: NSPoint, canvasState: CanvasState) {
        guard let start = dragStartPoint else { return }

        // Remove previous in-progress annotation
        if let active = activeAnnotation {
            canvasState.annotations.removeAll { $0.id == active.id }
        }

        let annotation: (any Annotation)?

        switch currentTool {
        case .textSelect:
            annotation = nil
        case .ocr:
            annotation = nil
        case .hand:
            annotation = nil
        case .arrow:
            annotation = ArrowAnnotation(
                start: start,
                end: point,
                color: strokeColor,
                strokeWidth: strokeWidth,
                style: arrowStyle
            )
        case .counter:
            let number = Self.nextCounterValue(in: canvasState.annotations)
            if hypot(start.x - point.x, start.y - point.y) * canvasState.zoomLevel < 6 {
                annotation = CounterAnnotation(position: start, value: number, style: counterStyle, color: strokeColor)
            } else {
                annotation = ArrowAnnotation(start: start, end: point, color: strokeColor,
                                             strokeWidth: strokeWidth, style: arrowStyle, stepNumber: number)
            }
        case .cover:
            let rect = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y)
            annotation = RectangleAnnotation(rect: rect.standardized, strokeColor: .black,
                                             fillColor: .black, strokeWidth: 0, isCover: true)
        case .rectangle:
            let rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
            annotation = RectangleAnnotation(
                rect: rect,
                strokeColor: strokeColor,
                fillColor: fillColor,
                strokeWidth: strokeWidth,
                cornerRadius: cornerRadius
            )
        case .ellipse:
            let rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
            annotation = EllipseAnnotation(
                rect: rect,
                strokeColor: strokeColor,
                fillColor: fillColor,
                strokeWidth: strokeWidth
            )
        case .line:
            annotation = LineAnnotation(
                start: start,
                end: point,
                color: strokeColor,
                strokeWidth: strokeWidth,
                isDashed: isDashed
            )
        case .pencil:
            pencilPoints.append(point)
            annotation = PencilAnnotation(
                points: pencilPoints,
                color: strokeColor,
                strokeWidth: strokeWidth
            )
        case .highlighter:
            annotation = HighlighterAnnotation(
                start: start,
                end: point,
                color: strokeColor,
                strokeWidth: highlighterWidth
            )
        case .blur:
            let rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
            annotation = BlurAnnotation(
                rect: rect,
                intensity: blurIntensity,
                sourceImage: canvasState.baseImage
            )
        case .pixelate:
            let rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
            annotation = PixelateAnnotation(
                rect: rect,
                blockSize: pixelateBlockSize,
                sourceImage: canvasState.baseImage
            )
        case .spotlight:
            let rect = CGRect(
                x: min(start.x, point.x),
                y: min(start.y, point.y),
                width: abs(point.x - start.x),
                height: abs(point.y - start.y)
            )
            annotation = SpotlightAnnotation(rect: rect, dimOpacity: spotlightDimOpacity)
        case .crop:
            annotation = nil
        default:
            annotation = nil
        }

        if let annotation {
            activeAnnotation = annotation
            canvasState.annotations.append(annotation)
            canvasState.selectedAnnotationID = annotation.id
        }
    }

    /// Escape abandons the provisional mark without touching undo or redo.
    func cancelDrawing(canvasState: CanvasState) {
        if let activeAnnotation {
            canvasState.annotations.removeAll { $0.id == activeAnnotation.id }
        }
        activeAnnotation = nil
        dragStartPoint = nil
        pencilPoints = []
    }

    @discardableResult
    func mouseUp(at point: NSPoint, canvasState: CanvasState) -> UUID? {
        var committedAnnotationID: UUID?

        if let active = activeAnnotation {
            // Commit the annotation properly via addAnnotation for undo support
            canvasState.annotations.removeAll { $0.id == active.id }
            if active is CropAnnotation {
                canvasState.annotations.removeAll { $0 is CropAnnotation }
            }
            canvasState.addAnnotation(active)
            canvasState.selectedAnnotationID = active.id
            canvasState.selectedAnnotationIDs = [active.id]
            committedAnnotationID = active.id
        }
        activeAnnotation = nil
        dragStartPoint = nil
        pencilPoints = []
        return committedAnnotationID
    }
}

enum ArrowStyle: String, CaseIterable, Codable {
    case straight, curved, tapered, outlined

    var displayName: String { rawValue.capitalized }
}

enum CounterStyle: String, CaseIterable, Codable {
    case numbers, letters, roman

    var displayName: String { rawValue.capitalized }

    func display(for value: Int) -> String {
        switch self {
        case .numbers: return "\(value)"
        case .letters: return letterLabel(value)
        case .roman: return romanNumeral(value)
        }
    }

    /// Spreadsheet-column labels (A…Z, AA, AB, …) so counters past 26 stay
    /// distinct instead of all reading "Z".
    private func letterLabel(_ num: Int) -> String {
        var result = ""
        var remaining = num
        while remaining > 0 {
            // Bijective base 26: there is no zero digit, so shift by one
            // before each division.
            remaining -= 1
            result.insert(Character(UnicodeScalar(UInt8(65 + remaining % 26))), at: result.startIndex)
            remaining /= 26
        }
        return result
    }

    private func romanNumeral(_ num: Int) -> String {
        let values = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1]
        let symbols = ["M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"]
        var result = ""
        var remaining = num
        for (i, value) in values.enumerated() {
            while remaining >= value {
                result += symbols[i]
                remaining -= value
            }
        }
        return result
    }
}
