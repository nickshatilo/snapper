import SwiftUI

/// Takes over drags that SwiftUI's `onDrag` recognises. It would let Finder
/// move a saved file away, names pictures after a format they aren't in, and
/// doesn't say when a drag ends.
final class QuickAccessHostingView: NSHostingView<QuickAccessOverlayView> {
    /// What to drag instead of SwiftUI's own item.
    var dragItem: (() -> NSPasteboardItem?)?
    var onDragStart: (() -> Void)?
    var onDragEnd: ((NSDragOperation) -> Void)?
    private var dragSource: DragSource?

    override func beginDraggingSession(
        with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
    ) -> NSDraggingSession {
        let dragSource = DragSource(source) { [weak self] operation in
            self?.dragSource = nil
            self?.onDragEnd?(operation)
        }
        self.dragSource = dragSource
        var items = items
        if let original = items.first, let dragItem = dragItem?() {
            let item = NSDraggingItem(pasteboardWriter: dragItem)
            item.draggingFrame = original.draggingFrame
            item.imageComponentsProvider = original.imageComponentsProvider
            items = [item]
        }
        onDragStart?()
        return super.beginDraggingSession(with: items, event: event, source: dragSource)
    }

    private final class DragSource: NSObject, NSDraggingSource {
        /// Has to hear about the drag too, or it stops recognising them.
        private weak var original: (any NSDraggingSource)?
        private let onEnd: (NSDragOperation) -> Void

        init(_ original: any NSDraggingSource, onEnd: @escaping (NSDragOperation) -> Void) {
            self.original = original
            self.onEnd = onEnd
        }

        /// Never move, link or delete: the capture stays where it is.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

        /// Command would ask for a move, and then nothing would be allowed.
        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

        func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
            original?.draggingSession?(session, willBeginAt: screenPoint)
        }

        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            original?.draggingSession?(session, movedTo: screenPoint)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            original?.draggingSession?(session, endedAt: screenPoint, operation: operation)
            onEnd(operation)
        }
    }
}
