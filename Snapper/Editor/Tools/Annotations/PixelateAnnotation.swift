import AppKit
import CoreImage

final class PixelateAnnotation: Annotation {
    let id: UUID
    let type: ToolType = .pixelate
    var zOrder: Int = 0
    var isVisible: Bool = true

    let rect: CGRect
    let blockSize: CGFloat
    let sourceImage: CGImage
    private let renderer = RedactionRenderer()

    var boundingRect: CGRect { rect }

    init(id: UUID = UUID(), rect: CGRect, blockSize: CGFloat, sourceImage: CGImage) {
        self.id = id
        self.rect = rect
        self.blockSize = blockSize
        self.sourceImage = sourceImage
    }

    func render(in context: CGContext) {
        renderer.draw(source: sourceImage, rect: rect, in: context) { ciInput in
            guard let filter = CIFilter(name: "CIPixellate") else { return nil }
            // Clamp so edge blocks whose sample point falls outside the region
            // stay opaque instead of exposing the original pixels underneath.
            filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(max(1, blockSize), forKey: kCIInputScaleKey)
            filter.setValue(CIVector(x: ciInput.extent.midX, y: ciInput.extent.midY), forKey: kCIInputCenterKey)
            return filter.outputImage
        }
    }

    func duplicate() -> any Annotation {
        let copy = PixelateAnnotation(
            id: id,
            rect: rect,
            blockSize: blockSize,
            sourceImage: sourceImage
        )
        copy.zOrder = zOrder
        copy.isVisible = isVisible
        return copy
    }
}
