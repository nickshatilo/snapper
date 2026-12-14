import SwiftUI

struct ToolbarView: View {
    @Bindable var toolManager: ToolManager

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(PrimaryToolGroup.allCases, id: \.self) { group in
                    if group == .text || group == .crop {
                        Divider().frame(width: 24).padding(.vertical, 3)
                    }
                    let selected = toolManager.currentTool.primaryGroup == group
                    let tool = selected ? toolManager.currentTool : ToolType.defaultTool(for: group)
                    let name = group.displayName == tool.displayName ? tool.displayName : "\(group.displayName) · \(tool.displayName)"
                    Button {
                        toolManager.currentTool = tool
                    } label: {
                        Image(systemName: selected ? tool.iconName : group.iconName)
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 38, height: 32)
                    }
                    .buttonStyle(ToolButtonStyle(selected: selected))
                    .accessibilityLabel(group.displayName)
                    .help("\(name) (\(tool.shortcutKey))")
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
