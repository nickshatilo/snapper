import AppKit
import SwiftUI

/// A fixed-width control so a change from 99 to 100 doesn't move either button.
struct InspectorSize: View {
    let label: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let canvas: CanvasState

    var body: some View {
        if canvas.selectedAnnotationID == nil {
            HStack {
                Text(label)
                Spacer()
                control
                Text("px").foregroundStyle(.secondary)
            }
        } else {
            control
        }
    }

    private var control: some View {
        HStack(spacing: 0) {
            step(-1, icon: "minus")
            SizeField(value: $value, range: range, label: label, canvas: canvas)
                .frame(width: 38, height: 18)
                .help("\(label) in pixels. Drag left or right, or click to type.")
            step(1, icon: "plus")
        }
        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
    }

    private func step(_ delta: CGFloat, icon: String) -> some View {
        Button {
            canvas.commitPendingEdits()
            value = min(range.upperBound, max(range.lowerBound, value + delta))
        } label: {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 27)
        }
        .buttonStyle(ToolButtonStyle(selected: false))
        .disabled(delta < 0 ? value <= range.lowerBound : value >= range.upperBound)
        .accessibilityLabel("\(delta < 0 ? "Decrease" : "Increase") \(label.lowercased())")
    }
}

private struct SizeField: NSViewRepresentable {
    @Binding var value: CGFloat
    var range: ClosedRange<CGFloat>
    let label: String
    let canvas: CanvasState

    func makeNSView(context: Context) -> InspectorNumberField {
        let field = InspectorNumberField(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.alignment = .center
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        field.delegate = field
        return field
    }

    func updateNSView(_ field: InspectorNumberField, context: Context) {
        field.setAccessibilityLabel(label + " in pixels")
        field.range = range
        field.canvas = canvas
        field.value = $value
        if field.currentEditor() == nil { field.stringValue = String(Int(value.rounded())) }
    }
}

/// Keep incomplete edits such as the "1" in "128" out of the model until
/// Return, focus loss or export. Scrubbing instead previews each change.
final class InspectorNumberField: NSTextField, NSTextFieldDelegate {
    var value: Binding<CGFloat> = .constant(0)
    var range: ClosedRange<CGFloat> = 1...20
    weak var canvas: CanvasState?
    private var start: (x: CGFloat, value: CGFloat)?
    private var dragging = false
    private var cancelled = false

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: currentEditor() == nil ? .resizeLeftRight : .iBeam)
    }

    override func mouseDown(with event: NSEvent) {
        guard currentEditor() == nil else { return super.mouseDown(with: event) }
        canvas?.commitPendingEdits()
        start = (event.locationInWindow.x, value.wrappedValue)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let dx = event.locationInWindow.x - start.x
        if !dragging {
            guard abs(dx) >= 3 else { return }
            dragging = true
            canvas?.undoManager.endCoalescing()
        }
        apply(start.value + (dx / 2).rounded())
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        if dragging {
            canvas?.undoManager.endCoalescing()
            dragging = false
        } else {
            selectText(nil)
        }
    }

    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        cancelled = false
        canvas?.commitInspectorField = { [weak self] in self?.window?.makeFirstResponder(nil) }
    }

    override func textDidEndEditing(_ notification: Notification) {
        canvas?.commitInspectorField = nil
        super.textDidEndEditing(notification)
        if !cancelled, let number = Int(stringValue.trimmingCharacters(in: .whitespaces)) {
            canvas?.undoManager.endCoalescing()
            apply(CGFloat(number))
            canvas?.undoManager.endCoalescing()
        }
        stringValue = String(Int(value.wrappedValue.rounded()))
        cancelled = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertNewline(_:)):
            cancelled = command == #selector(NSResponder.cancelOperation(_:))
            window?.makeFirstResponder(nil)
            canvas?.focusCanvas?()
            return true
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let delta = command == #selector(NSResponder.moveUp(_:)) ? 1 : -1
            let current = Int(textView.string).map { CGFloat($0) } ?? value.wrappedValue
            textView.string = String(Int(clamp(current + CGFloat(delta))))
            textView.selectAll(nil)
            return true
        default:
            return false
        }
    }

    private func clamp(_ number: CGFloat) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, number))
    }

    private func apply(_ number: CGFloat) {
        let next = clamp(number)
        if value.wrappedValue != next { value.wrappedValue = next }
        stringValue = String(Int(next.rounded()))
    }
}
