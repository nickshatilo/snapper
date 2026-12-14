import SwiftUI

struct PresentationFrame: Equatable {
    enum Background: String, CaseIterable {
        case sky = "Sky", dusk = "Dusk", peach = "Peach", mint = "Mint"
        case paper = "Paper", graphite = "Graphite"

        var colors: [CGColor] {
            let stops: [Int]
            switch self {
            case .sky: stops = [0xD4EEFF, 0x7794FF]
            case .dusk: stops = [0xEBBCFA, 0x7051C8]
            case .peach: stops = [0xFFF0CB, 0xFF947C]
            case .mint: stops = [0xD2FFEB, 0x58BABC]
            case .paper: stops = [0xF5F5F7, 0xF5F5F7]
            case .graphite: stops = [0x363841, 0x181920]
            }
            return stops.map { rgb in
                CGColor(srgbRed: CGFloat(rgb >> 16) / 255,
                        green: CGFloat((rgb >> 8) & 255) / 255,
                        blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
        }
    }

    var enabled = false
    var background: Background = .sky
    var inset: CGFloat = 48
    var cornerRadius: CGFloat = 16
    var shadow = true

    // Keep image pixels aligned and remember the inset when turned off.
    var padding: CGFloat { enabled ? min(160, max(0, inset.rounded())) : 0 }

    private func outline(_ rect: CGRect) -> CGPath {
        let radius = min(cornerRadius, min(rect.width, rect.height) / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    func drawBackground(in context: CGContext, imageRect: CGRect) {
        guard enabled else { return }
        let bounds = imageRect.insetBy(dx: -padding, dy: -padding)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                     colors: background.colors as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient,
                                       start: CGPoint(x: bounds.minX, y: bounds.maxY),
                                       end: CGPoint(x: bounds.maxX, y: bounds.minY),
                                       options: [])
        }

        guard shadow, padding > 0 else { return }
        // Shadows use base space. Scale the blur with zoom and keep the
        // shadow outside the capture, including transparent source pixels.
        let depth = min(padding, 64) * abs(context.ctm.a)
        let path = outline(imageRect)
        context.addRect(bounds)
        context.addPath(path)
        context.clip(using: .evenOdd)
        context.setShadow(offset: CGSize(width: 0, height: -depth * 0.16),
                          blur: depth * 0.52, color: CGColor(gray: 0, alpha: 0.35))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(path)
        context.fillPath()
    }

    /// Apply to the capture and all markup together, after drawing the frame.
    func clip(in context: CGContext, imageRect: CGRect) {
        guard enabled else { return }
        context.addPath(outline(imageRect))
        context.clip()
    }
}

struct PresentationOptions: View {
    let canvasState: CanvasState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Presentation", isOn: binding(\.enabled))
                .font(.headline)
                .toggleStyle(.switch)
            HStack(spacing: 9) {
                ForEach(PresentationFrame.Background.allCases, id: \.self) { background in
                    swatch(background)
                }
            }
            Divider()
            VStack(spacing: 12) {
                slider("Padding", keyPath: \.inset, range: 0...160)
                slider("Corners", keyPath: \.cornerRadius, range: 0...48)
                Toggle("Shadow", isOn: binding(\.shadow))
                    .disabled(canvasState.presentation.padding == 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(!canvasState.presentation.enabled)
        }
        .padding(16)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func swatch(_ background: PresentationFrame.Background) -> some View {
        let selected = canvasState.presentation.enabled && canvasState.presentation.background == background
        return Button {
            var frame = canvasState.presentation
            frame.enabled = true
            frame.background = background
            canvasState.setPresentation(frame)
        } label: {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: background.colors.map { Color(cgColor: $0) },
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 34, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 10).inset(by: -3).stroke(Color.accentColor, lineWidth: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(background.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(background.rawValue)
    }

    private func slider(_ label: String, keyPath: WritableKeyPath<PresentationFrame, CGFloat>,
                        range: ClosedRange<CGFloat>) -> some View {
        HStack {
            Text(label).frame(width: 62, alignment: .leading)
            Slider(value: binding(keyPath, coalescingKey: label), in: range, step: 1)
                .frame(width: 120)
                .accessibilityLabel(label)
            Text("\(Int(canvasState.presentation[keyPath: keyPath])) px")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .trailing)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<PresentationFrame, Value>,
                                coalescingKey: String? = nil) -> Binding<Value> {
        Binding {
            canvasState.presentation[keyPath: keyPath]
        } set: { value in
            var frame = canvasState.presentation
            frame[keyPath: keyPath] = value
            canvasState.setPresentation(frame, coalescingKey: coalescingKey)
        }
    }
}
