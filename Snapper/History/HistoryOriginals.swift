import Foundation

/// Full-size copies of captures that have no screenshot file. A record owns
/// exactly one, `originals/<record UUID>.png`. Anything else in the folder,
/// and anything reached through a link, is not ours to touch.
struct HistoryOriginals {
    private let folder: URL

    init(historyDirectory: URL) {
        folder = historyDirectory.appendingPathComponent("originals")
    }

    func url(for recordID: UUID) -> URL {
        folder.appendingPathComponent("\(recordID.uuidString).png")
    }

    func save(_ png: Data, for recordID: UUID) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Atomic, so a crash can't leave half an image behind.
        return isRealFolder && (try? png.write(to: url(for: recordID), options: .atomic)) != nil
    }

    /// The record's copy as it is on disk, or nil when there is none.
    func version(for recordID: UUID) -> CaptureFileVersion? {
        let url = url(for: recordID)
        // A case-insensitive volume also finds a differently spelled file.
        guard isRealFolder, let version = CaptureFileVersion(url),
              (try? url.resourceValues(forKeys: [.nameKey]).name) == url.lastPathComponent else { return nil }
        return version
    }

    /// Every record ID with a copy, readable or not.
    func recordIDs() -> [UUID] {
        guard isRealFolder else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            UUID(uuidString: (name as NSString).deletingPathExtension).flatMap {
                version(for: $0) != nil && url(for: $0).lastPathComponent == name ? $0 : nil
            }
        }
    }

    /// Deletes the record's copy. Returns false only if it is still there.
    /// `size` is what was written, or 0 if unknown: another size means the
    /// user saved something over it. So does a match in `savedFiles`.
    func remove(for recordID: UUID, size: Int, savedFiles: [CaptureFileVersion]) -> Bool {
        guard let version = version(for: recordID), size == 0 || version.size == UInt64(size),
              !savedFiles.contains(version) else { return true }
        return (try? FileManager.default.removeItem(at: url(for: recordID))) != nil
    }

    // `attributesOfItem` describes a link itself, not where it leads.
    private var isRealFolder: Bool {
        (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.type] as? FileAttributeType == .typeDirectory
    }
}
