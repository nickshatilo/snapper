import SwiftUI

struct AnnotationEditorView: View {
    @Bindable var canvasState: CanvasState
    let toolManager: ToolManager
    let styleDefaults: UserDefaults
    @State private var showsFrame = false
    @State private var showsRedaction = false
    @State private var isDropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let footerHeight: CGFloat = 64

    var body: some View {
        VStack(spacing: 0) {
            if !canvasState.controlsHidden { header }
            CanvasView(canvasState: canvasState, toolManager: toolManager)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay(alignment: .top) {
                    if let size = canvasState.resizingFontSize, !canvasState.controlsHidden {
                        Text("\(Int(size)) px")
                            .font(.callout.monospacedDigit().weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.top, 12)
                            .allowsHitTesting(false)
                    }
                }
                .overlay {
                    if !canvasState.controlsHidden && !canvasState.showCommands && toolManager.currentTool == .textSelect &&
                        !canvasState.isInteracting && canvasState.selectedAnnotationID != nil {
                        SelectionInspector(canvasState: canvasState, toolManager: toolManager)
                    }
                }
            if !canvasState.controlsHidden { footer }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlayPreferenceValue(ToolGroupAnchors.self) { groupMenu($0) }
        .onChange(of: toolManager.currentTool) { _, tool in
            canvasState.openGroup = nil
            ToolGroup.remember(tool, in: styleDefaults)
        }
        .onChange(of: canvasState.controlsHidden) { canvasState.openGroup = nil }
        .onChange(of: canvasState.showCommands) { canvasState.openGroup = nil }
        .overlay {
            if canvasState.showCommands {
                Color.black.opacity(0.13).onTapGesture { closeCommands() }
                EditorCommands(commands: EditorCommand.available(in: canvasState), perform: perform, dismiss: closeCommands)
            }
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color("AccentColor"), lineWidth: 3)
                    .overlay {
                        Label("Open in a new editor", systemImage: "photo.badge.plus")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            AnnotationEditorWindow.openFiles(urls)
            return urls.contains(where: \.isFileURL)
        } isTargeted: { isDropTarget = $0 }
        .ignoresSafeArea(.container, edges: .top)
        // The window takes its smallest size from here, plus its title bar.
        .frame(minWidth: 600, minHeight: 368)
        .onChange(of: EditorStyle(toolManager)) { _, style in style.save(to: styleDefaults) }
        .onKeyPress { key in
            guard !canvasState.showCommands, !(NSApp.keyWindow?.firstResponder is NSTextView) else { return .ignored }
            if key.modifiers.isEmpty, let tool = ToolType.allCases.first(where: { $0.shortcutKey == key.characters.uppercased() }) {
                select(tool)
                return .handled
            }
            return .ignored
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Text((canvasState.lastSavedURL ?? canvasState.sourceURL)?.lastPathComponent ?? "Screenshot")
                .font(.headline).lineLimit(1).truncationMode(.middle)
                .layoutPriority(-1)
            Spacer(minLength: 4)
            headerButton(.undo).disabled(!canvasState.undoManager.canUndo)
            headerButton(.redo).disabled(!canvasState.undoManager.canRedo)
            Divider().frame(height: 17).padding(.horizontal, 4)
            headerButton(.smartRedact, active: showsRedaction)
                .popover(isPresented: $showsRedaction) { SmartRedactionView(canvasState: canvasState) }
            headerButton(.frameSettings, active: canvasState.presentation.enabled || showsFrame)
                .popover(isPresented: $showsFrame) { PresentationOptions(canvasState: canvasState) }
            Divider().frame(height: 17).padding(.horizontal, 4)
            Menu("Save") {
                Button("Save    ⌘S") { perform(.save) }
                Button("Save As…    ⇧⌘S") { perform(.saveAs) }
            } primaryAction: { perform(.save) }
            .fixedSize()
            .help("Save (⌘S)")
            Button { perform(.copy) } label: {
                Label("Copy image", systemImage: "doc.on.doc")
                    .fontWeight(.medium)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .foregroundStyle(.white)
                    .background(Color("AccentColor"), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .help("Copy image (⌘C)")
        }
        .padding(.leading, 86)
        .padding(.trailing, 14)
        .frame(height: 44)
    }

    private func headerButton(_ command: EditorCommand, active: Bool = false) -> some View {
        let info = command.info
        return Button { perform(command) } label: {
            Image(systemName: info.icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 29)
        }
        .buttonStyle(ToolButtonStyle(selected: active))
        .accessibilityLabel(info.title)
        .help(info.shortcut.isEmpty ? info.title : "\(info.title) (\(info.shortcut))")
    }

    private var footer: some View {
        ZStack {
            if toolManager.currentTool == .crop {
                HStack(spacing: 10) {
                    Button("Cancel") { select(.textSelect) }.help("Cancel crop (Esc)")
                    Button("Apply crop") { perform(.applyCrop) }
                        .buttonStyle(.borderedProminent)
                        .help("Apply crop (Return)")
                }
            } else if toolManager.currentTool == .ocr {
                HStack(spacing: 10) {
                    if canvasState.isOCRProcessing {
                        ProgressView().controlSize(.small)
                        Text("Reading text…")
                    } else if canvasState.recognizedTextRegionCount == 0 {
                        Text("No text found").foregroundStyle(.secondary)
                    } else {
                        Button("Select all") { canvasState.selectRecognizedText?() }.help("Select all text (⌘A)")
                        Button("Copy text") { canvasState.copyRecognizedText?() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canvasState.hasSelectedText)
                            .help("Drag over text, then copy (⌘C)")
                    }
                    Button("Done") { select(.textSelect) }
                }
            } else {
                ToolbarView(canvasState: canvasState, toolManager: toolManager, select: select, showGroup: showGroup)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) {
            let pad = Int(canvasState.presentation.padding) * 2
            let crop = canvasState.activeCropPixelRect()
            let width = crop.map { Int($0.width) } ?? canvasState.imageWidth
            let height = crop.map { Int($0.height) } ?? canvasState.imageHeight
            Text("\(width + pad) × \(height + pad)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Export dimensions in pixels")
        }
        .overlay(alignment: .trailing) {
            Menu {
                ForEach([EditorCommand.zoomFit, .zoomActual, .zoomIn, .zoomOut], id: \.self) { command in
                    Button(command.info.title + "    " + command.info.shortcut) { perform(command) }
                }
            } label: {
                Text("\(max(1, Int((canvasState.zoomLevel * 100).rounded())))%")
                    .font(.caption.monospacedDigit())
            }
            .fixedSize()
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Zoom")
            .accessibilityValue("\(max(1, Int((canvasState.zoomLevel * 100).rounded())))%")
            .help("Change zoom. Hold Space to pan.")
        }
        .padding(.horizontal, 16)
        .frame(height: Self.footerHeight)
        .background {
            if canvasState.openGroup != nil { ClickCatcher { showGroup(nil, animated: true) } }
        }
    }

    private func groupMenu(_ anchors: [ToolGroup: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            if let group = canvasState.openGroup, let anchor = anchors[group] {
                let button = proxy[anchor]
                // The toolbar stays usable. A click anywhere else only closes the menu.
                ClickCatcher { showGroup(nil, animated: true) }
                    .padding(.bottom, Self.footerHeight)
                    .transition(.identity)
                    .accessibilityHidden(true)
                ToolGroupMenu(
                    group: group, lastUsed: toolManager.tool(for: group), current: toolManager.currentTool,
                    select: select, dismiss: { showGroup(nil, animated: false) }
                )
                .id(group)
                .frame(width: 0, height: 0, alignment: .bottom)
                .position(x: button.midX, y: button.minY - 14)
                .transition(.scale(scale: 0.97, anchor: UnitPoint(
                    x: button.midX / proxy.size.width, y: button.minY / proxy.size.height
                )).combined(with: .opacity))
            }
        }
    }

    private func showGroup(_ group: ToolGroup?, animated: Bool) {
        guard canvasState.openGroup != group else { return }
        withAnimation(animated && !reduceMotion ? (group == nil ? ToolGroup.closing : ToolGroup.opening) : nil) {
            canvasState.openGroup = group
        }
        if group == nil { canvasState.focusCanvas?() }
    }

    private func select(_ tool: ToolType) {
        showGroup(nil, animated: NSApp.isHandlingClick)
        canvasState.commitPendingEdits()
        if toolManager.currentTool == .crop, tool != .crop {
            canvasState.annotations.removeAll { $0 is CropAnnotation }
            canvasState.selectedAnnotationIDs = []
            canvasState.selectedAnnotationID = nil
        }
        if tool != .textSelect {
            canvasState.selectedAnnotationIDs = []
            canvasState.selectedAnnotationID = nil
        }
        toolManager.currentTool = tool
        canvasState.focusCanvas?()
    }

    private func closeCommands() {
        canvasState.showCommands = false
        canvasState.focusCanvas?()
    }

    private func perform(_ command: EditorCommand) {
        showGroup(nil, animated: NSApp.isHandlingClick)
        if canvasState.showCommands { closeCommands() }
        canvasState.commitPendingEdits()
        switch command {
        case .tool(let tool): select(tool)
        case .smartRedact:
            canvasState.controlsHidden = false
            select(.textSelect)
            showsRedaction = true
        case .presentation: canvasState.togglePresentation()
        case .frameSettings:
            canvasState.controlsHidden = false
            showsFrame = true
        case .step: canvasState.toggleStep()
        case .bringForward:
            if let id = canvasState.selectedAnnotationID { canvasState.bringAnnotationToFront(id: id) }
        case .applyCrop:
            if canvasState.applyActiveCrop() { select(.textSelect) }
        case .zoomIn, .zoomOut, .zoomFit, .zoomActual:
            canvasState.changeZoom?(command)
        case .duplicate: canvasState.duplicateSelection()
        case .delete: canvasState.removeAnnotations(ids: Set(canvasState.selectedAnnotations().map(\.id)))
        case .controls: canvasState.controlsHidden.toggle()
        case .undo: canvasState.undoManager.undo(state: canvasState)
        case .redo: canvasState.undoManager.redo(state: canvasState)
        case .copy: EditorExporter.copyToClipboard(canvasState, screen: NSApp.keyWindow?.screen)
        case .save: EditorExporter.save(canvasState, options: AnnotationEditorWindow.saveOptionsProvider?() ?? CaptureOptions())
        case .saveAs: EditorExporter.saveAs(canvasState, jpegQuality: AnnotationEditorWindow.saveOptionsProvider?().jpegQuality ?? 0.9)
        case .openImage: AnnotationEditorWindow.chooseImages()
        }
    }
}

private struct SelectionInspector: View {
    let canvasState: CanvasState
    let toolManager: ToolManager
    @State private var hoverPosition: CGPoint?
    @State private var panelSize = CGSize(width: 380, height: 42)

    var body: some View {
        GeometryReader { proxy in
            let items = canvasState.selectedAnnotations()
            if !items.isEmpty && !items.contains(where: { $0 is CropAnnotation }) {
                let anchor = position(for: items, in: proxy.size)
                ToolOptionsView(canvasState: canvasState, toolManager: toolManager)
                    .fixedSize()
                    .editorPanel()
                    .background {
                        GeometryReader { panel in
                            Color.clear.onChange(of: panel.size, initial: true) { _, size in panelSize = size }
                        }
                    }
                    // Keep the controls under the pointer when a size change
                    // moves the frame they normally follow.
                    .onHover { hoverPosition = $0 ? anchor : nil }
                    .onChange(of: proxy.size) { hoverPosition = nil }
                    .onChange(of: canvasState.selectedAnnotationID) { hoverPosition = nil }
                    .position(hoverPosition ?? anchor)
            }
        }
    }

    private func position(for marks: [any Annotation], in size: CGSize) -> CGPoint {
        func screenFrame(_ mark: any Annotation) -> CGRect {
            let frame = CanvasAlignment.frame(of: mark)
            let zoom = canvasState.zoomLevel
            return CGRect(x: canvasState.panOffset.x + zoom * frame.minX,
                          y: size.height - canvasState.panOffset.y - zoom * frame.maxY,
                          width: frame.width * zoom, height: frame.height * zoom)
        }
        let rect = marks.reduce(CGRect.null) { $0.union(screenFrame($1)) }
        let w = panelSize.width, h = panelSize.height
        let x = max(6, min(size.width - w - 6, rect.midX - w / 2))
        let y = max(6, min(size.height - h - 6, rect.midY - h / 2))
        let origins = [
            CGPoint(x: x, y: rect.minY - h - 24),
            CGPoint(x: rect.minX - w - 24, y: y), CGPoint(x: rect.maxX + 24, y: y),
            CGPoint(x: x, y: rect.maxY + 24)
        ]
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
        let candidates = origins.map { CGRect(origin: $0, size: panelSize) }.filter { bounds.contains($0) }
        let clear = candidates.first { panel in
            !canvasState.annotations.contains { $0.isVisible && screenFrame($0).intersects(panel) }
        }
        let best = clear ?? candidates.first ?? CGRect(x: x, y: 6, width: w, height: h)
        return CGPoint(x: best.midX, y: best.midY)
    }
}
