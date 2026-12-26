import AppKit

/// Only drawing preferences are shared between documents. No document text,
/// image data, selection or history belongs in the defaults database.
struct EditorStyle: Codable, Equatable {
    private static let key = "editor.drawingStyle"
    let red, green, blue, alpha: CGFloat
    let strokeWidth, fontSize: CGFloat
    let highlighterWidth: CGFloat?
    let fontName: String
    let arrowStyle: ArrowStyle
    let counterStyle: CounterStyle

    init(_ tools: ToolManager) {
        let color = tools.strokeColor.usingColorSpace(.sRGB) ?? .red
        red = color.redComponent
        green = color.greenComponent
        blue = color.blueComponent
        alpha = color.alphaComponent
        strokeWidth = tools.strokeWidth
        highlighterWidth = tools.highlighterWidth
        fontName = tools.fontName
        fontSize = tools.fontSize
        arrowStyle = tools.arrowStyle
        counterStyle = tools.counterStyle
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }

    static func restore(into tools: ToolManager, from defaults: UserDefaults = .standard) {
        ToolGroup.restore(into: tools, from: defaults)
        guard let data = defaults.data(forKey: key),
              let style = try? JSONDecoder().decode(Self.self, from: data) else { return }
        tools.strokeColor = NSColor(srgbRed: style.red, green: style.green, blue: style.blue, alpha: style.alpha)
        tools.highlighterWidth = min(100, max(1, style.highlighterWidth ?? 20))
        tools.strokeWidth = min(20, max(1, style.strokeWidth))
        tools.fontName = style.fontName
        tools.fontSize = min(TextAnnotation.sizeRange.upperBound, max(TextAnnotation.sizeRange.lowerBound, style.fontSize))
        tools.arrowStyle = style.arrowStyle
        tools.counterStyle = style.counterStyle
    }
}

/// Each group is stored on its own, so editors that are open together don't
/// undo each other's choices.
extension ToolGroup {
    private var key: String { "editor.lastTool.\(rawValue)" }

    static func remember(_ tool: ToolType, in defaults: UserDefaults = .standard) {
        guard let group = containing(tool) else { return }
        defaults.set(tool.rawValue, forKey: group.key)
    }

    static func restore(into tools: ToolManager, from defaults: UserDefaults = .standard) {
        tools.restoreGroupTools(allCases.compactMap { defaults.string(forKey: $0.key).flatMap(ToolType.init) })
    }
}

extension ToolManager {
    func rememberStyle(of mark: any Annotation) {
        switch mark {
        case let arrow as ArrowAnnotation:
            strokeColor = arrow.color
            strokeWidth = arrow.strokeWidth
            arrowStyle = arrow.style
        case let text as TextAnnotation:
            strokeColor = text.color
            fontName = text.fontName
            fontSize = text.fontSize
        case let counter as CounterAnnotation:
            strokeColor = counter.color
            counterStyle = counter.style
        case let box as RectangleAnnotation where !box.isCover:
            strokeColor = box.strokeColor
            strokeWidth = box.strokeWidth
        case let ellipse as EllipseAnnotation:
            strokeColor = ellipse.strokeColor
            strokeWidth = ellipse.strokeWidth
        case let line as LineAnnotation:
            strokeColor = line.color
            strokeWidth = line.strokeWidth
        case let pen as PencilAnnotation:
            strokeColor = pen.color
            strokeWidth = pen.strokeWidth
        case let highlighter as HighlighterAnnotation:
            strokeColor = highlighter.color
            highlighterWidth = highlighter.strokeWidth
        default:
            break
        }
    }
}
