import SwiftUI
import UniformTypeIdentifiers

struct CaptureThumbnailView: View {
    let capture: QuickAccessCapture
    let manager: QuickAccessManager
    let thumbnailWidth: CGFloat
    @State private var isHovering = false
    /// Which part the keyboard or VoiceOver is on: the picture, or a button by
    /// its symbol.
    @FocusState private var keyboardFocus: String?
    @AccessibilityFocusState private var voiceOverFocus: String?
    private static let picture = "picture"

    /// The keyboard's place is remembered while it is in another window.
    private var hasFocus: Bool {
        voiceOverFocus != nil || (keyboardFocus != nil && manager.hasKeyboard)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(capture.thumbnail, scale: 1.0, label: Text("Screenshot"))
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: thumbnailWidth, maxHeight: 170)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.white.opacity(isHovering || hasFocus ? 0.95 : 0.7), lineWidth: 1.5)
                }
                .shadow(color: Color.black.opacity(0.25), radius: 6, y: 2)
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .onTapGesture {
                    manager.openInEditor(capture)
                }
                .focusable(interactions: manager.isKeyboardInvited ? .automatic : .activate)
                .focused($keyboardFocus, equals: Self.picture)
                .accessibilityFocused($voiceOverFocus, equals: Self.picture)
                .onKeyPress(.return) {
                    manager.openInEditor(capture)
                    return .handled
                }

            if isHovering || hasFocus {
                actionButtons
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .onHover { hovering in
            isHovering = hovering
            manager.setUse(.hover(capture.id), hovering)
        }
        .onChange(of: manager.isKeyboardInvited) { _, isInvited in
            if isInvited, manager.captures.first?.id == capture.id { keyboardFocus = Self.picture }
        }
        .onChange(of: hasFocus) { _, hasFocus in
            manager.setUse(.focus(capture.id), hasFocus)
        }
        .onDisappear {
            manager.setUse(.hover(capture.id), false)
            manager.setUse(.focus(capture.id), false)
        }
        // SwiftUI's onDrag reports no drop result, and removing the capture
        // when the drag starts lost it on a cancelled drag (and tore down the
        // drag source mid-session). Keep it; the user dismisses it.
        .onDrag {
            dragItemProvider()
        }
        .transition(
            .asymmetric(
                insertion: .offset(y: 8)
                    .combined(with: .opacity)
                    .combined(with: .scale(scale: 0.97, anchor: .top)),
                removal: .offset(x: 20)
                    .combined(with: .opacity)
            )
        )
    }

    private var actionButtons: some View {
        HStack(spacing: 4) {
            button("doc.on.doc", "Copy") {
                if let image = capture.resolvedImage() {
                    PasteboardHelper.copyImage(
                        image,
                        scale: capture.scale,
                        showsConfirmation: true,
                        confirmationScreen: manager.screen
                    )
                }
            }
            // With "Save to File" off the capture only lives in memory, so
            // there is nothing to reveal yet; offer to save it instead.
            if capture.hasFile {
                button("folder", "Show in Finder") {
                    manager.showInFinder(capture)
                }
            } else {
                button("square.and.arrow.down", "Save…") {
                    manager.saveToFile(capture)
                }
            }
            button("pin", "Pin") {
                if let image = capture.resolvedImage() {
                    NotificationCenter.default.post(
                        name: .pinScreenshot,
                        object: ImageWrapper(image, scale: capture.scale)
                    )
                    manager.removeCapture(capture.id)
                }
            }
            button("pencil", "Edit") {
                manager.openInEditor(capture)
            }
            button("trash", capture.hasFile ? "Move to Trash" : "Discard capture") {
                manager.discard(capture)
            }
            if capture.hasFile {
                button("xmark", "Dismiss") {
                    manager.removeCapture(capture.id)
                }
            }
        }
        .padding(4)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(4)
    }

    private func button(_ icon: String, _ tooltip: String, action: @escaping () -> Void) -> some View {
        OverlayIconButton(icon: icon, tooltip: tooltip, action: action)
            .focused($keyboardFocus, equals: icon)
            .accessibilityFocused($voiceOverFocus, equals: icon)
    }

    private func dragItemProvider() -> NSItemProvider {
        // Prefer file URL drags when available; external apps usually preserve metadata better.
        if let savedURL = capture.savedURL {
            return NSItemProvider(object: savedURL as NSURL)
        }

        guard let image = capture.resolvedImage() else {
            return NSItemProvider()
        }
        let pointScale = capture.scale > 0 ? capture.scale : 1
        let nsImage = NSImage(
            cgImage: image,
            size: NSSize(
                width: CGFloat(image.width) / pointScale,
                height: CGFloat(image.height) / pointScale
            )
        )
        let provider = NSItemProvider(object: nsImage)
        provider.suggestedName = "Snapper Screenshot"

        // A cancelled drag or a target that accepts NSImage needs no PNG.
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            DispatchQueue.global(qos: .userInitiated).async {
                if let data = ImageUtils.encodedData(image, format: .png, scale: pointScale) {
                    completion(data, nil)
                } else {
                    completion(nil, CocoaError(.fileWriteUnknown))
                }
            }
            return nil
        }

        return provider
    }
}

private struct OverlayIconButton: View {
    let icon: String
    let tooltip: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(ToolButtonStyle(selected: false))
        .accessibilityLabel(tooltip)
        .help(tooltip)
    }
}

extension Notification.Name {
    static let openEditor = Notification.Name("openEditor")
    static let pinScreenshot = Notification.Name("pinScreenshot")
}
