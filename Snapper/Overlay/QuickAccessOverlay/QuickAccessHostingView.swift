import SwiftUI

/// Says when a drag out of it begins and ends, which `onDrag` doesn't.
final class QuickAccessHostingView: NSHostingView<QuickAccessOverlayView> {
    var onDragChange: ((Bool) -> Void)?
    private var dragSource: DragSource?

    override func beginDraggingSession(
        with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
    ) -> NSDraggingSession {
        let dragSource = DragSource(source) { [weak self] in
            self?.dragSource = nil
            self?.onDragChange?(false)
        }
        self.dragSource = dragSource
        onDragChange?(true)
        return super.beginDraggingSession(with: items, event: event, source: dragSource)
    }

    /// Passes everything on to SwiftUI's own source.
    private final class DragSource: NSObject, NSDraggingSource {
        private weak var original: (any NSDraggingSource)?
        private let onEnd: () -> Void

        init(_ original: any NSDraggingSource, onEnd: @escaping () -> Void) {
            self.original = original
            self.onEnd = onEnd
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            original?.draggingSession(session, sourceOperationMaskFor: context) ?? .copy
        }

        func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
            original?.draggingSession?(session, willBeginAt: screenPoint)
        }

        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            original?.draggingSession?(session, movedTo: screenPoint)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            original?.draggingSession?(session, endedAt: screenPoint, operation: operation)
            onEnd()
        }
    }
}
