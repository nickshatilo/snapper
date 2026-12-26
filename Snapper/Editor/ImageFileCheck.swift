import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ImageIO opens files that were cut short, by a failed download for example,
/// and leaves what is missing grey, black or empty. It reports that for some
/// formats only. The others say how long they are, so compare that with the
/// file itself.
enum ImageFileCheck {
    static func isCutShort(_ data: Data, type: UTType) -> Bool {
        if type.identifier == "public.mpo-image" || type == .jpeg {
            return !data.withUnsafeBytes(hasJPEGEnd) && dependsOnMissingData(data)
        }
        return data.withUnsafeBytes { raw in
            switch type {
            case .png: return isPNGCutShort(Bytes(raw: raw, bigEndian: true))
            case .tiff: return isTIFFCutShort(Bytes(raw: raw, bigEndian: raw.first == 0x4D))
            case .bmp: return isBMPCutShort(Bytes(raw: raw, bigEndian: false))
            case .ico: return isICOCutShort(Bytes(raw: raw, bigEndian: false))
            case .icns: return Bytes(raw: raw, bigEndian: true).int(4, 4).map { $0 > raw.count } ?? true
            case UTType("com.adobe.photoshop-image"): return isPSDCutShort(Bytes(raw: raw, bigEndian: true))
            default: return false
            }
        }
    }

    /// Reads numbers, and nil past the end of the file.
    private struct Bytes {
        let raw: UnsafeRawBufferPointer
        let bigEndian: Bool

        func int(_ at: Int, _ size: Int) -> Int? {
            guard has(size, at) else { return nil }
            return (0..<size).reduce(0) { $0 << 8 | Int(raw[at + (bigEndian ? $1 : size - 1 - $1)]) }
        }

        func has(_ length: Int, _ at: Int) -> Bool { at >= 0 && at <= raw.count && length <= raw.count - at }
    }

    /// The picture is whole if the closing chunk was reached.
    private static func isPNGCutShort(_ file: Bytes) -> Bool {
        var at = 8
        while let length = file.int(at, 4), let name = file.int(at + 4, 4) {
            if name == 0x4945_4E44 { return false }
            at += 12 + length
        }
        return true
    }

    /// Every strip or tile of the first page has to be inside the file.
    private static func isTIFFCutShort(_ file: Bytes) -> Bool {
        // Big TIFFs, over 4 GB, are laid out differently.
        guard file.int(2, 2) == 42 else { return false }
        guard let directory = file.int(4, 4), let entries = file.int(directory, 2) else { return true }
        var offsets: [Int] = [], lengths: [Int] = []
        for index in 0..<entries {
            let entry = directory + 2 + index * 12
            guard let tag = file.int(entry, 2), let kind = file.int(entry + 2, 2), let count = file.int(entry + 4, 4) else { return true }
            guard [273, 324, 279, 325].contains(tag), kind == 3 || kind == 4 else { continue }
            let size = kind == 3 ? 2 : 4
            guard let start = count * size <= 4 ? entry + 8 : file.int(entry + 8, 4), file.has(count * size, start) else { return true }
            let values = (0..<count).compactMap { file.int(start + $0 * size, size) }
            if tag == 273 || tag == 324 { offsets = values } else { lengths = values }
        }
        // Some old files leave out the lengths.
        return offsets.enumerated().contains { index, offset in
            !file.has(index < lengths.count ? lengths[index] : 1, offset)
        }
    }

    private static func isBMPCutShort(_ file: Bytes) -> Bool {
        guard let start = file.int(10, 4), let header = file.int(14, 4), header >= 40,
              let width = file.int(18, 4), let storedHeight = file.int(22, 4),
              let depth = file.int(28, 2), let compression = file.int(30, 4),
              compression == 0 || compression == 3 else { return false }
        // Pictures stored from the top down have a negative height.
        let height = abs(Int(Int32(truncatingIfNeeded: storedHeight)))
        guard width > 0, height > 0, width < 1 << 24, height < 1 << 24, depth <= 64 else { return false }
        // Some programs leave out the padding after the last row.
        let row = (width * depth + 31) / 32 * 4
        return !file.has(row * (height - 1) + (width * depth + 7) / 8, start)
    }

    private static func isICOCutShort(_ file: Bytes) -> Bool {
        guard let count = file.int(4, 2) else { return true }
        return (0..<count).contains { index in
            guard let length = file.int(14 + index * 16, 4), let start = file.int(18 + index * 16, 4) else { return true }
            return !file.has(length, start)
        }
    }

    /// The flattened picture comes last, after three sections of any length.
    private static func isPSDCutShort(_ file: Bytes) -> Bool {
        guard file.int(4, 2) == 1 else { return false }
        guard let channels = file.int(12, 2), let height = file.int(14, 4),
              let width = file.int(18, 4), let depth = file.int(22, 2) else { return true }
        guard width < 1 << 24, height < 1 << 24, depth <= 32, channels <= 56 else { return false }
        var at = 26
        for _ in 0..<3 {
            guard let length = file.int(at, 4) else { return true }
            at += 4 + length
        }
        guard let compression = file.int(at, 2) else { return true }
        at += 2
        let rows = channels * height
        if compression == 0 { return !file.has(rows * ((width * depth + 7) / 8), at) }
        guard compression == 1 else { return false }
        guard file.has(rows * 2, at) else { return true }
        return !file.has(rows * 2 + (0..<rows).reduce(0) { $0 + (file.int(at + $1 * 2, 2) ?? 0) }, at)
    }

    private static func hasJPEGEnd(_ raw: UnsafeRawBufferPointer) -> Bool {
        var at = 2
        while at + 1 < raw.count {
            guard raw[at] == 0xFF else { at += 1; continue }
            switch raw[at + 1] {
            case 0xD9: return true
            case 0xFF: at += 1
            case 0x00, 0x01, 0xD0...0xD8: at += 2
            default:
                guard at + 3 < raw.count else { return false }
                at += 2 + (Int(raw[at + 2]) << 8 | Int(raw[at + 3]))
            }
        }
        return false
    }

    /// Some cameras leave out a JPEG's end marker, which costs nothing. If the
    /// picture changes with whatever comes after the file, part of it is missing.
    private static func dependsOnMissingData(_ data: Data) -> Bool {
        func pixels(followedBy byte: UInt8) -> CFData? {
            let longer = data + [0] + Data(repeating: byte, count: 4096) + [0xFF, 0xD9]
            return CGImageSourceCreateWithData(longer as CFData, nil)
                .flatMap { CGImageSourceCreateImageAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), nil) }?
                .dataProvider?.data
        }
        guard let first = pixels(followedBy: 0x00), let second = pixels(followedBy: 0xAA) else { return true }
        return first != second
    }
}
