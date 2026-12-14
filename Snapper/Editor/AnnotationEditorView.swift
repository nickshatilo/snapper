import SwiftUI

struct AnnotationEditorView: View {
    @State var canvasState: CanvasState
    @State var toolManager: ToolManager

    var body: some View {
        VStack(spacing: 0) {
            // Top tool options bar
            HStack(spacing: 10) {
                ScrollView(.horizontal) {
                    ToolOptionsView(canvasState: canvasState, toolManager: toolManager)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(height: 44)
                }
                .scrollBounceBehavior(.basedOnSize)

                if canvasState.isOCRProcessing {
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading text...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if toolManager.currentTool == .ocr {
                    Spacer()
                    Text(
                        canvasState.recognizedTextRegionCount > 0
                            ? "Detected \(canvasState.recognizedTextRegionCount) text regions"
                            : "No text detected"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .frame(height: 44)
            .padding(.trailing, 10)
            .background(.bar)

            Divider()

            HStack(spacing: 0) {
                // Left toolbar
                ToolbarView(toolManager: toolManager)
                    .frame(width: 54)
                    .background(.bar)
                    .zIndex(2)

                Divider()
                    .zIndex(2)

                // Canvas
                ZStack {
                    CanvasView(canvasState: canvasState, toolManager: toolManager)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipped()
                    .zIndex(1)
            }

            Divider()

            // Bottom status bar
            statusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable()
        .onKeyPress { keyPress in
            handleKeyPress(keyPress)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            ControlGroup {
                Button(action: { canvasState.undoManager.undo(state: canvasState) }) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(!canvasState.undoManager.canUndo)
                .help("Undo (⌘Z)")
                Button(action: { canvasState.undoManager.redo(state: canvasState) }) {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                }
                .disabled(!canvasState.undoManager.canRedo)
                .help("Redo (⌘⇧Z)")
            }
            .labelStyle(.iconOnly)
            .fixedSize()

            Spacer()
            Text("\(canvasState.imageWidth) × \(canvasState.imageHeight) px")
            Divider().frame(height: 14)
            Text("\(Int(canvasState.zoomLevel * 100))%")
                .accessibilityLabel("Zoom \(Int(canvasState.zoomLevel * 100)) percent")
            Spacer()

            Menu("Save") {
                Button("Save ⌘S", action: exportSave)
                Button("Save As… ⌘⇧S", action: exportSaveAs)
            } primaryAction: {
                exportSave()
            }
            .fixedSize()
            .help("Save (⌘S)")

            Button(action: exportToClipboard) {
                Label("Copy image", systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderedProminent)
            .help("Copy image (⌘C)")
        }
        .monospacedDigit()
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private func handleKeyPress(_ keyPress: KeyPress) -> KeyPress.Result {
        guard !isTextInputActive() else {
            return .ignored
        }

        // Tool shortcuts
        if keyPress.modifiers.isEmpty,
           let tool = ToolType.allCases.first(where: { $0.shortcutKey == keyPress.characters.uppercased() }) {
            toolManager.currentTool = tool
            return .handled
        }

        if keyPress.modifiers.contains(.command) {
            let characters = keyPress.characters.lowercased()

            if characters == "c", !keyPress.modifiers.contains(.shift) {
                exportToClipboard()
                return .handled
            }

            if characters == "s" {
                if keyPress.modifiers.contains(.shift) {
                    exportSaveAs()
                } else {
                    exportSave()
                }
                return .handled
            }

            if characters == "z" {
                if keyPress.modifiers.contains(.shift) {
                    canvasState.undoManager.redo(state: canvasState)
                } else {
                    canvasState.undoManager.undo(state: canvasState)
                }
                return .handled
            }

            if characters == "u" {
                if keyPress.modifiers.contains(.shift) {
                    canvasState.undoManager.redo(state: canvasState)
                } else {
                    canvasState.undoManager.undo(state: canvasState)
                }
                return .handled
            }
        }

        return .ignored
    }

    private func isTextInputActive() -> Bool {
        guard let keyWindow = NSApp.keyWindow,
              let firstResponder = keyWindow.firstResponder else {
            return false
        }

        if firstResponder is NSTextView {
            return true
        }

        if let view = firstResponder as? NSView {
            return view is NSTextField || view is NSSearchField
        }

        return false
    }

    private func exportToClipboard() {
        EditorExporter.copyToClipboard(canvasState, screen: NSApp.keyWindow?.screen)
    }

    private func exportSave() {
        EditorExporter.save(canvasState, options: saveOptions())
    }

    private func exportSaveAs() {
        EditorExporter.saveAs(canvasState, jpegQuality: saveOptions().jpegQuality)
    }

    /// The user's current save settings, read at export time so changes made
    /// while the editor is open apply.
    private func saveOptions() -> CaptureOptions {
        AnnotationEditorWindow.saveOptionsProvider?() ?? CaptureOptions()
    }

}
