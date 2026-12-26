import SwiftUI

struct QuickAccessOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let manager: QuickAccessManager
    let thumbnailWidth: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if manager.unsavedNoticeCount > 0 {
                UnsavedNoticeRow(manager: manager)
            }
            ScrollView {
                LazyVStack(alignment: .trailing, spacing: 8) {
                    ForEach(manager.captures) { capture in
                        CaptureThumbnailView(
                            capture: capture,
                            manager: manager,
                            thumbnailWidth: thumbnailWidth - 8
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topTrailing)
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
            }
        }
        .frame(width: thumbnailWidth)
        .frame(maxHeight: .infinity, alignment: .topTrailing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: manager.captures.map(\.id))
        .scrollIndicators(.never)
        .background(Color.clear)
    }
}

/// Shown while unsaved captures keep the list over its limit. It never takes
/// focus or interrupts capturing.
struct UnsavedNoticeRow: View {
    let manager: QuickAccessManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("\(manager.unsavedNoticeCount) unsaved captures", systemImage: "exclamationmark.triangle")
                .monospacedDigit()
                .padding(.horizontal, 8)
                .frame(height: 24)
            HStack(spacing: 4) {
                button(manager.isSavingAll ? "Saving…" : "Save All", hint: "Saves every unsaved capture to your save folder") {
                    Task { await manager.saveAllUnsaved() }
                }
                button("Discard Oldest", hint: "Deletes the oldest unsaved capture, also from History. This can’t be undone.") {
                    manager.discardOldestUnsaved()
                }
            }
            .disabled(manager.isSavingAll)
            .opacity(manager.isSavingAll ? 0.5 : 1)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 8)
        .frame(height: QuickAccessManager.noticeHeight, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Unsaved captures")
    }

    private func button(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
        .buttonStyle(ToolButtonStyle(selected: false))
        .accessibilityHint(hint)
        .help(hint)
    }
}
