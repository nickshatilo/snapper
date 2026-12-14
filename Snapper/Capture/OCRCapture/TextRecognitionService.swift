import AppKit
import Vision

struct OCRTextBlock: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let imageRect: CGRect
}

enum TextRecognitionService {
    private static let maximumDimension = 4800

    static func recognizeTextBlocks(in image: CGImage) async throws -> [OCRTextBlock] {
        try Task.checkCancellation()
        guard image.height > maximumDimension else {
            return try lines(from: recognizeStrip(image)).flatMap { $0 }
        }

        // Shrinking a long scrolling capture to one Vision request can make
        // small text illegible. Give each strip context on both sides, but
        // take a word only from the strip containing its centre.
        let margin = 128
        let rows = maximumDimension - 2 * margin
        let count = (image.height + rows - 1) / rows
        var blocks: [OCRTextBlock] = []
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                let top = index * image.height / count
                let bottom = (index + 1) * image.height / count
                let start = max(0, top - margin)
                let end = min(image.height, bottom + margin)
                let crop = CGRect(x: 0, y: start, width: image.width, height: end - start)
                guard let strip = image.cropping(to: crop) else { throw CaptureError.cropFailed }

                // CGImage crops count down from the top. Vision and the
                // editor count up from the bottom of their respective images.
                for word in try recognizeStrip(strip) {
                    let rect = word.imageRect.offsetBy(dx: 0, dy: CGFloat(image.height - end))
                    let row = CGFloat(image.height) - rect.midY
                    guard row >= CGFloat(top), row < CGFloat(bottom) else { continue }
                    blocks.append(OCRTextBlock(text: word.text, imageRect: rect))
                }
            }
        }
        return lines(from: blocks).flatMap { $0 }
    }

    private static func recognizeStrip(_ image: CGImage) throws -> [OCRTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0

        let input = downscaledImageIfNeeded(image) ?? image
        try VNImageRequestHandler(cgImage: input, options: [:]).perform([request])
        // Vision boxes are normalized, even when the input was downscaled.
        return (request.results ?? []).flatMap {
            blocksFromObservation(from: $0, ocrWidth: CGFloat(image.width), ocrHeight: CGFloat(image.height))
        }
    }

    static func recognizeText(in image: CGImage) async throws -> String {
        let blocks = try await recognizeTextBlocks(in: image)
        return composeText(from: blocks)
    }

    /// Ranges of the maximal runs of non-whitespace characters. Splitting on
    /// whitespace rather than word boundaries keeps punctuation attached, so
    /// "Hello," and URLs survive as written.
    static func tokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var tokenStart: String.Index?
        var index = text.startIndex

        while index < text.endIndex {
            if text[index].isWhitespace {
                if let start = tokenStart {
                    ranges.append(start..<index)
                    tokenStart = nil
                }
            } else if tokenStart == nil {
                tokenStart = index
            }
            index = text.index(after: index)
        }
        if let start = tokenStart {
            ranges.append(start..<text.endIndex)
        }

        return ranges
    }

    /// Groups blocks into text lines, top-to-bottom, each ordered left-to-right.
    /// Image rects are y-up, so a larger midY is higher on the page.
    static func lines(from blocks: [OCRTextBlock]) -> [[OCRTextBlock]] {
        let topToBottom = blocks.sorted { lhs, rhs in
            if lhs.imageRect.midY != rhs.imageRect.midY {
                return lhs.imageRect.midY > rhs.imageRect.midY
            }
            return lhs.imageRect.minX < rhs.imageRect.minX
        }

        var grouped: [[OCRTextBlock]] = []
        var currentLine: [OCRTextBlock] = []
        // Mean centre of the current line. Comparing against it, rather than
        // the previous block, stops a run of slightly descending blocks from
        // chaining two lines together.
        var referenceMidY: CGFloat = 0
        var minHeight: CGFloat = 0

        for block in topToBottom {
            let rect = block.imageRect
            if !currentLine.isEmpty {
                let tolerance = max(5, min(minHeight, rect.height) * 0.65)
                if abs(referenceMidY - rect.midY) <= tolerance {
                    let count = CGFloat(currentLine.count)
                    referenceMidY = (referenceMidY * count + rect.midY) / (count + 1)
                    minHeight = min(minHeight, rect.height)
                    currentLine.append(block)
                    continue
                }
                grouped.append(currentLine)
            }
            currentLine = [block]
            referenceMidY = rect.midY
            minHeight = rect.height
        }
        if !currentLine.isEmpty {
            grouped.append(currentLine)
        }

        return grouped.map { line in
            line.sorted { lhs, rhs in
                if lhs.imageRect.minX != rhs.imageRect.minX {
                    return lhs.imageRect.minX < rhs.imageRect.minX
                }
                return lhs.imageRect.midY > rhs.imageRect.midY
            }
        }
    }

    /// Blocks in reading order: words on a line separated by a space, lines by
    /// a newline.
    static func composeText(from blocks: [OCRTextBlock]) -> String {
        lines(from: blocks)
            .map { line in line.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
    }

    private static func downscaledImageIfNeeded(_ image: CGImage) -> CGImage? {
        let maxDimension = CGFloat(maximumDimension)
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1.0, maxDimension / max(width, height))
        guard scale < 1.0 else { return nil }

        let targetWidth = Int(width * scale)
        let targetHeight = Int(height * scale)
        guard targetWidth > 0, targetHeight > 0 else { return nil }

        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: image.bitsPerComponent,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: image.bitmapInfo.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    private static func imageRect(
        from normalizedRect: CGRect,
        width: CGFloat,
        height: CGFloat
    ) -> CGRect {
        CGRect(
            x: normalizedRect.minX * width,
            y: normalizedRect.minY * height,
            width: normalizedRect.width * width,
            height: normalizedRect.height * height
        ).integral
    }

    private static func blocksFromObservation(
        from observation: VNRecognizedTextObservation,
        ocrWidth: CGFloat,
        ocrHeight: CGFloat
    ) -> [OCRTextBlock] {
        let tokenLevel = tokenBlocks(
            from: observation,
            imageWidth: ocrWidth,
            imageHeight: ocrHeight
        )
        if !tokenLevel.isEmpty {
            return tokenLevel
        }

        guard let lineLevel = lineBlock(
            from: observation,
            imageWidth: ocrWidth,
            imageHeight: ocrHeight
        ) else {
            return []
        }
        return [lineLevel]
    }

    private static func lineBlock(
        from observation: VNRecognizedTextObservation,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> OCRTextBlock? {
        guard let topCandidate = observation.topCandidates(1).first else { return nil }
        let text = topCandidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let rect = imageRect(
            from: observation.boundingBox,
            width: imageWidth,
            height: imageHeight
        )
        guard rect.width > 1, rect.height > 1 else { return nil }
        return OCRTextBlock(text: text, imageRect: rect)
    }

    private static func tokenBlocks(
        from observation: VNRecognizedTextObservation,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> [OCRTextBlock] {
        guard let candidate = observation.topCandidates(1).first else { return [] }

        let fullText = candidate.string
        var blocks: [OCRTextBlock] = []

        // A token without a usable box would silently drop its text; give up
        // on token-level blocks so the caller falls back to the whole line.
        for range in tokenRanges(in: fullText) {
            guard let box = try? candidate.boundingBox(for: range) else { return [] }

            let rect = imageRect(
                from: box.boundingBox,
                width: imageWidth,
                height: imageHeight
            )
            guard rect.width > 1, rect.height > 1 else { return [] }
            blocks.append(OCRTextBlock(text: String(fullText[range]), imageRect: rect))
        }

        return blocks
    }
}
