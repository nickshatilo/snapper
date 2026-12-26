import AppKit
import ImageIO
import SQLite3
import SwiftData

final class HistoryManager {
    let modelContainer: ModelContainer
    /// The store's folder, which also holds the files kept for its records.
    private let directory: URL
    private let originals: HistoryOriginals

    init(storeURL: URL = Constants.App.historyDirectory.appendingPathComponent("History.store")) {
        directory = storeURL.deletingLastPathComponent()
        originals = HistoryOriginals(historyDirectory: directory)
        let schema = Schema([CaptureRecord.self])
        do {
            modelContainer = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: storeURL)])
            MainActor.assumeIsolated { restoreRecordsOfOriginals() }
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
                MainActor.assumeIsolated { restoreRecordsOfOriginals() }
                return
            }
        }

        // Copies whose records are in the unavailable store are left alone, and
        // ones made now get their records at the next normal launch.
        print("Using in-memory history for this session.")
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
        let captureType = result.mode.rawValue
        let timestamp = result.timestamp
        let width = result.width
        let height = result.height
        let appName = result.applicationName

        DispatchQueue.main.async { [modelContainer] in
            let record = CaptureRecord(
                id: recordID,
                timestamp: timestamp,
                captureType: captureType,
                width: width,
                height: height,
                filePath: "",
                applicationName: appName
            )
            modelContainer.mainContext.insert(record)
            try? modelContainer.mainContext.save()
            NotificationCenter.default.post(name: .historyDidChange, object: nil)
        }
    }

    /// Points a record at the files written for it. Applied at once, so a
    /// quit that waits for saves also waits for this.
    @MainActor
    func captureSaved(_ info: CaptureSavedInfo) {
        guard let record = Self.fetchRecord(info.recordID, in: modelContainer) else {
            // Removed from history while its files were being written.
            if info.savedURL != nil || removeOriginal(for: info.recordID, size: info.fileSize) {
                if let thumbnailURL = info.thumbnailURL { Self.removeManagedFile(at: thumbnailURL) }
            } else {
                restoreRecord(for: info.recordID)
                finishRestoring(undeletable: 1)
            }
            return
        }
        record.thumbnailPath = info.thumbnailURL?.path
        if record.filePath.isEmpty {
            record.filePath = info.savedURL?.path ?? ""
            record.fileSize = info.fileSize
        } else {
            // Already saved by hand from Quick Access.
            _ = removeOriginal(for: info.recordID, size: info.fileSize)
        }
        try? modelContainer.mainContext.save()
        NotificationCenter.default.post(name: .historyDidChange, object: nil)
    }

    /// One OCR at a time, so a burst of captures doesn't run several Vision
    /// requests in parallel. The recognition task runs at utility priority
    /// because Vision serializes requests, and text the user is waiting for
    /// would otherwise wait on background-priority work.
    private let ocrQueue = DispatchQueue(label: "com.snapper.history.ocr", qos: .background)
    /// Keep a queued RGBA image near or below 64 MiB, even for long pages.
    private static let ocrMaxPixels: CGFloat = 16 * 1024 * 1024
    private static let ocrMaxWidth: CGFloat = 2400

    /// Recognizes text in a saved capture and stores it on the record so
    /// history search can match on screenshot text. Call off the main thread,
    /// after `captureSaved`.
    /// Retain only the size needed for recognition while the job waits.
    func indexText(in image: CGImage, for recordID: UUID) {
        let ocrImage = Self.downscaledForOCR(image)
        ocrQueue.async { [modelContainer] in
            // Skip records deleted while this job was queued.
            guard Self.recordExists(recordID, in: modelContainer) else { return }

            let recognized = OCRResultBox()
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .utility) {
                recognized.text = try? await TextRecognitionService.recognizeText(in: ocrImage)
                done.signal()
            }
            done.wait()

            let text = recognized.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Self.storeRecognizedText(text, for: recordID, in: modelContainer)
                }
            }
        }
    }

    @MainActor
    static func storeRecognizedText(_ text: String, for recordID: UUID, in modelContainer: ModelContainer) {
        // The record may also have been deleted while OCR ran.
        guard let record = fetchRecord(recordID, in: modelContainer) else { return }
        record.ocrText = text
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

    private static func recordExists(_ recordID: UUID, in modelContainer: ModelContainer) -> Bool {
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                fetchRecord(recordID, in: modelContainer) != nil
            }
        }
    }

    /// Written by the OCR task before it signals, read after the wait.
    private final class OCRResultBox: @unchecked Sendable {
        var text: String?
    }

    @MainActor
    private static func fetchRecord(_ recordID: UUID, in modelContainer: ModelContainer) -> CaptureRecord? {
        let predicate = #Predicate<CaptureRecord> { $0.id == recordID }
        let descriptor = FetchDescriptor<CaptureRecord>(predicate: predicate)
        return try? modelContainer.mainContext.fetch(descriptor).first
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

    func hasOriginal(_ recordID: UUID) -> Bool {
        originals.version(for: recordID) != nil
    }

    /// Gives readable copies without a usable record one again: the app died
    /// before the record was updated, or the store was replaced or unavailable.
    @MainActor
    private func restoreRecordsOfOriginals() {
        let recordIDs = originals.recordIDs()
        guard !recordIDs.isEmpty else { return }
        let complete = Set(fetchAll().filter { !$0.filePath.isEmpty || $0.fileSize > 0 }.map(\.id))
        let savedFiles = filesSavedOverOriginals()
        for recordID in recordIDs where !complete.contains(recordID) {
            guard let version = originals.version(for: recordID), !savedFiles.contains(version) else { continue }
            restoreRecord(for: recordID)
        }
        try? modelContainer.mainContext.save()
    }

    @MainActor
    private func restoreRecord(for recordID: UUID) {
        let url = originals.url(for: recordID)
        guard let version = originals.version(for: recordID),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return }
        var record = Self.fetchRecord(recordID, in: modelContainer)
        if record == nil {
            // How it was captured is no longer known.
            let restored = CaptureRecord(
                id: recordID, timestamp: version.modificationDate, captureType: "screenshot",
                width: width, height: height, filePath: ""
            )
            modelContainer.mainContext.insert(restored)
            record = restored
        }
        record?.fileSize = Int(version.size)
        let thumbnail = Self.thumbnailURL(for: recordID, in: directory)
        if FileManager.default.fileExists(atPath: thumbnail.path) { record?.thumbnailPath = thumbnail.path }
    }

    /// Saves records put back because their picture couldn't be deleted.
    @MainActor
    private func finishRestoring(undeletable: Int) {
        if undeletable > 0 {
            try? modelContainer.mainContext.save()
            PasteboardHelper.showStatus(
                "Couldn’t delete \(undeletable) capture\(undeletable == 1 ? "" : "s")", systemImage: "exclamationmark.triangle"
            )
        }
        NotificationCenter.default.post(name: .historyDidChange, object: nil)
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
            finishRestoring(undeletable: undeletable)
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
