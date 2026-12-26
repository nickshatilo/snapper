import CoreGraphics
import Foundation
import ImageIO

/// The test page. Every 8 pt cell has a colour worked out from its position, so
/// a capture is right or wrong by its pixels and a shifted one says by how much.
enum Pattern {
    static let cell = 8

    /// Three bits: red, green and blue, each low or high.
    static func bits(column: Int, row: Int) -> Int {
        var value = UInt64(bitPattern: Int64(row &* 73_856_093 ^ column &* 19_349_663)) &+ 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) & 7)
    }

    /// Well inside the display's range, so converting between colour spaces
    /// never moves a channel across the midpoint.
    static func color(_ bits: Int) -> CGColor {
        func level(_ bit: Int) -> CGFloat { bits >> bit & 1 == 1 ? 0.84 : 0.16 }
        return CGColor(srgbRed: level(0), green: level(1), blue: level(2), alpha: 1)
    }

    /// Draws the page's `rect` (points, counting down from the page's top) at
    /// the same place in a flipped context.
    static func draw(_ rect: CGRect, in context: CGContext) {
        for row in Int(rect.minY) / cell...Int(rect.maxY) / cell {
            for column in Int(rect.minX) / cell...Int(rect.maxX) / cell {
                context.setFillColor(color(bits(column: column, row: row)))
                context.fill(CGRect(x: column * cell, y: row * cell, width: cell, height: cell))
            }
        }
    }
}

/// An image's pixels in sRGB, counting down from the top.
struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
    }

    /// `crop` keeps one part, in pixels counting down from the top.
    init?(file: URL, crop: CGRect? = nil) {
        // Read at once: a source made from a path reads it bit by bit, and the
        // file can be replaced meanwhile. A PNG still being written can already
        // open, with its end missing.
        guard let data = try? Data(contentsOf: file),
              file.pathExtension != "png" || data.suffix(8).starts(with: Data("IEND".utf8)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let part = crop.map({ image.cropping(to: $0) }) ?? image else { return nil }
        self.init(part)
    }

    func rgba(x: Int, y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        let index = (y * width + x) * 4
        return (Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2]), Int(bytes[index + 3]))
    }

    func bits(x: Int, y: Int) -> Int {
        let pixel = rgba(x: x, y: y)
        return (pixel.r > 127 ? 1 : 0) | (pixel.g > 127 ? 2 : 0) | (pixel.b > 127 ? 4 : 0)
    }

    /// How many pixels differ from the page, when the image's top left corner
    /// is `origin` (points) on the page. `step` samples every nth pixel.
    func mismatches(origin: CGPoint, scale: Int, step: Int = 1) -> Int {
        var count = 0
        for y in stride(from: 0, to: height, by: step) {
            let row = floorDiv(Int(origin.y) * scale + y, Pattern.cell * scale)
            for x in stride(from: 0, to: width, by: step) {
                let column = floorDiv(Int(origin.x) * scale + x, Pattern.cell * scale)
                if bits(x: x, y: y) != Pattern.bits(column: column, row: row) { count += 1 }
            }
        }
        return count
    }

    /// Where the image really came from, if it is this page moved a little.
    func findOrigin(near origin: CGPoint, scale: Int, reach: Int = 40) -> CGPoint? {
        let sampled = ((width + 6) / 7) * ((height + 6) / 7)
        for distance in 0...reach {
            for dy in -distance...distance {
                for dx in -distance...distance where max(abs(dx), abs(dy)) == distance {
                    let candidate = CGPoint(x: origin.x + CGFloat(dx), y: origin.y + CGFloat(dy))
                    if mismatches(origin: candidate, scale: scale, step: 7) * 50 < sampled { return candidate }
                }
            }
        }
        return nil
    }

    private func floorDiv(_ value: Int, _ divisor: Int) -> Int {
        value >= 0 ? value / divisor : -((-value + divisor - 1) / divisor)
    }
}
