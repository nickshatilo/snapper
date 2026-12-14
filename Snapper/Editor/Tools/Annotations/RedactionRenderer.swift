import AppKit
import CoreImage

final class RedactionRenderer {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    private static let cache: NSCache<NSUUID, CGImage> = {
        let cache = NSCache<NSUUID, CGImage>()
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    // One renderer per immutable annotation instance. Edits and undo can
    // reuse an annotation ID, and a temporary image address can be recycled.
    // Share an evictable budget across both effects and the undo stacks.
    private let key = NSUUID()

    deinit { Self.cache.removeObject(forKey: key) }

    func draw(
        source: CGImage,
        rect: CGRect,
        in context: CGContext,
        filter: (CIImage) -> CIImage?
    ) {
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let region = rect.standardized.integral.intersection(bounds)
        guard !region.isEmpty, region.intersects(context.boundingBoxOfClipPath) else { return }

        var cachedImage = Self.cache.object(forKey: key)
        if cachedImage == nil {
            // Annotation coordinates are y-up, but CGImage crops from the top.
            let pixels = CGRect(x: region.minX, y: bounds.height - region.maxY,
                                width: region.width, height: region.height)
            if let cropped = source.cropping(to: pixels) {
                let input = CIImage(cgImage: cropped)
                if let output = filter(input),
                   let image = Self.ciContext.createCGImage(output, from: input.extent) {
                    Self.cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
                    cachedImage = image
                }
            }
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: region)
        if let cachedImage {
            context.draw(cachedImage, in: region)
        } else {
            // A failed filter must never silently expose the original pixels.
            context.setFillColor(NSColor.black.cgColor)
            context.fill(region)
        }
    }
}
