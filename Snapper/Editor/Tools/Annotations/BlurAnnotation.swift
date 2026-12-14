import AppKit
import CoreImage

final class BlurAnnotation: Annotation {
    let id: UUID
    let type: ToolType = .blur
    var zOrder: Int = 0
    var isVisible: Bool = true

    let rect: CGRect
    let intensity: CGFloat
    let sourceImage: CGImage
    private let renderer = RedactionRenderer()

    var boundingRect: CGRect { rect }

    init(id: UUID = UUID(), rect: CGRect, intensity: CGFloat, sourceImage: CGImage) {
        self.id = id
        self.rect = rect
        self.intensity = intensity
        self.sourceImage = sourceImage
    }

    func render(in context: CGContext) {
        renderer.draw(source: sourceImage, rect: rect, in: context) { ciInput in
            guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
            // Clamp so the kernel samples edge pixels rather than transparency;
            // otherwise the result fades out at the edges and the original
            // (unredacted) pixels show through.
            filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(max(0.5, intensity), forKey: kCIInputRadiusKey)
            return filter.outputImage
        }
    }

    func duplicate() -> any Annotation {
        let copy = BlurAnnotation(
            id: id,
            rect: rect,
            intensity: intensity,
            sourceImage: sourceImage
        )
        copy.zOrder = zOrder
        copy.isVisible = isVisible
        return copy
    }
}
