import Foundation

/// Full-size copies of captures that have no screenshot file. A record owns
/// exactly one, `originals/<record UUID>.png`, which goes when the record is
/// removed or gets a file. Anything else in the folder, or behind a link, is
/// not ours to touch, nor is a copy whose record is gone.
struct HistoryOriginals {
    private let folder: URL

    init(historyDirectory: URL) {
        folder = historyDirectory.appendingPathComponent("originals")
    }

    func url(for recordID: UUID) -> URL {
        folder.appendingPathComponent("\(recordID.uuidString).png")
    }

    func save(_ png: Data, for recordID: UUID) -> SavedFile? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Atomic, so a crash can't leave half an image behind.
        guard (try? isRealFolder()) == true,
              (try? png.write(to: url(for: recordID), options: .atomic)) != nil else { return nil }
        return SavedFile(url(for: recordID))
    }

    /// The record's copy, or nil when there is none. Throws when it can't be
    /// told, e.g. because the folder can't be read.
    func copy(for recordID: UUID) throws -> SavedFile? {
        let url = url(for: recordID)
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            guard try isRealFolder() else { return nil }
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        // A case-insensitive volume also finds a differently spelled file.
        guard try url.resourceValues(forKeys: [.nameKey]).name == url.lastPathComponent else { return nil }
        return SavedFile(url)
    }

    /// Deletes the record's copy. Returns false unless it is certainly gone.
    /// `size` is what was written, or 0 if unknown: another size means the
    /// user saved something over it. So does a match in `savedFiles`.
    func remove(for recordID: UUID, size: Int, savedFiles: [CaptureFileVersion]) -> Bool {
        do {
            guard let copy = try copy(for: recordID), size == 0 || copy.size == size,
                  !savedFiles.contains(copy.version) else { return true }
            try FileManager.default.removeItem(at: copy.url)
            return true
        } catch {
            return false
        }
    }

    // `attributesOfItem` describes a link itself, not where it leads.
    private func isRealFolder() throws -> Bool {
        try FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
    }
}
