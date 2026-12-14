import SwiftUI
import UniformTypeIdentifiers

struct CaptureThumbnailView: View {
    let capture: QuickAccessCapture
    let manager: QuickAccessManager
    let thumbnailWidth: CGFloat
    @State private var isHovering = false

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
                        .strokeBorder(Color.white.opacity(isHovering ? 0.95 : 0.7), lineWidth: 1.5)
                }
                .shadow(color: Color.black.opacity(0.25), radius: 6, y: 2)
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .onTapGesture {
                    openInEditorAndDismiss()
                }

            if isHovering {
                actionButtons
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .onHover { hovering in
            isHovering = hovering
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
            OverlayIconButton(icon: "doc.on.doc", tooltip: "Copy") {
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
            if let url = capture.savedURL {
                OverlayIconButton(icon: "folder", tooltip: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } else {
                OverlayIconButton(icon: "square.and.arrow.down", tooltip: "Save…") {
                    saveToFile()
                }
            }
            OverlayIconButton(icon: "pin", tooltip: "Pin") {
                if let image = capture.resolvedImage() {
                    NotificationCenter.default.post(
                        name: .pinScreenshot,
                        object: ImageWrapper(image, scale: capture.scale)
                    )
                    manager.removeCapture(capture.id)
                }
            }
            OverlayIconButton(icon: "pencil", tooltip: "Edit") {
                openInEditorAndDismiss()
            }
            OverlayIconButton(icon: "trash", tooltip: capture.savedURL == nil ? "Discard capture" : "Move to Trash") {
                if let url = capture.savedURL, FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    } catch {
                        PasteboardHelper.showStatus("Couldn’t move to Trash", systemImage: "exclamationmark.triangle", on: manager.screen)
                        return
                    }
                }
                manager.removeCapture(capture.id)
                NotificationCenter.default.post(name: .deleteHistoryRecord, object: capture.recordID)
            }
            if capture.savedURL != nil {
                OverlayIconButton(icon: "xmark", tooltip: "Dismiss") {
                    manager.removeCapture(capture.id)
                }
            }
        }
        .padding(4)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(4)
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

    private func openInEditorAndDismiss() {
        guard let image = capture.resolvedImage() else { return }
        NotificationCenter.default.post(name: .openEditor, object: ImageWrapper(image, scale: capture.scale))
        manager.removeCapture(capture.id)
    }

    private func saveToFile() {
        guard let image = capture.resolvedImage() else { return }
        // The overlay is a non-activating panel; without activating the app
        // the save panel can open behind the frontmost app's windows.
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = defaultSaveName
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let format: ImageFormat
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": format = .jpeg
        case "tiff", "tif": format = .tiff
        default: format = .png
        }
        guard ImageUtils.save(image, to: url, format: format, scale: capture.scale) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Save Failed"
            alert.informativeText = "Couldn't save the image to \(url.path)."
            alert.runModal()
            return
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        manager.markSaved(id: capture.id, url: url, fileSize: fileSize)
        NotificationCenter.default.post(
            name: .historyRecordFileSaved,
            object: HistoryFileUpdate(recordID: capture.recordID, url: url, fileSize: fileSize)
        )
    }

    /// Named after when the capture was taken, not when it is saved, in the
    /// same shape as the default automatic file name.
    private var defaultSaveName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Snapper \(formatter.string(from: capture.timestamp)).png"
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
