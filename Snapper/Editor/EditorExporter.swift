import AppKit
import UniformTypeIdentifiers

/// Export actions shared by the editor's shortcuts and menu and by the
/// window's save-on-close prompt, so every path renders, names and tracks
/// saved state the same way.
enum EditorExporter {
    /// Expanded through `FileNameGenerator`, which sanitizes path-hostile
    /// characters; a raw formatted date contains "/" in most locales, which
    /// turns the filename into a nonexistent directory path.
    static let annotatedFilenamePattern = "Snapper Annotated {date} at {time}"

    /// Show the save panel and questions. Tests answer them instead.
    @MainActor static var chooseFile: (NSSavePanel) -> URL? = { $0.runModal() == .OK ? $0.url : nil }
    @MainActor static var confirm: (NSAlert) -> Bool = { $0.runModal() == .alertSecondButtonReturn }

    static func format(forPathExtension pathExtension: String) -> ImageFormat {
        switch pathExtension.lowercased() {
        case "jpg", "jpeg": return .jpeg
        case "tif", "tiff": return .tiff
        default: return .png
        }
    }

    @MainActor
    static func copyToClipboard(_ state: CanvasState, screen: NSScreen?, to pasteboard: NSPasteboard = .general) {
        // Commit an in-progress inline text edit so the export matches the screen.
        state.commitPendingEdits()
        guard let image = state.renderFinalImage() else { return }
        let copied = PasteboardHelper.copyImage(
            PasteboardHelper.ImageData(image, scale: state.sourceScale),
            to: pasteboard,
            showsConfirmation: pasteboard == .general,
            confirmationScreen: screen
        )
        // The annotated image now lives on the clipboard, so closing the
        // editor afterwards shouldn't prompt to save it. Edits to a file only
        // count once they are in a file.
        if copied, state.sourceURL == nil {
            state.markSaved()
        }
    }

    /// Saves over the file this document was last saved to, or to a new file
    /// in the user's save folder the first time. The original capture file is
    /// never touched. Asks where to save an image opened from disk the first
    /// time, and any image whose last saved file isn't there unchanged.
    /// Returns false if nothing was written.
    @MainActor
    @discardableResult
    static func save(_ state: CanvasState, options: CaptureOptions) -> Bool {
        // Commit an in-progress inline text edit so the export matches the screen.
        state.commitPendingEdits()
        if let last = state.lastSavedURL, !state.ownsSavedFile {
            return saveAs(state, jpegQuality: options.jpegQuality,
                          reason: "“\(last.lastPathComponent)” was changed, moved or deleted since you saved it.")
        }
        if state.sourceURL != nil, state.lastSavedURL == nil {
            return saveAs(state, jpegQuality: options.jpegQuality)
        }
        guard let image = state.renderFinalImage() else {
            showSaveFailedAlert("Couldn't render the annotated image.")
            return false
        }

        if let existingURL = state.lastSavedURL {
            let existingFormat = format(forPathExtension: existingURL.pathExtension)
            guard write(image, to: existingURL, format: existingFormat, jpegQuality: options.jpegQuality, state: state) else {
                showSaveFailedAlert("Couldn't save the image to \(existingURL.path).")
                return false
            }
            return true
        }

        let filename = FileNameGenerator.generate(pattern: annotatedFilenamePattern, mode: .area)
        let proposedURL = options.saveDirectory
            .appendingPathComponent(filename)
            .appendingPathExtension(options.format.fileExtension)
        // Reserving the name atomically keeps a capture being written to the
        // same folder at the same moment from claiming it too.
        guard let url = FileManager.default.reserveUniqueURL(for: proposedURL) else {
            showSaveFailedAlert("Couldn't save the image to \(proposedURL.path).")
            return false
        }
        guard write(image, to: url, format: options.format, jpegQuality: options.jpegQuality, state: state) else {
            // Don't leave the empty placeholder behind.
            try? FileManager.default.removeItem(at: url)
            showSaveFailedAlert("Couldn't save the image to \(url.path).")
            return false
        }
        return true
    }

    /// Asks where to save; the format follows the chosen extension. Returns
    /// false if the panel was cancelled or the write failed.
    @MainActor
    @discardableResult
    static func saveAs(_ state: CanvasState, jpegQuality: Double = 0.9, reason: String = "") -> Bool {
        // Commit an in-progress inline text edit so the export matches the screen.
        state.commitPendingEdits()
        guard let image = state.renderFinalImage() else {
            showSaveFailedAlert("Couldn't render the annotated image.")
            return false
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = "Annotated Screenshot.png"
        panel.message = reason
        if let source = state.sourceURL {
            panel.directoryURL = source.deletingLastPathComponent()
            panel.nameFieldStringValue = suggestedName(for: source, hasAlpha: state.baseImage.hasAlpha)
        }
        guard let url = chooseFile(panel), confirmLosingPages(of: url, state) else { return false }
        let chosenFormat = format(forPathExtension: url.pathExtension)
        guard write(image, to: url, format: chosenFormat, jpegQuality: jpegQuality, state: state) else {
            showSaveFailedAlert("Couldn't save the image to \(url.path).")
            return false
        }
        return true
    }

    /// A name beside the original that isn't the original, in a format Snapper
    /// can write.
    static func suggestedName(for source: URL, hasAlpha: Bool = false) -> String {
        let original = source.pathExtension.lowercased()
        let pathExtension: String
        switch original {
        case "jpg", "jpeg", "tif", "tiff": pathExtension = original
        // A photo as PNG would be many times larger, but only PNG keeps transparency.
        case "heic" where !hasAlpha, "heif" where !hasAlpha: pathExtension = "jpg"
        default: pathExtension = "png"
        }
        // Other apps read the size of "icon@2x.png" from the end of its name.
        let suffix = ImageFile.namedScale(of: source).suffix
        let name = source.deletingPathExtension().lastPathComponent.dropLast(suffix.count)
        return "\(name) edited\(suffix).\(pathExtension)"
    }

    /// The save panel already asked about replacing the file, but not about
    /// the pages that Snapper never showed.
    @MainActor
    private static func confirmLosingPages(of url: URL, _ state: CanvasState) -> Bool {
        guard state.isOriginal(url) else { return true }
        let count = ImageFile.pageCount(at: url)
        guard count > 1 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(url.lastPathComponent)” has \(count) pages or frames"
        alert.informativeText = "Snapper saves only the one you edited. Replacing the file loses the rest."
        // AppKit gives a button called Cancel the Escape key, not Return.
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        return confirm(alert)
    }

    /// Writes `image` and, on success, makes `url` the document's file.
    @MainActor
    private static func write(
        _ image: CGImage,
        to url: URL,
        format: ImageFormat,
        jpegQuality: Double,
        state: CanvasState
    ) -> Bool {
        guard ImageUtils.save(image, to: url, format: format, jpegQuality: jpegQuality, scale: state.sourceScale) else {
            return false
        }
        state.markSaved(to: url)
        return true
    }

    @MainActor
    private static func showSaveFailedAlert(_ informativeText: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save Failed"
        alert.informativeText = informativeText
        alert.runModal()
    }
}
