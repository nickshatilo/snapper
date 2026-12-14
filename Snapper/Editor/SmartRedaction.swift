import SwiftUI

enum SmartRedaction {
    enum Kind: String, CaseIterable {
        case email = "Email addresses"
        case number = "Phones, cards and IDs"
        case network = "IP addresses"
    }

    struct Match: Equatable {
        let kind: Kind
        let rect: CGRect

        var cover: RectangleAnnotation {
            RectangleAnnotation(
                rect: rect, strokeColor: .black, fillColor: .black,
                strokeWidth: 1, isCover: true
            )
        }
    }

    /// The cached OCR comes from the original capture. Always check the live
    /// covers before exposing recognized text, including after a move or undo.
    static func visibleText(_ blocks: [OCRTextBlock], annotations: [any Annotation]) -> [OCRTextBlock] {
        let masks = covers(in: annotations).map(\.boundingRect)
        guard !masks.isEmpty else { return blocks }
        return blocks.filter { block in
            !masks.contains { $0.intersects(block.imageRect) }
        }
    }

    private static func covers(in annotations: [any Annotation]) -> [RectangleAnnotation] {
        annotations.compactMap { annotation in
            guard let box = annotation as? RectangleAnnotation, box.isVisible, box.isCover else { return nil }
            return box
        }
    }

    static func matches(
        in blocks: [OCRTextBlock], annotations: [any Annotation], bounds: CGRect
    ) -> [Match] {
        // Re-scan partially covered words. Unlike clipboard filtering, a
        // partial intersection here doesn't mean the content is safe.
        let masks = covers(in: annotations).filter { $0.rotationDegrees == 0 }.map(\.rect)
        var lines = TextRecognitionService.lines(from: blocks)
        for case let text as TextAnnotation in annotations where text.isVisible {
            lines.append([OCRTextBlock(text: text.text, imageRect: text.boundingRect)])
        }

        var matches: [Match] = []
        for line in lines {
            // Keep columns separate even when their baselines coincide.
            var run: [OCRTextBlock] = []
            for block in line {
                if let last = run.last,
                   block.imageRect.minX - last.imageRect.maxX > 2 * max(last.imageRect.height, block.imageRect.height) {
                    matches += detect(in: run, bounds: bounds)
                    run.removeAll(keepingCapacity: true)
                }
                run.append(block)
            }
            matches += detect(in: run, bounds: bounds)
        }
        return matches.filter { match in !masks.contains { $0.contains(match.rect) } }
    }

    private static func detect(in run: [OCRTextBlock], bounds: CGRect) -> [Match] {
        let text = run.map(\.text).joined(separator: " ")
        // Vision can split a phone or email across several words. Map a
        // match back to all those boxes, including a line-level fallback.
        var start = text.startIndex
        let ranges = run.map { block in
            let end = text.utf8.index(start, offsetBy: block.text.utf8.count)
            let range = start..<end
            if end < text.endIndex { start = text.utf8.index(after: end) }
            return range
        }
        var result: [Match] = []
        func add(_ kind: Kind, _ pattern: Regex<Substring>) {
            for match in text.matches(of: pattern) {
                var rect = CGRect.null
                for (index, range) in ranges.enumerated() where match.range.overlaps(range) {
                    rect = rect.union(run[index].imageRect)
                }
                let pad = max(3, rect.height * 0.18)
                rect = rect.insetBy(dx: -pad, dy: -pad).integral.intersection(bounds)
                guard !rect.isEmpty, !result.contains(where: { $0.rect == rect }) else { continue }
                result.append(Match(kind: kind, rect: rect))
            }
        }
        if text.contains("@") {
            add(.email, #/[\w.+'%-]{1,64} *@ *[\w-]+(?: *\. *[\w-]+)+/#)
        }
        if text.contains(where: \.isNumber) {
            add(.network, #/\b\d{1,3}(?: *\. *\d{1,3}){3}\b/#)
            // Nine or more digits, or a seven-digit local number with a dash.
            add(.number, #/\+?\(?\d(?:[ ().-]{0,3}\d){8,18}|\b\d{3}-\d{4}\b/#)
        }
        return result
    }
}

struct SmartRedactionView: View {
    let canvasState: CanvasState
    @Environment(\.dismiss) private var dismiss
    @State private var enabled = Set(SmartRedaction.Kind.allCases)
    @State private var matches: [SmartRedaction.Match]?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Smart redaction", systemImage: "eye.slash")
                .font(.headline)
            if let matches {
                if matches.isEmpty {
                    Text("No new matches. Use Cover to hide other details.").foregroundStyle(.secondary)
                } else {
                    ForEach(SmartRedaction.Kind.allCases, id: \.self) { kind in
                        let count = matches.filter { $0.kind == kind }.count
                        if count > 0 {
                            HStack {
                                Toggle(kind.rawValue, isOn: Binding(
                                    get: { enabled.contains(kind) },
                                    set: { if $0 { enabled.insert(kind) } else { enabled.remove(kind) } }
                                ))
                                Spacer()
                                Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    let selected = matches.filter { enabled.contains($0.kind) }
                    Button {
                        canvasState.addAnnotations(selected.map(\.cover))
                        dismiss()
                    } label: {
                        Text(selected.count == 1 ? "Cover 1 area" : "Cover \(selected.count) areas")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selected.isEmpty)
                }
                Text("Scanned on this Mac. Review before sharing. Text recognition can miss details.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if failed {
                Text("Couldn’t read this image. Use Cover to hide details manually.")
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking text on this Mac…")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 274)
        .task(id: canvasState.undoManager.revision) {
            matches = nil
            failed = false
            let image = canvasState.baseImage
            do {
                let blocks = try await TextRecognitionService.recognizeTextBlocks(in: image)
                guard !Task.isCancelled, canvasState.baseImage === image else { return }
                matches = SmartRedaction.matches(
                    in: blocks, annotations: canvasState.annotations,
                    bounds: CGRect(x: 0, y: 0, width: image.width, height: image.height)
                )
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
