import SwiftUI

/// Tools that share one toolbar button, which shows the last one used.
enum ToolGroup: String, CaseIterable {
    case shapes, draw, hide

    var tools: [ToolType] {
        switch self {
        case .shapes: return [.rectangle, .ellipse, .line, .spotlight]
        case .draw: return [.pencil, .highlighter]
        case .hide: return [.cover, .blur, .pixelate]
        }
    }

    var menuName: String {
        switch self {
        case .shapes: return "More shapes"
        case .draw: return "More drawing tools"
        case .hide: return "More ways to hide"
        }
    }

    static func containing(_ tool: ToolType) -> ToolGroup? {
        allCases.first { $0.tools.contains(tool) }
    }

    static let opening = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.15)
    static let closing = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.1)
}

/// Where each group's button is, so the editor can draw the open menu above
/// the canvas instead of inside the toolbar.
struct ToolGroupAnchors: PreferenceKey {
    static let defaultValue: [ToolGroup: Anchor<CGRect>] = [:]
    static func reduce(value: inout [ToolGroup: Anchor<CGRect>], nextValue: () -> [ToolGroup: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct ToolGroupButton: View {
    let group: ToolGroup
    let tool: ToolType
    let active: Bool
    let isOpen: Bool
    let select: () -> Void
    let show: (ToolGroup?, _ animated: Bool) -> Void
    @State private var held = false
    @State private var overMark = false

    var body: some View {
        Button {
            // Letting go after a hold must not also pick the tool.
            if held { held = false } else { select() }
        } label: {
            ToolIcon(tool: tool, active: active)
        }
        .buttonStyle(ToolButtonStyle(selected: false))
        // An open group isn't a chosen tool, so it only looks hovered.
        .background(Color.primary.opacity(isOpen || overMark ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 9))
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.3).onEnded { _ in
            held = true
            show(group, true)
        })
        .accessibilityLabel(tool.displayName)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityAction(.showMenu) { show(group, false) }
        .help("\(tool.displayName) (\(tool.shortcutKey)). Hold for \(group.menuName.lowercased()).")
        .overlay(alignment: .bottomTrailing) {
            Button { show(isOpen ? nil : group, NSApp.isHandlingClick) } label: {
                CornerMark()
                    .fill(active ? Color.white : .primary)
                    .opacity(overMark || isOpen ? 1 : 0.6)
                    .frame(width: 5, height: 5)
                    .padding(4)
                    .frame(width: 14, height: 14, alignment: .bottomTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { overMark = $0 }
            .accessibilityLabel(group.menuName)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .help(group.menuName)
        }
        .overlay { ClickCatcher(secondaryOnly: true) { show(group, true) }.accessibilityHidden(true) }
        .anchorPreference(key: ToolGroupAnchors.self, value: .bounds) { [group: $0] }
        .onChange(of: isOpen) { if !isOpen { held = false } }
    }
}

struct ToolIcon: View {
    let tool: ToolType
    let active: Bool

    var body: some View {
        Image(systemName: tool.iconName)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(active ? Color.white : .primary)
            .frame(width: 35, height: 32)
            .background(active ? Color("AccentColor") : .clear, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct CornerMark: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

struct ToolGroupMenu: View {
    let group: ToolGroup
    let current: ToolType
    let select: (ToolType) -> Void
    let dismiss: () -> Void
    @State private var highlighted: ToolType
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var spoken: ToolType?

    init(group: ToolGroup, lastUsed: ToolType, current: ToolType,
         select: @escaping (ToolType) -> Void, dismiss: @escaping () -> Void) {
        self.group = group
        self.current = current
        self.select = select
        self.dismiss = dismiss
        _highlighted = State(initialValue: lastUsed)
    }

    var body: some View {
        VStack(spacing: 1) {
            ForEach(group.tools, id: \.self) { tool in
                Button { select(tool) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tool.iconName).frame(width: 23)
                        Text(tool.displayName)
                        Spacer()
                        Text(tool.shortcutKey).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                    .background(highlighted == tool ? Color.accentColor.opacity(0.15) : .clear,
                                in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .onHover { if $0 { highlighted = tool } }
                .accessibilityLabel(tool.displayName)
                .accessibilityAddTraits(current == tool ? .isSelected : [])
                .accessibilityFocused($spoken, equals: tool)
            }
        }
        .padding(5)
        .frame(width: 176)
        .editorPanel()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group.menuName)
        .accessibilityAction(.escape, dismiss)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.return) { select(highlighted); return .handled }
        .onKeyPress(.space) { select(highlighted); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onKeyPress(.tab) { dismiss(); return .handled }
        .onAppear {
            focused = true
            spoken = highlighted
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let tools = group.tools
        let index = (tools.firstIndex(of: highlighted) ?? 0) + step
        highlighted = tools[min(max(index, 0), tools.count - 1)]
        spoken = highlighted
        return .handled
    }
}

/// SwiftUI on macOS reports neither right-clicks nor clicks on empty space
/// that may belong to a window's title bar.
struct ClickCatcher: NSViewRepresentable {
    var secondaryOnly = false
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.secondaryOnly = secondaryOnly
        view.action = action
    }

    final class CatcherView: NSView {
        var secondaryOnly = false
        var action: () -> Void = {}
        override var mouseDownCanMoveWindow: Bool { false }

        /// Leaves ordinary clicks and hovering to the button underneath.
        override func hitTest(_ point: NSPoint) -> NSView? {
            !secondaryOnly || NSApp.currentEvent?.isSecondaryClick == true ? super.hitTest(point) : nil
        }

        override func mouseDown(with event: NSEvent) { action() }
        override func rightMouseDown(with event: NSEvent) { action() }
    }
}

private extension NSEvent {
    var isSecondaryClick: Bool {
        type == .rightMouseDown || (type == .leftMouseDown && modifierFlags.contains(.control))
    }
}

extension NSApplication {
    /// Tells a click from a key press, which never animates.
    var isHandlingClick: Bool {
        [.leftMouseDown, .leftMouseUp, .rightMouseDown].contains(currentEvent?.type)
    }
}
