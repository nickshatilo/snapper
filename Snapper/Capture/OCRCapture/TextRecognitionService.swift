import AppKit
import Vision

struct OCRTextBlock: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let imageRect: CGRect
}

enum TextRecognitionService {
    private static let maximumDimension = 4800
    /// Vision scales its input down to look for text. From about 1440 pixels a
    /// side it can garble small text, or miss every line of a mostly empty
    /// image, so read at most this many pixels a side at a time.
    private static let tileSize = 1400
    /// Context past each cut. A word up to twice this wide is whole in the tile
    /// that contains its centre; wider ones are read again by themselves.
    private static let tileMargin = 160

    static func recognizeTextBlocks(in image: CGImage) async throws -> [OCRTextBlock] {
        try Task.checkCancellation()
        let cores = tileCores(width: image.width, height: image.height)
        guard cores.count > 1 else {
            return try lines(from: recognizeStrip(image)).flatMap { $0 }
        }

        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let tiles = try await readTwoAtATime(cores) { try recognizeTile($0, of: image, bounds: bounds) }
        // Tiles cut words wider than their margins, such as long URLs. The
        // pieces say where such a word is, so read it again by itself.
        let longWords = joinPieces(tiles.flatMap(\.pieces)).filter { $0.width > CGFloat(2 * tileMargin) }
        let whole = try await readTwoAtATime(longWords) { rect in
            try recognizeWords(in: rect.insetBy(dx: -2 * rect.height, dy: -2 * rect.height), of: image, bounds: bounds)
                .filter { $0.imageRect.width > CGFloat(2 * tileMargin) && covers($0.imageRect, rect) }
        }

        // Neighbouring tiles can place the same word a few pixels apart, so
        // each accepts a little past its core. Keep one reading of each word,
        // and the whole one of a word that was cut.
        var blocks = whole.flatMap { $0 }
        for (core, tile) in zip(cores, tiles) {
            let earlier = blocks.filter { core.intersects(flipped($0.imageRect, in: bounds)) }
            blocks += tile.words.filter { word in !earlier.contains { covers($0.imageRect, word.imageRect) } }
        }
        return lines(from: blocks).flatMap { $0 }
    }

    /// Two at a time: faster than one, without holding a CPU core per tile of
    /// a long page.
    private static func readTwoAtATime<Reading: Sendable>(
        _ areas: [CGRect], _ read: @escaping @Sendable (CGRect) throws -> Reading
    ) async throws -> [Reading] {
        var results = [Reading?](repeating: nil, count: areas.count)
        try await withThrowingTaskGroup(of: (Int, Reading).self) { group in
            func start(_ index: Int) {
                let area = areas[index]
                group.addTask {
                    try Task.checkCancellation()
                    return (index, try autoreleasepool { try read(area) })
                }
            }
            var next = min(2, areas.count)
            (0..<next).forEach(start)
            while let (index, reading) = try await group.next() {
                results[index] = reading
                if next < areas.count {
                    start(next)
                    next += 1
                }
            }
        }
        return results.compactMap { $0 }
    }

    /// The words whose centres are in `core`, and the boxes of long ones that
    /// run into a side where the image goes on.
    private static func recognizeTile(
        _ core: CGRect, of image: CGImage, bounds: CGRect
    ) throws -> (words: [OCRTextBlock], pieces: [CGRect]) {
        let margin = CGFloat(tileMargin)
        let crop = core.insetBy(dx: -margin, dy: -margin).intersection(bounds)
        let words = try recognizeWords(in: flipped(crop, in: bounds), of: image, bounds: bounds)
        // At least a margin's width is left of a word too wide for its tile,
        // and Vision may have split that. Shorter ones are whole next door.
        // Vision leaves out a letter that is cut in half, so allow for one.
        let pieces = words.map(\.imageRect).filter { rect in
            rect.width > margin / 2
                && ((crop.minX > 0 && rect.minX < crop.minX + rect.height)
                    || (crop.maxX < bounds.width && rect.maxX > crop.maxX - rect.height))
        }
        return (words.filter {
            let box = flipped($0.imageRect, in: bounds)
            return core.insetBy(dx: -8, dy: -8).contains(CGPoint(x: box.midX, y: box.midY))
        }, pieces)
    }

    /// Reads one part, given like the words' boxes counting up from the bottom.
    private static func recognizeWords(in rect: CGRect, of image: CGImage, bounds: CGRect) throws -> [OCRTextBlock] {
        // CGImage crops count down from the top. Vision and the editor count
        // up from the bottom of their respective images.
        let crop = flipped(rect, in: bounds).integral.intersection(bounds)
        guard let part = image.cropping(to: crop) else { throw CaptureError.cropFailed }
        return try recognizeStrip(part).map { word in
            let rect = word.imageRect.offsetBy(dx: crop.minX, dy: bounds.height - crop.maxY)
            return OCRTextBlock(text: word.text, imageRect: rect)
        }
    }

    /// Puts together the pieces of cut words. Tiles overlap, so the pieces of
    /// one word do too.
    static func joinPieces(_ pieces: [CGRect]) -> [CGRect] {
        var words: [CGRect] = []
        for piece in pieces.sorted(by: { $0.minX < $1.minX }) {
            if let index = words.firstIndex(where: { word in
                let shared = min(word.maxY, piece.maxY) - max(word.minY, piece.minY)
                return word.maxX > piece.minX && shared > min(word.height, piece.height) / 2
            }) {
                words[index] = words[index].union(piece)
            } else {
                words.append(piece)
            }
        }
        return words
    }

    /// Splits an image into equal parts that fit in `tileSize` together with
    /// their margins. Rects count down from the top.
    static func tileCores(width: Int, height: Int) -> [CGRect] {
        func edges(_ length: Int) -> [Int] {
            var count = 1
            // One margin with a single cut, two for a part cut on both sides.
            while length / count + min(count - 1, 2) * tileMargin > tileSize { count += 1 }
            return (0...count).map { $0 * length / count }
        }
        let columns = edges(width), rows = edges(height)
        return zip(rows, rows.dropFirst()).flatMap { top, bottom in
            zip(columns, columns.dropFirst()).map { left, right in
                CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
        }
    }

    /// Turns a box that counts up from the bottom into one that counts down
    /// from the top, like the tiles, or back.
    private static func flipped(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Whether the two boxes are readings of the same word.
    private static func covers(_ first: CGRect, _ second: CGRect) -> Bool {
        let shared = first.intersection(second)
        guard !shared.isNull else { return false }
        let smaller = min(first.width * first.height, second.width * second.height)
        return shared.width * shared.height > smaller / 2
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
