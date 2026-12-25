import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ImageUtils {
    private static func identifier(for format: ImageFormat) -> CFString {
        switch format {
        case .png: return UTType.png.identifier as CFString
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .tiff: return UTType.tiff.identifier as CFString
        }
    }

    /// `scale` is the source display's backing scale. It is written as DPI
    /// metadata so a retina capture read back from disk keeps its on-screen
    /// point size instead of being treated as twice as large.
    static func save(
        _ image: CGImage,
        to url: URL,
        format: ImageFormat,
        jpegQuality: Double = 0.9,
        scale: CGFloat = 1
    ) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, identifier(for: format), 1, nil) else {
            return false
        }
        return encode(image, to: destination, format: format, jpegQuality: jpegQuality, scale: scale)
    }

    static func encodedData(_ image: CGImage, format: ImageFormat, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, identifier(for: format), 1, nil),
              encode(image, to: destination, format: format, jpegQuality: 0.9, scale: scale) else { return nil }
        return data as Data
    }

    private static func encode(
        _ image: CGImage, to destination: CGImageDestination, format: ImageFormat, jpegQuality: Double, scale: CGFloat
    ) -> Bool {
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }
        if scale > 0 {
            let dpi = 72 * Double(scale)
            properties[kCGImagePropertyDPIWidth] = dpi
            properties[kCGImagePropertyDPIHeight] = dpi
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// Decodes an image file's own pixels together with the backing scale
    /// recorded in its DPI metadata (1 when there is none). ImageIO is used
    /// rather than `NSImage`, whose `cgImage(forProposedRect:)` is free to
    /// hand back a point-sized rendering of a high-DPI file.
    static func loadImage(at url: URL) -> (image: CGImage, scale: CGFloat)? {
        // Hold the file's bytes: decoding is lazy, and a URL source reopens the
        // path, so a file replaced or deleted meanwhile would change the pixels.
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        var scale: CGFloat = 1
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue,
           dpi > 72 {
            // PNG stores pixels per metre, so 144 dpi reads back as 143.99.
            scale = CGFloat((dpi / 72 * 100).rounded() / 100)
        }
        return (image, scale)
    }

    static func resize(_ image: CGImage, to size: CGSize) -> CGImage? {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0 else { return nil }

        // Use a standard pixel format rather than inheriting the source's;
        // CGContext rejects several source formats (e.g. float components),
        // which would silently drop the thumbnail.
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: outputColorSpace(for: [image]),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.interpolationQuality = .high
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }

    /// Colour space for an RGBA bitmap context that redraws `images`: the first
    /// image's own space (e.g. the display's P3 profile) when an 8-bit RGB
    /// context can render into it, else sRGB. Using DeviceRGB instead would drop
    /// the display profile and shift colours.
    static func outputColorSpace(for images: [CGImage]) -> CGColorSpace {
        if let space = images.first?.colorSpace, space.model == .rgb, space.supportsOutput {
            return space
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    static func generateThumbnail(_ image: CGImage, maxWidth: CGFloat = Constants.Defaults.thumbnailWidth) -> CGImage? {
        guard image.width > 0, image.height > 0, maxWidth >= 1 else { return nil }
        // Bound both dimensions, including narrow, very tall scroll captures.
        let scale = min(1, maxWidth / CGFloat(max(image.width, image.height)))
        return resize(image, to: CGSize(
            width: max(1, CGFloat(image.width) * scale),
            height: max(1, CGFloat(image.height) * scale)
        ))
    }
}
