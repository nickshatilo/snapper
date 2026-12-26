import Foundation
import Vision

/// A QR or bar code in an image. `imageRect` counts up from the bottom, as
/// for recognized text.
struct RecognizedCode: Equatable {
    let payload: String
    let imageRect: CGRect

    /// The codes with text in them, in reading order.
    static func find(in image: CGImage) throws -> [RecognizedCode] {
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var codes: [RecognizedCode] = []
        for result in request.results ?? [] {
            guard let payload = result.payloadStringValue, !payload.isEmpty,
                  !codes.contains(where: { $0.payload == payload }) else { continue }
            let box = result.boundingBox
            codes.append(RecognizedCode(payload: payload, imageRect: CGRect(
                x: box.minX * bounds.width, y: box.minY * bounds.height,
                width: box.width * bounds.width, height: box.height * bounds.height
            )))
        }
        return codes.sorted {
            ($0.imageRect.maxY, $1.imageRect.minX) > ($1.imageRect.maxY, $0.imageRect.minX)
        }
    }
}

/// What Copy text puts on the clipboard, and what the status message says.
struct CopiedContent: Equatable {
    let text: String
    let message: String

    /// A code is copied unless the text around it takes up more room: people
    /// draw tightly around a code with its caption, but a page of text may
    /// just happen to have a code on it.
    init(blocks: [OCRTextBlock], codes: [RecognizedCode]) {
        // Marks inside a code aren't text.
        let blocks = blocks.filter { block in
            let center = CGPoint(x: block.imageRect.midX, y: block.imageRect.midY)
            return !codes.contains { $0.imageRect.contains(center) }
        }
        // Digits under a bar code, or a link under its QR code, only repeat it.
        // Single words don't: a menu's heading may well be in its link.
        let payloads = Set(codes.map { Self.bare($0.payload) })
        let others = TextRecognitionService.lines(from: blocks)
            .filter { line in !payloads.contains(Self.bare(line.map(\.text).joined())) }
            .flatMap { $0 }
            .filter { !payloads.contains(Self.bare($0.text)) }
        func room(_ rects: [CGRect]) -> CGFloat { rects.reduce(0) { $0 + $1.width * $1.height } }

        if let code = codes.first, room(codes.map(\.imageRect)) >= room(others.map(\.imageRect)) {
            text = codes.map(\.payload).joined(separator: "\n")
            if codes.count > 1 {
                message = "Copied \(codes.count) codes"
            } else if let host = Self.linkHost(code.payload) {
                message = "Copied link to \(host)"
            } else {
                message = "Copied code"
            }
        } else {
            text = TextRecognitionService.composeText(from: blocks)
            message = codes.isEmpty ? "Copied" : "Copied the text, not the code"
        }
    }

    /// As people print it: without spaces, capitals or the start of a link.
    private static func bare(_ text: String) -> String {
        var text = text.lowercased().filter { !$0.isWhitespace }
        for start in ["https://", "http://", "www."] where text.hasPrefix(start) { text.removeFirst(start.count) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private static func linkHost(_ payload: String) -> String? {
        guard let url = URL(string: payload), ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host() else { return nil }
        // The end of a long name says whose site it is.
        return host.count > 40 ? "…" + host.suffix(39) : host
    }
}
