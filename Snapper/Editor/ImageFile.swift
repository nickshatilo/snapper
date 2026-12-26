import AppKit
import ImageIO
import UniformTypeIdentifiers

/// An image someone opened from disk, ready for the editor.
struct ImageFile {
    let image: CGImage
    let scale: CGFloat

    enum Problem: Error {
        case notAnImage, tooLarge
    }

    /// Four bytes a pixel, so about 1.6 GB for the largest.
    private static let maximumPixels = 400_000_000

    /// What `load` accepts, for the open panel.
    static let readableTypes = (CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        .compactMap { UTType($0) }.filter { $0.conforms(to: .image) }

    /// Files come in any orientation, colour model and bit depth. The editor
    /// draws, samples and exports 8-bit RGB, so convert once here. That also
    /// decodes the whole file now, so changing it later can't alter the picture.
    static func load(_ url: URL) throws -> ImageFile {
        // ImageIO also reads PDFs, as blurry pictures of their first page.
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              type.conforms(to: .image) else { throw Problem.notAnImage }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw Problem.notAnImage }
        guard width <= maximumPixels / height else { throw Problem.tooLarge }
        guard !ImageFileCheck.isCutShort(data, type: type),
              let stored = CGImageSourceCreateImageAtIndex(source, index, nil) else { throw Problem.notAnImage }
        // The formats without a check of their own fail to decode instead.
        if type != .jpeg, type != .png, stored.dataProvider?.data == nil { throw Problem.notAnImage }

        let orientation = (properties[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init) ?? .up
        guard let image = upright(stored, orientation) else { throw Problem.tooLarge }
        // Only known once the picture has been drawn.
        guard CGImageSourceGetStatusAtIndex(source, index) != .statusUnexpectedEOF else { throw Problem.notAnImage }
        let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? (72 * namedScale(of: url).scale)
        // PNG stores pixels per metre, so 144 dpi reads back as 143.99.
        return ImageFile(image: image, scale: max(1, CGFloat((dpi / 72 * 100).rounded() / 100)))
    }

    /// Reads the ending of names like "icon@2x.png".
    static func namedScale(of url: URL) -> (scale: Double, suffix: String) {
        let name = url.deletingPathExtension().lastPathComponent
        for scale in [2, 3] where name.lowercased().hasSuffix("@\(scale)x") { return (Double(scale), String(name.suffix(3))) }
        return (1, "")
    }

    /// How many pages or frames saving would lose. Photos and icons can hold
    /// several pictures too, but those are previews and sizes of the same one.
    static func pageCount(at url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              [.tiff, .gif, .png, .webP].contains(type) else { return 1 }
        return CGImageSourceGetCount(source)
    }

    private static func upright(_ image: CGImage, _ orientation: CGImagePropertyOrientation) -> CGImage? {
        let turned = orientation.rawValue >= 5
        let alpha: CGImageAlphaInfo = image.hasAlpha ? .premultipliedLast : .noneSkipLast
        func makeContext(_ space: CGColorSpace) -> CGContext? {
            CGContext(
                data: nil, width: turned ? image.height : image.width, height: turned ? image.width : image.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue
            )
        }
        // High dynamic range profiles don't fit in 8 bits.
        guard let context = makeContext(ImageUtils.outputColorSpace(for: [image]))
            ?? makeContext(CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        context.concatenate(CIImage(cgImage: image).orientationTransform(for: orientation))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

extension CGImage {
    var hasAlpha: Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo) }
}

extension AnnotationEditorWindow {
    /// Lets someone pick image files to edit.
    static func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImageFile.readableTypes
        panel.allowsMultipleSelection = true
        panel.message = "Choose an image to edit"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        openFiles(panel.urls)
    }

    /// Opens each image in its own editor. Photos can take a moment to decode,
    /// so that happens off the main thread.
    static func openFiles(_ urls: [URL]) {
        Task { @MainActor in
            var unreadable: [String] = [], tooLarge: [String] = []
            for url in urls where url.isFileURL && !showEditor(of: url) {
                do {
                    let file = try await Task.detached(priority: .userInitiated) { try ImageFile.load(url) }.value
                    open(with: file.image, scale: file.scale, source: url)
                } catch ImageFile.Problem.tooLarge {
                    tooLarge.append(url.lastPathComponent)
                } catch {
                    unreadable.append(url.lastPathComponent)
                }
            }
            // An alert inside a task would hold up everything else that waits
            // for the main actor until it is dismissed.
            RunLoop.main.perform {
                if !unreadable.isEmpty {
                    explain(unreadable.count == 1 ? "“\(unreadable[0])” isn’t an image Snapper can open" : "\(unreadable.count) files aren’t images Snapper can open")
                }
                if !tooLarge.isEmpty {
                    explain(tooLarge.count == 1 ? "“\(tooLarge[0])” is too large to edit" : "\(tooLarge.count) images are too large to edit")
                }
            }
        }
    }

    private static func explain(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
