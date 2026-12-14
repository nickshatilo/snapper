import SwiftUI

struct CanvasView: NSViewRepresentable {
    let canvasState: CanvasState
    let toolManager: ToolManager

    func makeNSView(context: Context) -> CanvasNSView {
        let view = CanvasNSView(canvasState: canvasState, toolManager: toolManager)
        canvasState.focusCanvas = { [weak view] in
            guard let view else { return }
            view.window?.makeFirstResponder(view)
        }
        canvasState.changeZoom = { [weak view] in view?.changeZoom($0) }
        return view
    }

    func updateNSView(_ nsView: CanvasNSView, context: Context) {
        // AppKit draws outside SwiftUI's observation scope. Track model changes
        // here so actions originating in the inspector also repaint the canvas.
        _ = canvasState.undoManager.revision
        _ = canvasState.selectedAnnotationIDs
        _ = canvasState.selectedAnnotationID
        _ = canvasState.presentation
        _ = canvasState.controlsHidden
        _ = toolManager.currentTool
        if nsView.canvasState !== canvasState { nsView.canvasState = canvasState }
        nsView.toolManager = toolManager
        nsView.needsDisplay = true
    }
}
