import SwiftUI

struct ToolbarView: View {
    @Bindable var canvasState: CanvasState
    let toolManager: ToolManager
    let select: (ToolType) -> Void
    let showGroup: (ToolGroup?, _ animated: Bool) -> Void
    @State private var showsOptions = false

    var body: some View {
        HStack(spacing: 2) {
            toolButton(.textSelect)
            separator
            toolButton(.arrow)
            groupButton(.shapes)
            toolButton(.text)
            groupButton(.draw)
            toolButton(.counter)
            groupButton(.hide)
            toolButton(.crop)
            if toolManager.currentTool == .hand { toolButton(.hand) }
            separator
            if ![.textSelect, .hand, .ocr, .cover, .crop].contains(toolManager.currentTool) {
                Button {
                    showGroup(nil, true)
                    showsOptions.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 34, height: 32)
                }
                .buttonStyle(ToolButtonStyle(selected: showsOptions))
                .accessibilityLabel("Tool settings")
                .help("Tool settings")
                .popover(isPresented: $showsOptions, arrowEdge: .top) {
                    ToolOptionsView(canvasState: canvasState, toolManager: toolManager)
                }
            }
            Button {
                canvasState.commitPendingEdits()
                canvasState.showCommands.toggle()
            } label: {
                Image(systemName: "ellipsis").frame(width: 34, height: 32)
            }
            .buttonStyle(ToolButtonStyle(selected: canvasState.showCommands))
            .accessibilityLabel("All tools and actions")
            .help("All tools and actions (⌘K)")
        }
        .padding(5)
        .editorPanel()
        .onChange(of: toolManager.currentTool) { showsOptions = false }
    }

    private var separator: some View {
        Divider().frame(height: 18).padding(.horizontal, 4)
    }

    private func toolButton(_ tool: ToolType) -> some View {
        let active = toolManager.currentTool == tool
        return Button { select(tool) } label: {
            ToolIcon(tool: tool, active: active)
        }
        .buttonStyle(ToolButtonStyle(selected: false))
        .accessibilityLabel(tool.displayName)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("\(tool.displayName) (\(tool.shortcutKey))")
    }

    private func groupButton(_ group: ToolGroup) -> some View {
        let tool = toolManager.tool(for: group)
        return ToolGroupButton(
            group: group, tool: tool, active: toolManager.currentTool == tool,
            isOpen: canvasState.openGroup == group, select: { select(tool) }, show: showGroup
        )
    }
}

extension View {
    func editorPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.10)))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
    }
}
