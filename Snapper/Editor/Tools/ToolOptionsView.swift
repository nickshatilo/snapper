import AppKit
import SwiftUI

struct ToolOptionsView: View {
    @Bindable var canvasState: CanvasState
    @Bindable var toolManager: ToolManager

    var body: some View {
        if toolManager.currentTool == .textSelect {
            HStack(spacing: 8) {
                let items = selectedAnnotations
                if items.count > 1 && editableSelectedAnnotations.isEmpty {
                    Text("\(items.count) selected").font(.caption).foregroundStyle(.secondary)
                }
                if let annotation = editableSelectedAnnotations.first {
                    selectedAnnotationEditor(annotation)
                }
                Divider().frame(height: 17)
                Button {
                    canvasState.removeAnnotations(ids: Set(items.map(\.id)))
                } label: {
                    Image(systemName: "trash").frame(width: 26, height: 26)
                }
                .buttonStyle(ToolButtonStyle(selected: false))
                .accessibilityLabel("Delete selection")
                .help("Delete selection (⌫)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(toolManager.currentTool.displayName).font(.headline)
                toolDefaults
            }
            .fixedSize()
            .padding(16)
        }
    }

    @ViewBuilder private var toolDefaults: some View {
        switch toolManager.currentTool {
        case .text:
            colorControls
            fontPicker($toolManager.fontName)
            InspectorSize(label: "Font size", value: $toolManager.fontSize, range: TextAnnotation.sizeRange, canvas: canvasState)

        case .pencil, .highlighter, .arrow, .rectangle, .ellipse, .line, .counter:
            colorControls
            if toolManager.currentTool == .highlighter {
                InspectorSize(label: "Stroke width", value: $toolManager.highlighterWidth, range: 1...100, canvas: canvasState)
            } else if toolManager.currentTool != .counter {
                strokeWidthControls
            }
            switch toolManager.currentTool {
            case .arrow:
                Picker("Style", selection: $toolManager.arrowStyle) {
                    ForEach(ArrowStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
            case .rectangle:
                rectangleFillOptions
                Slider(value: $toolManager.cornerRadius, in: 0...30) { Text("Radius") }
                    .frame(width: 190)
            case .ellipse:
                ellipseFillOptions
            case .line:
                Toggle("Dashed", isOn: $toolManager.isDashed)
            case .counter:
                Picker("Badge", selection: $toolManager.counterStyle) {
                    ForEach(CounterStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
            default:
                EmptyView()
            }

        case .blur:
            Slider(value: $toolManager.blurIntensity, in: 1...50) { Text("Intensity") }.frame(width: 190)
        case .spotlight:
            Slider(value: $toolManager.spotlightDimOpacity, in: 0.1...0.9) { Text("Dim background") }.frame(width: 220)
        case .pixelate:
            Slider(value: $toolManager.pixelateBlockSize, in: 4...40) { Text("Block size") }.frame(width: 190)
        case .textSelect, .cover, .hand, .ocr, .crop:
            EmptyView()
        }
    }

    private var selectedAnnotation: (any Annotation)? {
        guard let selectedAnnotationID = canvasState.selectedAnnotationID else {
            return selectedAnnotations.first
        }
        return canvasState.annotations.first(where: { $0.id == selectedAnnotationID })
            ?? selectedAnnotations.first
    }

    private var selectedAnnotations: [any Annotation] {
        canvasState.selectedAnnotations()
    }

    private var editableSelectedAnnotations: [any Annotation] {
        guard toolManager.currentTool == .textSelect, let selectedAnnotation else { return [] }
        let annotations = selectedAnnotations
        guard !annotations.isEmpty else { return [] }

        let selectedType = selectedAnnotation.type
        guard annotations.allSatisfy({ $0.type == selectedType }) else {
            return []
        }

        return [selectedAnnotation] + annotations.filter { $0.id != selectedAnnotation.id }
    }

    @ViewBuilder
    private func selectedAnnotationEditor(_ annotation: any Annotation) -> some View {
        if let text = annotation as? TextAnnotation {
            selectedTextEditor(text)
        } else if let arrow = annotation as? ArrowAnnotation {
            selectedArrowEditor(arrow)
        } else if annotation.type == .cover {
            Label("Solid cover", systemImage: "lock.fill").font(.callout)
        } else if let rectangle = annotation as? RectangleAnnotation {
            selectedRectangleEditor(rectangle)
        } else if let ellipse = annotation as? EllipseAnnotation {
            selectedEllipseEditor(ellipse)
        } else if let line = annotation as? LineAnnotation {
            selectedLineEditor(line)
        } else if let pencil = annotation as? PencilAnnotation {
            selectedStrokeEditor(
                fallbackColor: pencil.color,
                fallbackWidth: pencil.strokeWidth,
                colorGet: { ($0 as? PencilAnnotation)?.color },
                widthGet: { ($0 as? PencilAnnotation)?.strokeWidth },
                update: { annotation, color, width in
                    guard let pencil = annotation as? PencilAnnotation else { return nil }
                    return PencilAnnotation(
                        id: pencil.id,
                        points: pencil.points,
                        color: color,
                        strokeWidth: width
                    )
                }
            )
        } else if let highlighter = annotation as? HighlighterAnnotation {
            selectedStrokeEditor(
                fallbackColor: highlighter.color,
                fallbackWidth: highlighter.strokeWidth,
                colorGet: { ($0 as? HighlighterAnnotation)?.color },
                widthGet: { ($0 as? HighlighterAnnotation)?.strokeWidth },
                update: { annotation, color, width in
                    guard let highlighter = annotation as? HighlighterAnnotation else { return nil }
                    return HighlighterAnnotation(
                        id: highlighter.id,
                        start: highlighter.start,
                        end: highlighter.end,
                        color: color,
                        strokeWidth: width
                    )
                }
            )
        } else if let counter = annotation as? CounterAnnotation {
            selectedCounterEditor(counter)
        } else if let blur = annotation as? BlurAnnotation {
            selectedBlurEditor(blur)
        } else if let pixelate = annotation as? PixelateAnnotation {
            selectedPixelateEditor(pixelate)
        } else if let spotlight = annotation as? SpotlightAnnotation {
            selectedSpotlightEditor(spotlight)
        }
    }

    @ViewBuilder
    private func selectedTextEditor(_ text: TextAnnotation) -> some View {
        let size = textBinding(text, \.fontSize)
        colorControls(textBinding(text, \.color))
        Divider().frame(height: 17)
        fontPicker(textBinding(text, \.fontName))
        InspectorSize(label: "Font size", value: size, range: TextAnnotation.sizeRange, canvas: canvasState)
        HStack(spacing: 1) {
            textOption("Bold", "bold", textBinding(text, \.isBold))
            textOption("Italic", "italic", textBinding(text, \.isItalic))
            textOption("Text background", "character.square.fill", textBinding(text, \.hasBackground))
        }
    }

    private func textBinding<Value>(_ text: TextAnnotation, _ key: ReferenceWritableKeyPath<TextAnnotation, Value>,
                                    line: UInt = #line) -> Binding<Value> {
        selectedBinding(
            fallback: text[keyPath: key],
            get: { ($0 as? TextAnnotation)?[keyPath: key] },
            set: { annotation, value in
                guard let updated = (annotation as? TextAnnotation)?.copyText() else { return nil }
                updated[keyPath: key] = value
                return updated
            },
            undoSourceLine: line
        )
    }

    private func textOption(_ label: String, _ symbol: String, _ active: Binding<Bool>) -> some View {
        Button {
            canvasState.commitPendingEdits()
            active.wrappedValue.toggle()
        } label: {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 27, height: 27)
        }
        .buttonStyle(ToolButtonStyle(selected: active.wrappedValue))
        .accessibilityLabel(label)
        .help(label)
    }

    @ViewBuilder
    private func selectedArrowEditor(_ arrow: ArrowAnnotation) -> some View {
        colorControls(
            selectedBinding(
                fallback: arrow.color,
                get: { ($0 as? ArrowAnnotation)?.color },
                set: { annotation, value in
                    guard let arrow = annotation as? ArrowAnnotation else { return nil }
                    return ArrowAnnotation(
                        id: arrow.id,
                        start: arrow.start,
                        end: arrow.end,
                        color: value,
                        strokeWidth: arrow.strokeWidth,
                        style: arrow.style,
                        stepNumber: arrow.stepNumber
                    )
                }
            )
        )

        strokeWidthControls(
            selectedBinding(
                fallback: arrow.strokeWidth,
                get: { ($0 as? ArrowAnnotation)?.strokeWidth },
                set: { annotation, value in
                    guard let arrow = annotation as? ArrowAnnotation else { return nil }
                    return ArrowAnnotation(
                        id: arrow.id,
                        start: arrow.start,
                        end: arrow.end,
                        color: arrow.color,
                        strokeWidth: value,
                        style: arrow.style,
                        stepNumber: arrow.stepNumber
                    )
                }
            )
        )

        Picker(
            "Style",
            selection: selectedBinding(
                fallback: arrow.style,
                get: { ($0 as? ArrowAnnotation)?.style },
                set: { annotation, value in
                    guard let arrow = annotation as? ArrowAnnotation else { return nil }
                    return ArrowAnnotation(
                        id: arrow.id,
                        start: arrow.start,
                        end: arrow.end,
                        color: arrow.color,
                        strokeWidth: arrow.strokeWidth,
                        style: value,
                        stepNumber: arrow.stepNumber
                    )
                }
            )
        ) {
            ForEach(ArrowStyle.allCases, id: \.self) { style in
                Text(style.displayName).tag(style)
            }
        }
        .labelsHidden()
        .frame(width: 92)

        if selectedAnnotations.count == 1 {
            Button { canvasState.toggleStep() } label: {
                Label("Step", systemImage: "1.circle")
                    .padding(.horizontal, 7).frame(height: 28)
            }
            .buttonStyle(ToolButtonStyle(selected: arrow.stepNumber != nil))
            .help(arrow.stepNumber == nil ? "Turn arrow into a numbered step" : "Remove number")
        }
    }

    @ViewBuilder
    private func selectedRectangleEditor(_ rectangle: RectangleAnnotation) -> some View {
        colorControls(
            selectedBinding(
                fallback: rectangle.strokeColor,
                get: { ($0 as? RectangleAnnotation)?.strokeColor },
                set: { annotation, value in
                    guard let rectangle = annotation as? RectangleAnnotation else { return nil }
                    return RectangleAnnotation(
                        id: rectangle.id,
                        rect: rectangle.rect,
                        strokeColor: value,
                        fillColor: rectangle.fillColor,
                        strokeWidth: rectangle.strokeWidth,
                        cornerRadius: rectangle.cornerRadius,
                        rotationDegrees: rectangle.rotationDegrees
                    )
                }
            )
        )

        strokeWidthControls(
            selectedBinding(
                fallback: rectangle.strokeWidth,
                get: { ($0 as? RectangleAnnotation)?.strokeWidth },
                set: { annotation, value in
                    guard let rectangle = annotation as? RectangleAnnotation else { return nil }
                    return RectangleAnnotation(
                        id: rectangle.id,
                        rect: rectangle.rect,
                        strokeColor: rectangle.strokeColor,
                        fillColor: rectangle.fillColor,
                        strokeWidth: value,
                        cornerRadius: rectangle.cornerRadius,
                        rotationDegrees: rectangle.rotationDegrees
                    )
                }
            )
        )

        let fillEnabledBinding = selectedBinding(
            fallback: rectangle.fillColor != nil,
            get: { ($0 as? RectangleAnnotation).map { $0.fillColor != nil } },
            set: { annotation, value in
                guard let rectangle = annotation as? RectangleAnnotation else { return nil }
                let fill = value ? (rectangle.fillColor ?? rectangle.strokeColor.withAlphaComponent(0.3)) : nil
                return RectangleAnnotation(
                    id: rectangle.id,
                    rect: rectangle.rect,
                    strokeColor: rectangle.strokeColor,
                    fillColor: fill,
                    strokeWidth: rectangle.strokeWidth,
                    cornerRadius: rectangle.cornerRadius,
                    rotationDegrees: rectangle.rotationDegrees
                )
            }
        )
        Toggle("Fill", isOn: fillEnabledBinding)

        if fillEnabledBinding.wrappedValue {
            colorControls(
                selectedBinding(
                    fallback: rectangle.fillColor ?? rectangle.strokeColor.withAlphaComponent(0.3),
                    get: { annotation in
                        guard let rectangle = annotation as? RectangleAnnotation else { return nil }
                        return rectangle.fillColor ?? rectangle.strokeColor.withAlphaComponent(0.3)
                    },
                    set: { annotation, value in
                        guard let rectangle = annotation as? RectangleAnnotation else { return nil }
                        return RectangleAnnotation(
                            id: rectangle.id,
                            rect: rectangle.rect,
                            strokeColor: rectangle.strokeColor,
                            fillColor: value,
                            strokeWidth: rectangle.strokeWidth,
                            cornerRadius: rectangle.cornerRadius,
                            rotationDegrees: rectangle.rotationDegrees
                        )
                    }
                ),
                label: "Fill:"
            )
        }

        HStack(spacing: 4) {
            Text("Radius:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(
                value: selectedBinding(
                    fallback: rectangle.cornerRadius,
                    get: { ($0 as? RectangleAnnotation)?.cornerRadius },
                    set: { annotation, value in
                        guard let rectangle = annotation as? RectangleAnnotation else { return nil }
                        return RectangleAnnotation(
                            id: rectangle.id,
                            rect: rectangle.rect,
                            strokeColor: rectangle.strokeColor,
                            fillColor: rectangle.fillColor,
                            strokeWidth: rectangle.strokeWidth,
                            cornerRadius: value,
                            rotationDegrees: rectangle.rotationDegrees
                        )
                    }
                ),
                in: 0...30
            )
            .frame(width: 80)
        }
    }

    @ViewBuilder
    private func selectedEllipseEditor(_ ellipse: EllipseAnnotation) -> some View {
        colorControls(
            selectedBinding(
                fallback: ellipse.strokeColor,
                get: { ($0 as? EllipseAnnotation)?.strokeColor },
                set: { annotation, value in
                    guard let ellipse = annotation as? EllipseAnnotation else { return nil }
                    return EllipseAnnotation(
                        id: ellipse.id,
                        rect: ellipse.rect,
                        strokeColor: value,
                        fillColor: ellipse.fillColor,
                        strokeWidth: ellipse.strokeWidth,
                        rotationDegrees: ellipse.rotationDegrees
                    )
                }
            )
        )

        strokeWidthControls(
            selectedBinding(
                fallback: ellipse.strokeWidth,
                get: { ($0 as? EllipseAnnotation)?.strokeWidth },
                set: { annotation, value in
                    guard let ellipse = annotation as? EllipseAnnotation else { return nil }
                    return EllipseAnnotation(
                        id: ellipse.id,
                        rect: ellipse.rect,
                        strokeColor: ellipse.strokeColor,
                        fillColor: ellipse.fillColor,
                        strokeWidth: value,
                        rotationDegrees: ellipse.rotationDegrees
                    )
                }
            )
        )

        let fillEnabledBinding = selectedBinding(
            fallback: ellipse.fillColor != nil,
            get: { ($0 as? EllipseAnnotation).map { $0.fillColor != nil } },
            set: { annotation, value in
                guard let ellipse = annotation as? EllipseAnnotation else { return nil }
                let fill = value ? (ellipse.fillColor ?? ellipse.strokeColor.withAlphaComponent(0.3)) : nil
                return EllipseAnnotation(
                    id: ellipse.id,
                    rect: ellipse.rect,
                    strokeColor: ellipse.strokeColor,
                    fillColor: fill,
                    strokeWidth: ellipse.strokeWidth,
                    rotationDegrees: ellipse.rotationDegrees
                )
            }
        )
        Toggle("Fill", isOn: fillEnabledBinding)

        if fillEnabledBinding.wrappedValue {
            colorControls(
                selectedBinding(
                    fallback: ellipse.fillColor ?? ellipse.strokeColor.withAlphaComponent(0.3),
                    get: { annotation in
                        guard let ellipse = annotation as? EllipseAnnotation else { return nil }
                        return ellipse.fillColor ?? ellipse.strokeColor.withAlphaComponent(0.3)
                    },
                    set: { annotation, value in
                        guard let ellipse = annotation as? EllipseAnnotation else { return nil }
                        return EllipseAnnotation(
                            id: ellipse.id,
                            rect: ellipse.rect,
                            strokeColor: ellipse.strokeColor,
                            fillColor: value,
                            strokeWidth: ellipse.strokeWidth,
                            rotationDegrees: ellipse.rotationDegrees
                        )
                    }
                ),
                label: "Fill:"
            )
        }
    }

    @ViewBuilder
    private func selectedLineEditor(_ line: LineAnnotation) -> some View {
        colorControls(
            selectedBinding(
                fallback: line.color,
                get: { ($0 as? LineAnnotation)?.color },
                set: { annotation, value in
                    guard let line = annotation as? LineAnnotation else { return nil }
                    return LineAnnotation(
                        id: line.id,
                        start: line.start,
                        end: line.end,
                        color: value,
                        strokeWidth: line.strokeWidth,
                        isDashed: line.isDashed
                    )
                }
            )
        )

        strokeWidthControls(
            selectedBinding(
                fallback: line.strokeWidth,
                get: { ($0 as? LineAnnotation)?.strokeWidth },
                set: { annotation, value in
                    guard let line = annotation as? LineAnnotation else { return nil }
                    return LineAnnotation(
                        id: line.id,
                        start: line.start,
                        end: line.end,
                        color: line.color,
                        strokeWidth: value,
                        isDashed: line.isDashed
                    )
                }
            )
        )

        Toggle(
            "Dashed",
            isOn: selectedBinding(
                fallback: line.isDashed,
                get: { ($0 as? LineAnnotation)?.isDashed },
                set: { annotation, value in
                    guard let line = annotation as? LineAnnotation else { return nil }
                    return LineAnnotation(
                        id: line.id,
                        start: line.start,
                        end: line.end,
                        color: line.color,
                        strokeWidth: line.strokeWidth,
                        isDashed: value
                    )
                }
            )
        )
    }

    @ViewBuilder
    private func selectedStrokeEditor(
        fallbackColor: NSColor,
        fallbackWidth: CGFloat,
        colorGet: @escaping ((any Annotation) -> NSColor?),
        widthGet: @escaping ((any Annotation) -> CGFloat?),
        update: @escaping ((any Annotation, NSColor, CGFloat) -> (any Annotation)?)
    ) -> some View {
        let colorBinding = selectedBinding(
            fallback: fallbackColor,
            get: colorGet,
            set: { annotation, color in
                update(annotation, color, widthGet(annotation) ?? fallbackWidth)
            }
        )

        let widthBinding = selectedBinding(
            fallback: fallbackWidth,
            get: widthGet,
            set: { annotation, width in
                update(annotation, colorGet(annotation) ?? fallbackColor, width)
            }
        )

        colorControls(colorBinding)
        strokeWidthControls(widthBinding)
    }

    @ViewBuilder
    private func selectedCounterEditor(_ counter: CounterAnnotation) -> some View {
        colorControls(
            selectedBinding(
                fallback: counter.color,
                get: { ($0 as? CounterAnnotation)?.color },
                set: { annotation, value in
                    guard let counter = annotation as? CounterAnnotation else { return nil }
                    return CounterAnnotation(
                        id: counter.id,
                        position: counter.position,
                        value: counter.value,
                        style: counter.style,
                        color: value
                    )
                }
            )
        )

        Picker(
            "Style",
            selection: selectedBinding(
                fallback: counter.style,
                get: { ($0 as? CounterAnnotation)?.style },
                set: { annotation, value in
                    guard let counter = annotation as? CounterAnnotation else { return nil }
                    return CounterAnnotation(
                        id: counter.id,
                        position: counter.position,
                        value: counter.value,
                        style: value,
                        color: counter.color
                    )
                }
            )
        ) {
            ForEach(CounterStyle.allCases, id: \.self) { style in
                Text(style.displayName).tag(style)
            }
        }
        .frame(width: 120)
    }

    @ViewBuilder
    private func selectedBlurEditor(_ blur: BlurAnnotation) -> some View {
        Label("Blur", systemImage: "drop.halffull")
            .font(.caption)
            .foregroundStyle(.secondary)

        let intensityBinding = selectedBinding(
            fallback: blur.intensity,
            get: { ($0 as? BlurAnnotation)?.intensity },
            set: { annotation, value in
                guard let blur = annotation as? BlurAnnotation else { return nil }
                return BlurAnnotation(
                    id: blur.id,
                    rect: blur.rect,
                    intensity: value,
                    sourceImage: blur.sourceImage
                )
            }
        )

        HStack(spacing: 4) {
            Text("Intensity:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(value: intensityBinding, in: 1...50)
                .frame(width: 100)
        }
    }

    @ViewBuilder
    private func selectedPixelateEditor(_ pixelate: PixelateAnnotation) -> some View {
        Label("Pixelate", systemImage: "squareshape.split.3x3")
            .font(.caption)
            .foregroundStyle(.secondary)

        let blockSizeBinding = selectedBinding(
            fallback: pixelate.blockSize,
            get: { ($0 as? PixelateAnnotation)?.blockSize },
            set: { annotation, value in
                guard let pixelate = annotation as? PixelateAnnotation else { return nil }
                return PixelateAnnotation(
                    id: pixelate.id,
                    rect: pixelate.rect,
                    blockSize: value,
                    sourceImage: pixelate.sourceImage
                )
            }
        )

        HStack(spacing: 4) {
            Text("Block size:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(value: blockSizeBinding, in: 4...40)
                .frame(width: 100)
        }
    }

    @ViewBuilder
    private func selectedSpotlightEditor(_ spotlight: SpotlightAnnotation) -> some View {
        Label("Spotlight", systemImage: "flashlight.on.fill")
            .font(.caption)
            .foregroundStyle(.secondary)

        let dimBinding = selectedBinding(
            fallback: spotlight.dimOpacity,
            get: { ($0 as? SpotlightAnnotation)?.dimOpacity },
            set: { annotation, value in
                guard let spotlight = annotation as? SpotlightAnnotation else { return nil }
                return SpotlightAnnotation(
                    id: spotlight.id,
                    rect: spotlight.rect,
                    dimOpacity: value
                )
            }
        )

        HStack(spacing: 4) {
            Text("Dim:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(value: dimBinding, in: 0.1...0.9)
                .frame(width: 100)
        }
    }

    private func selectedBinding<Value>(
        fallback: @autoclosure @escaping () -> Value,
        get: @escaping ((any Annotation) -> Value?),
        set: @escaping ((any Annotation, Value) -> (any Annotation)?),
        undoSourceLine: UInt = #line
    ) -> Binding<Value> {
        // Each binding call site edits one property; its line identifies it so
        // a continuous gesture on that control (slider drag, colour panel,
        // typing) coalesces into one undo entry.
        let undoKey = "options:\(undoSourceLine)"
        return Binding(
            get: {
                guard let selectedAnnotation = editableSelectedAnnotations.first else {
                    return fallback()
                }
                return get(selectedAnnotation) ?? fallback()
            },
            set: { newValue in
                applyToEditableSelectedAnnotations(undoKey: undoKey) { annotation in
                    set(annotation, newValue)
                }
            }
        )
    }

    private func applyToEditableSelectedAnnotations(
        undoKey: String,
        _ transform: ((any Annotation) -> (any Annotation)?)
    ) {
        let annotations = editableSelectedAnnotations
        guard !annotations.isEmpty else { return }

        let primaryID = canvasState.selectedAnnotationID
        var updatedAnnotations: [any Annotation] = []

        for source in annotations {
            guard let updated = transform(source) else { continue }
            updated.zOrder = source.zOrder
            updated.isVisible = source.isVisible
            updatedAnnotations.append(updated)
        }

        guard !updatedAnnotations.isEmpty else { return }
        // One undo entry for the whole selection, coalesced across the gesture.
        canvasState.replaceAnnotations(updatedAnnotations, coalescingKey: undoKey)
        if let updated = updatedAnnotations.first { toolManager.rememberStyle(of: updated) }

        let selectionIDs = Set(annotations.map { $0.id })
        canvasState.selectedAnnotationIDs = selectionIDs
        if let primaryID, selectionIDs.contains(primaryID) {
            canvasState.selectedAnnotationID = primaryID
        } else {
            canvasState.selectedAnnotationID = annotations.first?.id
        }
    }

    private var colorControls: some View {
        colorControls($toolManager.strokeColor)
    }

    private func colorControls(_ colorBinding: Binding<NSColor>, label: String = "Color") -> some View {
        InlineColorPickerButton(selectedColor: colorBinding)
            .accessibilityLabel(label)
            .help("Choose color")
    }

    private var strokeWidthControls: some View {
        strokeWidthControls($toolManager.strokeWidth)
    }

    private func strokeWidthControls(_ widthBinding: Binding<CGFloat>) -> some View {
        InspectorSize(label: "Stroke width", value: widthBinding,
                      range: selectedAnnotation is HighlighterAnnotation ? 1...100 : 1...20, canvas: canvasState)
    }

    private func fontPicker(_ selection: Binding<String>) -> some View {
        let fonts = fontOptions(including: selection.wrappedValue)
        return Menu {
            Picker("Font", selection: selection) {
                ForEach(fonts, id: \.self) { fontName in
                    Text(fontName).tag(fontName)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(selection.wrappedValue).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 110, height: 27)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Font family")
    }

    private static let families = NSFontManager.shared.availableFontFamilies
        .filter { !$0.isEmpty }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

    private func fontOptions(including currentSelection: String) -> [String] {
        var fonts = Self.families
        if !currentSelection.isEmpty && !fonts.contains(currentSelection) {
            fonts.insert(currentSelection, at: 0)
        }
        return fonts
    }

    private var rectangleFillOptions: some View {
        fillOptions(label: "Fill")
    }

    private var ellipseFillOptions: some View {
        fillOptions(label: "Fill")
    }

    @ViewBuilder
    private func fillOptions(label: String) -> some View {
        Toggle(label, isOn: Binding(
            get: { toolManager.fillColor != nil },
            set: { isEnabled in
                if isEnabled {
                    let opacity = min(max(toolManager.fillOpacity, 0), 1)
                    toolManager.fillColor = toolManager.strokeColor.withAlphaComponent(opacity)
                } else {
                    toolManager.fillColor = nil
                }
            }
        ))

        if toolManager.fillColor != nil {
            InlineColorPickerButton(selectedColor: fillColorBinding)
                .accessibilityLabel("Fill color")
        }
    }

    private var fillColorBinding: Binding<NSColor> {
        Binding(
            get: {
                toolManager.fillColor ?? toolManager.strokeColor.withAlphaComponent(min(max(toolManager.fillOpacity, 0), 1))
            },
            set: { newColor in
                toolManager.fillColor = newColor
                toolManager.fillOpacity = newColor.alphaComponent
            }
        )
    }

}

private struct InlineColorPickerButton: View {
    @Binding var selectedColor: NSColor
    @State private var isPickerPresented = false

    var body: some View {
        Button {
            isPickerPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color(nsColor: selectedColor))
                    .overlay {
                        Circle()
                            .strokeBorder(Color.black.opacity(0.25), lineWidth: 1)
                    }
                    .frame(width: 17, height: 17)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 5)
        }
        .buttonStyle(ToolButtonStyle(selected: isPickerPresented))
        .popover(isPresented: $isPickerPresented, arrowEdge: .bottom) {
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach([NSColor.white, .black, .systemRed, .systemOrange, .systemYellow,
                             .systemGreen, .systemBlue, .systemPurple], id: \.self) { color in
                        Button {
                            selectedColor = color
                            isPickerPresented = false
                        } label: {
                            Circle().fill(Color(nsColor: color))
                                .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.accessibilityName)
                    }
                }
                InlineHSBColorPicker(selectedColor: $selectedColor)
            }
            .padding(12)
        }
    }
}

private struct InlineHSBColorPicker: View {
    @Binding var selectedColor: NSColor
    @State private var hue: CGFloat = 0
    @State private var saturation: CGFloat = 1
    @State private var brightness: CGFloat = 1
    @State private var opacity: CGFloat = 1
    init(selectedColor: Binding<NSColor>) {
        _selectedColor = selectedColor
        let rgb = selectedColor.wrappedValue.usingColorSpace(.deviceRGB) ?? .black
        _hue = State(initialValue: rgb.hueComponent)
        _saturation = State(initialValue: rgb.saturationComponent)
        _brightness = State(initialValue: rgb.brightnessComponent)
        _opacity = State(initialValue: rgb.alphaComponent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pick Color")
                .font(.caption)
                .foregroundStyle(.secondary)

            SaturationBrightnessField(
                hue: hue,
                saturation: $saturation,
                brightness: $brightness
            )
            .frame(width: 180, height: 120)

            HueField(hue: $hue)
                .frame(width: 180, height: 14)

            HStack(spacing: 8) {
                Text("Opacity")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)
                Slider(value: $opacity, in: 0...1)
                    .frame(width: 110)
                Text("\(Int(opacity * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
        }
        .onChange(of: hue) { _, _ in
            applyColor()
        }
        .onChange(of: saturation) { _, _ in
            applyColor()
        }
        .onChange(of: brightness) { _, _ in
            applyColor()
        }
        .onChange(of: opacity) { _, _ in
            applyColor()
        }
    }

    private func applyColor() {
        selectedColor = NSColor(
            calibratedHue: clamp01(hue),
            saturation: clamp01(saturation),
            brightness: clamp01(brightness),
            alpha: clamp01(opacity)
        )
    }

    private func clamp01(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}

private struct SaturationBrightnessField: View {
    let hue: CGFloat
    @Binding var saturation: CGFloat
    @Binding var brightness: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let knobX = min(max(saturation * width, 0), width)
            let knobY = min(max((1 - brightness) * height, 0), height)

            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: NSColor(calibratedHue: hue, saturation: 1, brightness: 1, alpha: 1)))

                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.white, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.clear, .black],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                Circle()
                    .strokeBorder(Color.white.opacity(0.95), lineWidth: 2)
                    .background(Circle().fill(Color.clear))
                    .frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .position(x: knobX, y: knobY)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.28), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let x = min(max(value.location.x, 0), width)
                        let y = min(max(value.location.y, 0), height)
                        saturation = width > 0 ? (x / width) : 0
                        brightness = height > 0 ? (1 - y / height) : 1
                    }
            )
        }
    }
}

private struct HueField: View {
    @Binding var hue: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let knobX = min(max(hue * width, 0), width)

            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                Circle()
                    .strokeBorder(Color.white.opacity(0.95), lineWidth: 2)
                    .background(Circle().fill(Color.clear))
                    .frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .position(x: knobX, y: proxy.size.height / 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.28), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let x = min(max(value.location.x, 0), width)
                        hue = width > 0 ? (x / width) : 0
                    }
            )
        }
    }
}
