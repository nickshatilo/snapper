import SwiftUI

enum EditorCommand: Hashable {
    case tool(ToolType)
    case smartRedact, presentation, frameSettings, step, duplicate, delete, controls
    case undo, redo, copy, save, saveAs, openImage, applyCrop, bringForward, zoomIn, zoomOut, zoomFit, zoomActual

    var info: (title: String, icon: String, shortcut: String) {
        switch self {
        case .tool(let tool): return (tool.displayName, tool.iconName, tool.shortcutKey)
        case .smartRedact: return ("Smart redaction", "eye.slash", "")
        case .presentation: return ("Toggle presentation", "photo.on.rectangle", "")
        case .frameSettings: return ("Background and padding", "slider.horizontal.3", "")
        case .step: return ("Toggle arrow number", "1.circle", "")
        case .duplicate: return ("Duplicate", "plus.square.on.square", "⌘D")
        case .delete: return ("Delete selection", "trash", "⌫")
        case .controls: return ("Toggle controls", "rectangle.expand.vertical", "Tab")
        case .applyCrop: return ("Apply crop", "crop", "↩")
        case .bringForward: return ("Bring to front", "square.2.layers.3d.top.filled", "")
        case .zoomIn: return ("Zoom in", "plus.magnifyingglass", "⌘+")
        case .zoomOut: return ("Zoom out", "minus.magnifyingglass", "⌘−")
        case .zoomActual: return ("Zoom to 100%", "1.magnifyingglass", "⌘1")
        case .zoomFit: return ("Fit to window", "arrow.up.left.and.arrow.down.right", "⌘0")
        case .undo: return ("Undo", "arrow.uturn.backward", "⌘Z")
        case .redo: return ("Redo", "arrow.uturn.forward", "⇧⌘Z")
        case .copy: return ("Copy image", "doc.on.doc", "⌘C")
        case .save: return ("Save", "square.and.arrow.down", "⌘S")
        case .saveAs: return ("Save as…", "folder", "⇧⌘S")
        case .openImage: return ("Open image…", "photo.badge.plus", "⌘O")
        }
    }

    static func available(in state: CanvasState) -> [Self] {
        var list: [Self] = [.smartRedact, .presentation, .frameSettings]
        let selection = state.selectedAnnotations()
        if state.activeCropPixelRect() != nil { list.append(.applyCrop) }
        if selection.count == 1, selection.first is ArrowAnnotation { list.append(.step) }
        if !selection.isEmpty && !selection.contains(where: { $0 is CropAnnotation }) {
            list += [.duplicate, .delete]
            if selection.count == 1 && selection.first?.type != .cover { list.append(.bringForward) }
        }
        list += ToolType.allCases.map { .tool($0) }
        if state.undoManager.canUndo { list.append(.undo) }
        if state.undoManager.canRedo { list.append(.redo) }
        return list + [.zoomIn, .zoomOut, .zoomFit, .zoomActual, .controls, .copy, .save, .saveAs, .openImage]
    }
}

struct EditorCommands: View {
    let commands: [EditorCommand]
    let perform: (EditorCommand) -> Void
    let dismiss: () -> Void
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    private var matches: [EditorCommand] {
        let term = query.trimmingCharacters(in: .whitespaces)
        if term.isEmpty { return commands }
        return commands.filter {
            $0.info.title.localizedCaseInsensitiveContains(term) || $0.info.shortcut == term.uppercased()
        }.sorted { $0.info.shortcut == term.uppercased() && $1.info.shortcut != term.uppercased() }
    }

    var body: some View {
        let results = matches
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a tool or action", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onSubmit { if results.indices.contains(index) { perform(results[index]) } }
                    .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .onKeyPress(.downArrow) { index = max(0, min(index + 1, results.count - 1)); return .handled }
                Button("Esc", action: dismiss).buttonStyle(.borderless).keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 1) {
                        if results.isEmpty { Text("No matching tools").foregroundStyle(.secondary).padding() }
                        ForEach(Array(results.enumerated()), id: \.element) { offset, item in
                            Button { perform(item) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: item.info.icon).frame(width: 23)
                                    Text(item.info.title)
                                    Spacer()
                                    Text(item.info.shortcut).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 9)
                                .frame(height: 32)
                                .contentShape(Rectangle())
                                .background(index == offset ? Color.accentColor.opacity(0.15) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .id(offset)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: index) { reader.scrollTo(index) }
                .onChange(of: query) { reader.scrollTo(0, anchor: .top) }
            }
        }
        .frame(width: 382, height: 285)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .editorPanel()
        .onAppear { focused = true }
    }
}
