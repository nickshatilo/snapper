import AppKit

final class CropAnnotation: Annotation {
    let id: UUID
    let type: ToolType = .crop
    var zOrder: Int = 999
    var isVisible: Bool = true

    var rect: CGRect

    var boundingRect: CGRect { rect }

    init(id: UUID = UUID(), rect: CGRect) {
        self.id = id
        self.rect = rect
    }

    // The canvas draws crop guides in screen units. They are never artwork.
    func render(in context: CGContext) {}

    func duplicate() -> any Annotation {
        let copy = CropAnnotation(id: id, rect: rect)
        copy.zOrder = zOrder
        copy.isVisible = isVisible
        return copy
    }
}
