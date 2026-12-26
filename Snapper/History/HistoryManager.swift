import AppKit
import SQLite3
import SwiftData

final class HistoryManager {
    let modelContainer: ModelContainer
    /// The store's folder, which also holds the files kept for its records.
    private let directory: URL
    private let originals: HistoryOriginals
    /// False while the store can't be opened. A copy made then would outlive
    /// the only record of it.
    let keepsCopies: Bool
    /// Captures whose files are still being written, unless they were deleted
    /// meanwhile. Tells a record that was deleted from one that wasn't stored.
    private var savesInProgress: Set<UUID> = []

    init(storeURL: URL = Constants.App.historyDirectory.appendingPathComponent("History.store")) {
        directory = storeURL.deletingLastPathComponent()
        originals = HistoryOriginals(historyDirectory: directory)
        let schema = Schema([CaptureRecord.self])
        do {
            modelContainer = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: storeURL)])
            keepsCopies = true
            MainActor.assumeIsolated { repairInterruptedSaves() }
            return
        } catch {
            print("History store failed to load: \(error)")
        }

        // A bad store must not crash every launch, but a transient failure
        // (lock, permissions, full disk) must not cost the user their history
        // either. Only a file that is itself damaged or unreadable by this
        // schema is moved aside (never deleted) and replaced; otherwise the
        // file is left untouched and this session's history lives in memory.
        if Self.diagnoseStore(at: storeURL) == .unusable, Self.moveStoreAside(at: storeURL) {
            print("Moved the unusable history store aside; starting a new one.")
            if let fresh = try? ModelContainer(for: schema, configurations: [ModelConfiguration(url: storeURL)]) {
                modelContainer = fresh
                keepsCopies = true
                return
            }
        }

        print("Using in-memory history for this session.")
        keepsCopies = false
        do {
            modelContainer = try ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
        } catch {
            fatalError("Failed to create in-memory ModelContainer: \(error)")
        }
    }

    enum StoreDiagnosis: Equatable {
        /// The file is corrupt, not a database, or a healthy database that
        /// still failed to load (incompatible schema / failed migration).
        case unusable
        /// The failure isn't attributable to the file's contents.
        case transient
    }

    /// SwiftData's load error is opaque, so inspect the file directly.
    static func diagnoseStore(at storeURL: URL) -> StoreDiagnosis {
        let fileManager = FileManager.default
        let path = storeURL.path
        let directory = storeURL.deletingLastPathComponent().path
        guard fileManager.fileExists(atPath: path),
              fileManager.isReadableFile(atPath: path),
              fileManager.isWritableFile(atPath: path),
              fileManager.isWritableFile(atPath: directory) else {
            return .transient
        }

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let openStatus = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil)
        if openStatus != SQLITE_OK {
            return isCorruption(openStatus) ? .unusable : .transient
        }

        // quick_check reads every page; garbage files fail here with NOTADB.
        var statement: OpaquePointer?
        let prepareStatus = sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &statement, nil)
        guard prepareStatus == SQLITE_OK else {
            sqlite3_finalize(statement)
            return isCorruption(prepareStatus) ? .unusable : .transient
        }
        let stepStatus = sqlite3_step(statement)
        let firstRow = stepStatus == SQLITE_ROW ? sqlite3_column_text(statement, 0).map { String(cString: $0) } : nil
        sqlite3_finalize(statement)
        if stepStatus != SQLITE_ROW {
            return isCorruption(stepStatus) ? .unusable : .transient
        }
        if firstRow != "ok" {
            return .unusable
        }

        // A lock held by another process is transient.
        let lockStatus = sqlite3_exec(db, "BEGIN IMMEDIATE; ROLLBACK;", nil, nil, nil)
        if lockStatus != SQLITE_OK {
            return isCorruption(lockStatus) ? .unusable : .transient
        }

        // A healthy, unlocked, writable database that SwiftData still
        // refused: an incompatible or failed-migration schema.
        return .unusable
    }

    private static func isCorruption(_ status: Int32) -> Bool {
        let primary = status & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }

    /// Renames the store and its SQLite sidecar files to
    /// "History.store.broken-<timestamp>[-wal|-shm]". Never deletes anything:
    /// if any rename fails, the ones already done are undone and it returns
    /// false, leaving the store exactly where it was.
    @discardableResult
    static func moveStoreAside(at storeURL: URL) -> Bool {
        let fileManager = FileManager.default
        let suffix = ".broken-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        var moved: [(source: URL, destination: URL)] = []
        for sidecar in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: storeURL.path + sidecar)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            let destination = URL(fileURLWithPath: storeURL.path + suffix + sidecar)
            do {
                try fileManager.moveItem(at: source, to: destination)
                moved.append((source, destination))
            } catch {
                for item in moved.reversed() {
                    try? fileManager.moveItem(at: item.destination, to: item.source)
                }
                return false
            }
        }
        return true
    }

    /// Adds a capture that was just taken. Its files are still being written;
    /// `captureSaved` fills them in.
    func saveCapture(result: CaptureResult, recordID: UUID = UUID()) {
        DispatchQueue.main.async { [self] in
            savesInProgress.insert(recordID)
            // Not the main context: after a failed save it finds records that
            // aren't stored, and can call saving them a success.
            let context = ModelContext(modelContainer)
            context.insert(Self.makeRecord(for: result, id: recordID))
            // `captureSaved` tries again if this fails.
            try? context.save()
            NotificationCenter.default.post(name: .historyDidChange, object: nil)
        }
    }

    private static func makeRecord(for result: CaptureResult, id: UUID) -> CaptureRecord {
        CaptureRecord(
            id: id,
            timestamp: result.timestamp,
            captureType: result.mode.rawValue,
            width: result.width,
            height: result.height,
            filePath: "",
            applicationName: result.applicationName
        )
    }

    /// Points a record at the files written for it. Applied at once, so a
    /// quit that waits for saves also waits for this. Returns `info` without
    /// its copy if that isn't safe in history, because the record of it
    /// couldn't be stored.
    @MainActor
    @discardableResult
    func captureSaved(_ info: CaptureSavedInfo) -> CaptureSavedInfo {
        let wasDeleted = savesInProgress.remove(info.recordID) == nil
        let context = ModelContext(modelContainer)
        defer { NotificationCenter.default.post(name: .historyDidChange, object: nil) }
        do {
            let record: CaptureRecord
            if let stored = try Self.fetchRecord(info.recordID, in: context) {
                record = stored
            } else {
                if wasDeleted {
                    if info.copy == nil || removeOriginal(for: info.recordID, size: info.size) {
                        if let thumbnailURL = info.thumbnailURL { Self.removeManagedFile(at: thumbnailURL) }
                        return info
                    }
                    reportUndeletable(1)
                }
                record = Self.makeRecord(for: info.result, id: info.recordID)
                context.insert(record)
            }
            record.thumbnailPath = info.thumbnailURL?.path
            if record.filePath.isEmpty {
                record.filePath = info.file?.url.path ?? ""
                record.fileSize = info.size
            } else {
                // Already saved by hand from Quick Access.
                _ = removeOriginal(for: info.recordID, size: info.size)
            }
            try context.save()
            return info
        } catch {
            // Only a deletion removes the copy. It stays, but doesn't count.
            guard info.copy != nil else { return info }
            PasteboardHelper.showStatus("Couldn’t keep a copy in History", systemImage: "exclamationmark.triangle")
            var info = info
            info.copy = nil
            return info
        }
    }

    // MARK: - Text in captures

    /// Records whose text is still to be read, newest last. Only their IDs, as
    /// a burst of captures can wait for hours on a slow Mac.
    private var unread: [UUID] = []
    private var isReadingText = false
    /// Replaced in tests.
    var recognizeText: (CGImage) async throws -> String = TextRecognitionService.recognizeText
    /// Keep the RGBA image that is read near or below 64 MiB, even for long pages.
    private static let ocrMaxPixels: CGFloat = 16 * 1024 * 1024
    private static let ocrMaxWidth: CGFloat = 2400
    /// How far back `readMissedText` looks.
    private static let missedTextDays = 7

    /// Reads the text in a capture, so history search can match on it. Call
    /// after `captureSaved`: the picture is loaded from disk when its turn comes.
    @MainActor
    func readText(of recordID: UUID) {
        unread.append(recordID)
        readNextTexts()
    }

    /// Continues with captures that were never read because the app quit first.
    ///
    /// Before 2.1 a capture without any text looked the same as one that was
    /// never read, so all of these would be read again. Reading only the last
    /// few days finds what was missed recently without working through years.
    func readMissedText() {
        DispatchQueue.global(qos: .utility).async { [self] in
            let start = Date(timeIntervalSinceNow: -86_400 * Double(Self.missedTextDays))
            let missed = FetchDescriptor<CaptureRecord>(
                predicate: #Predicate { $0.ocrText == nil && $0.timestamp > start }, sortBy: [SortDescriptor(\.timestamp)]
            )
            let recordIDs = ((try? ModelContext(modelContainer).fetch(missed)) ?? []).map(\.id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.unread.insert(contentsOf: recordIDs, at: 0)
                    self.readNextTexts()
                }
            }
        }
    }

    /// One capture at a time, so a burst doesn't run several Vision requests in
    /// parallel. At utility priority because Vision serializes requests, and
    /// text the user is waiting for would otherwise wait on background-priority
    /// work.
    @MainActor
    private func readNextTexts() {
        guard !isReadingText else { return }
        isReadingText = true
        Task(priority: .utility) { @MainActor in
            while let recordID = unread.popLast() {
                // It may have been deleted, or read already.
                guard let record = try? Self.fetchRecord(recordID, in: modelContainer.mainContext),
                      record.ocrText == nil else { continue }
                let url = imageURL(for: record), size = record.fileSize
                let text = await Task.detached(priority: .utility) { [recognizeText] () -> String? in
                    guard let image = Self.loadForOCR(url, size: size) else { return nil }
                    return try? await recognizeText(image)
                }.value
                if let text { Self.storeRecognizedText(text, for: recordID, in: modelContainer) }
            }
            isReadingText = false
        }
    }

    /// Nil when the file was moved, or isn't the one Snapper wrote any more.
    private static func loadForOCR(_ url: URL, size: Int) -> CGImage? {
        autoreleasepool {
            guard SavedFile(url)?.size == size else { return nil }
            return ImageUtils.loadImage(at: url).map { downscaledForOCR($0.image) }
        }
    }

    /// An empty text means the capture was read and has none; nil means it was
    /// never read.
    @MainActor
    static func storeRecognizedText(_ text: String, for recordID: UUID, in modelContainer: ModelContainer) {
        // The record may also have been deleted while OCR ran.
        guard let record = try? fetchRecord(recordID, in: modelContainer.mainContext) else { return }
        record.ocrText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try? modelContainer.mainContext.save()
        NotificationCenter.default.post(name: .historyDidChange, object: HistoryChange.recognizedText)
    }

    static func downscaledForOCR(_ image: CGImage) -> CGImage {
        // TextRecognitionService tiles vertically. A longest-side cap here
        // used to reduce 16 px lettering on a 20,000 px page to just 2 px.
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(ocrMaxWidth / width, sqrt(ocrMaxPixels / (width * height)))
        guard scale < 1 else { return image }
        let size = CGSize(
            width: max(1, (width * scale).rounded()),
            height: max(1, (height * scale).rounded())
        )
        return ImageUtils.resize(image, to: size) ?? image
    }

    @MainActor
    private static func fetchRecord(_ recordID: UUID, in context: ModelContext) throws -> CaptureRecord? {
        let predicate = #Predicate<CaptureRecord> { $0.id == recordID }
        let descriptor = FetchDescriptor<CaptureRecord>(predicate: predicate)
        return try context.fetch(descriptor).first
    }

    private static func thumbnailDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent("thumbnails")
    }

    private static func thumbnailURL(for recordID: UUID, in directory: URL) -> URL {
        thumbnailDirectory(in: directory).appendingPathComponent("\(recordID.uuidString).png")
    }

    static func saveThumbnail(_ image: CGImage, for recordID: UUID, in directory: URL) -> URL? {
        let url = thumbnailURL(for: recordID, in: directory)

        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if ImageUtils.save(image, to: url, format: .png) {
            return url
        }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    // MARK: - Full-size copies

    /// Where a record's full-size image is: its screenshot file, or the copy
    /// kept here when it has none. The file may no longer exist.
    func imageURL(for record: CaptureRecord) -> URL {
        record.filePath.isEmpty ? originals.url(for: record.id) : URL(fileURLWithPath: record.filePath)
    }

    /// The app may have died after a copy was written and before its record
    /// said so. Only records without any image are looked at.
    @MainActor
    private func repairInterruptedSaves() {
        let context = modelContainer.mainContext
        let interrupted = FetchDescriptor<CaptureRecord>(predicate: #Predicate { $0.filePath == "" && $0.fileSize == 0 })
        for record in (try? context.fetch(interrupted)) ?? [] {
            guard let copy = try? originals.copy(for: record.id) else { continue }
            record.fileSize = copy.size
            // The thumbnail is written before the copy.
            record.thumbnailPath = Self.thumbnailURL(for: record.id, in: directory).path
        }
        if context.hasChanges { try? context.save() }
    }

    private func reportUndeletable(_ count: Int) {
        PasteboardHelper.showStatus(
            "Couldn’t delete \(count) capture\(count == 1 ? "" : "s")", systemImage: "exclamationmark.triangle"
        )
    }

    @MainActor
    private func removeOriginal(for recordID: UUID, size: Int) -> Bool {
        originals.remove(for: recordID, size: size, savedFiles: filesSavedOverOriginals())
    }

    /// Screenshot files the user saved into the originals folder, which makes
    /// them theirs even under the name of a copy.
    @MainActor
    private func filesSavedOverOriginals() -> [CaptureFileVersion] {
        let descriptor = FetchDescriptor<CaptureRecord>(predicate: #Predicate { $0.filePath.contains("/originals/") })
        return ((try? modelContainer.mainContext.fetch(descriptor)) ?? []).compactMap {
            CaptureFileVersion(URL(fileURLWithPath: $0.filePath).resolvingSymlinksInPath())
        }
    }

    @MainActor
    func fetchAll(sortedBy sortOrder: SortOrder = .reverse) -> [CaptureRecord] {
        let descriptor = FetchDescriptor<CaptureRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: sortOrder)]
        )
        return (try? modelContainer.mainContext.fetch(descriptor)) ?? []
    }

    /// Points a record at the file its capture was saved to after the fact
    /// (captures taken with "Save to File" off start out with no file).
    func updateFile(recordID: UUID, url: URL, fileSize: Int) {
        let filePath = url.path
        let resolvedFileSize = max(0, fileSize)
        DispatchQueue.main.async { [self] in
            let predicate = #Predicate<CaptureRecord> { $0.id == recordID }
            let descriptor = FetchDescriptor<CaptureRecord>(predicate: predicate)
            guard let record = try? modelContainer.mainContext.fetch(descriptor).first else { return }

            let originalSize = record.filePath.isEmpty ? record.fileSize : 0
            record.filePath = filePath
            record.fileSize = resolvedFileSize
            // The copy goes only once the store knows about the file.
            if (try? modelContainer.mainContext.save()) != nil {
                _ = removeOriginal(for: recordID, size: originalSize)
            }
            NotificationCenter.default.post(name: .historyDidChange, object: nil)
        }
    }

    func delete(_ record: CaptureRecord) {
        delete(recordID: record.id)
    }

    func delete(recordID: UUID) {
        DispatchQueue.main.async { [self] in
            // A record that couldn't be stored leaves just its copy to delete.
            do {
                guard try Self.fetchRecord(recordID, in: modelContainer.mainContext) == nil else { return }
                // A save still running must not bring it back.
                savesInProgress.remove(recordID)
                if !removeOriginal(for: recordID, size: 0) { reportUndeletable(1) }
            } catch {}
        }
        delete(matching: #Predicate<CaptureRecord> { $0.id == recordID })
    }

    func delete(recordIDs: Set<UUID>) {
        guard !recordIDs.isEmpty else { return }
        let ids = Array(recordIDs)
        delete(matching: #Predicate<CaptureRecord> { ids.contains($0.id) })
    }

    func deleteOlderThan(days: Int) {
        guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return }
        delete(matching: #Predicate<CaptureRecord> { $0.timestamp < cutoff })
    }

    func clearAll() {
        delete(matching: nil)
    }

    private func delete(matching predicate: Predicate<CaptureRecord>?) {
        DispatchQueue.main.async { [self] in
            let descriptor = FetchDescriptor<CaptureRecord>(predicate: predicate)
            guard let records = try? modelContainer.mainContext.fetch(descriptor), !records.isEmpty else { return }

            // A failed store write must not leave the surviving records with
            // missing images. Read the paths before SwiftData invalidates
            // the deleted objects, and only remove files after a successful save.
            let thumbnailDirectory = Self.thumbnailDirectory(in: directory)
            let removed = records.map { (record: $0.copy(), thumbnail: Self.managedThumbnail(for: $0, in: thumbnailDirectory)) }
            let savedFiles = filesSavedOverOriginals()
            let context = modelContainer.mainContext
            for record in records { context.delete(record) }
            do {
                try context.save()
            } catch {
                context.rollback()
                PasteboardHelper.showStatus("Couldn’t remove captures from history", systemImage: "exclamationmark.triangle")
                return
            }
            savesInProgress.subtract(removed.map(\.record.id))
            var undeletable = 0
            for (record, thumbnail) in removed {
                let size = record.filePath.isEmpty ? record.fileSize : 0
                if originals.remove(for: record.id, size: size, savedFiles: savedFiles) {
                    if let thumbnail { Self.removeManagedFile(at: thumbnail) }
                } else {
                    // Don't hide a picture that anyone can still open.
                    context.insert(record)
                    undeletable += 1
                }
            }
            if undeletable > 0 {
                try? context.save()
                reportUndeletable(undeletable)
            }
            NotificationCenter.default.post(name: .historyDidChange, object: nil)
        }
    }

    static func managedThumbnail(for record: CaptureRecord, in directory: URL) -> URL? {
        guard let path = record.thumbnailPath, !path.isEmpty else { return nil }
        // Only a thumbnail we could have created for this record is ours to remove.
        let thumbnail = directory.appendingPathComponent("\(record.id.uuidString).png").standardizedFileURL
        guard thumbnail == URL(fileURLWithPath: path).standardizedFileURL else { return nil }
        guard record.filePath.isEmpty || thumbnail != URL(fileURLWithPath: record.filePath).standardizedFileURL else {
            return nil
        }
        return thumbnail
    }

    static func removeManagedFile(at url: URL) {
        // A replaced path must never recursively delete a directory.
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? FileManager.default.removeItem(at: url)
    }

}

/// Posted as the object of `.historyRecordFileSaved` when a capture that had
/// no file on disk is saved.
struct HistoryFileUpdate {
    let recordID: UUID
    let url: URL
    let fileSize: Int
}

/// Posted as the object of `.historyDidChange` when a change is narrower than
/// "anything may be different". Without one, listeners reload everything.
enum HistoryChange {
    /// Recognized text was stored on an existing record. No record was added
    /// or removed, and nothing else about it changed.
    case recognizedText
}

extension Notification.Name {
    static let historyDidChange = Notification.Name("historyDidChange")
    static let historyRecordFileSaved = Notification.Name("historyRecordFileSaved")
}
