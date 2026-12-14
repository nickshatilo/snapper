import SwiftUI

/// Consistent selection and press treatment for editor, settings and overlay controls.
/// Selection is immediate so repeatedly switching tools never queues animation.
struct ToolButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let accent = colorScheme == .dark ? Color(red: 0.66, green: 0.76, blue: 1) : Color("AccentColor")
        configuration.label
            .foregroundStyle(selected ? accent : .primary)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? accent.opacity(0.11) : Color.primary.opacity(hovering ? 0.07 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? accent.opacity(0.16) : .clear)
            }
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.62 : 1)
            .onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
