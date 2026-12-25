import Foundation
import Observation

/// The records shown by the Capture History window, narrowed by its search
/// and capture type.
@MainActor
@Observable
final class HistoryLibrary {
    private(set) var records: [CaptureRecord] = []
    private(set) var results: [CaptureRecord] = []
    private(set) var totalSize = 0
    var query = ""
    var selectedFilter: CaptureMode?
    var selectedRecords: Set<UUID> = []

    @ObservationIgnored
    private let fetch: @MainActor () -> [CaptureRecord]

    init(fetch: @escaping @MainActor () -> [CaptureRecord]) {
        self.fetch = fetch
    }

    func historyDidChange(_ notification: Notification) {
        switch notification.object as? HistoryChange {
        case .recognizedText:
            // The records here come from the context that was just updated, so
            // they already have the new text. Only a search can show it.
            if !query.isEmpty { updateResults() }
        case nil:
            reload()
        }
    }

    func reload() {
        records = fetch()
        totalSize = records.reduce(0) { $0 + $1.fileSize }
        updateResults()
    }

    // Only scan OCR text when the query, filter, or underlying records change.
    func updateResults() {
        results = records.filter { record in
            if let selectedFilter, record.captureType != selectedFilter.rawValue { return false }
            return query.isEmpty ||
                record.applicationName?.localizedCaseInsensitiveContains(query) == true ||
                record.captureType.localizedCaseInsensitiveContains(query) ||
                (record.filePath as NSString).lastPathComponent.localizedCaseInsensitiveContains(query) ||
                record.ocrText?.localizedCaseInsensitiveContains(query) == true
        }
        if !selectedRecords.isEmpty {
            selectedRecords.formIntersection(results.map(\.id))
        }
    }
}
