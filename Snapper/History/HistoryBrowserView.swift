import SwiftUI
import SwiftData

private let historyThumbnailCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 96
    return cache
}()

struct HistoryBrowserView: View {
    let historyManager: HistoryManager
    @State private var library: HistoryLibrary
    @State private var searchText = ""
    @FocusState private var searching: Bool
    @AppStorage("historyShowsGrid") private var showGrid = true
    @State private var confirmingRemoval = false

    private let columns = [GridItem(.adaptive(minimum: 210, maximum: 320), spacing: 16)]
    // Timer captures are filed under their actual mode. OCR only copies text.
    private static let filterModes: [CaptureMode] = [.fullscreen, .area, .window, .scroll]

    init(historyManager: HistoryManager) {
        self.historyManager = historyManager
        _library = State(initialValue: HistoryLibrary { historyManager.fetchAll() })
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if library.results.isEmpty {
                emptyState
            } else if showGrid {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        ForEach(library.results, id: \.id) { record in
                            item(record, grid: true)
                        }
                    }
                    .padding(18)
                }
            } else {
                List(library.results, id: \.id) { record in
                    item(record, grid: false)
                }
            }
            Divider()
            statusBar
        }
        .onAppear { library.reload() }
        .task(id: searchText) {
            if !searchText.isEmpty {
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
            }
            library.query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            library.updateResults()
        }
        .onChange(of: library.selectedFilter) { library.updateResults() }
        .onReceive(NotificationCenter.default.publisher(for: .historyDidChange)) { notification in
            library.historyDidChange(notification)
        }
        .alert("Remove selected captures from history?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive, action: deleteSelected)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved screenshots will stay on disk. Captures that are only in History will be deleted.")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f")
                    .help("Find (⌘F)")
                TextField("Search text, app or filename", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searching)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Clear search")
                }
            }
            .buttonStyle(.plain)
            .padding(8)
            .background(.background, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(searching ? Color.accentColor : .secondary.opacity(0.25))
            }
            .frame(maxWidth: 350)
            Spacer(minLength: 0)
            Picker("Capture type", selection: $library.selectedFilter) {
                Text("All captures").tag(nil as CaptureMode?)
                ForEach(Self.filterModes, id: \.self) { mode in
                    Text(mode.displayName).tag(mode as CaptureMode?)
                }
            }
            .labelsHidden()
            .frame(width: 128)
            Picker("View", selection: $showGrid) {
                Label("Grid", systemImage: "square.grid.2x2").tag(true)
                Label("List", systemImage: "list.bullet").tag(false)
            }
            .labelStyle(.iconOnly)
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: library.records.isEmpty ? "photo.on.rectangle.angled" : "magnifyingglass")
                .font(.system(size: 38))
                .foregroundStyle(.tint)
                .padding(.bottom, 6)
            Text(library.records.isEmpty ? "No captures yet" : "No matching captures")
                .font(.title2.weight(.semibold))
            if library.records.isEmpty {
                Text("Take a screenshot from the Snapper menu to see it here.")
                    .foregroundStyle(.secondary)
            } else {
                Button("Clear filters") {
                    searchText = ""
                    library.selectedFilter = nil
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusBar: some View {
        HStack {
            if library.selectedRecords.isEmpty {
                Text(library.results.count == 1 ? "1 capture" : "\(library.results.count) captures")
                Spacer()
                Text("Library · \(ByteCountFormatter.string(fromByteCount: Int64(library.totalSize), countStyle: .file))")
            } else {
                Text("\(library.selectedRecords.count) selected")
                Button("Deselect All") { library.selectedRecords.removeAll() }
                Spacer()
                Button("Remove from History", role: .destructive) { confirmingRemoval = true }
            }
        }
        .font(.callout)
        .monospacedDigit()
        .frame(height: 40)
        .padding(.horizontal, 18)
        .background(.bar)
    }

    private func item(_ record: CaptureRecord, grid: Bool) -> some View {
        FileAvailability(
            path: historyManager.imageURL(for: record).path,
            isSaved: !record.filePath.isEmpty,
            hasImage: record.fileSize > 0
        ) { status, available in
            let selected = library.selectedRecords.contains(record.id)
            let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                              : AnyLayout(HStackLayout(spacing: 12))
            layout {
                HistoryThumbnailImageView(path: record.thumbnailPath, cornerRadius: 7)
                    .frame(width: grid ? nil : 80)
                    .overlay(alignment: .topLeading) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .font(.title3)
                                .padding(5)
                        }
                    }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.applicationName ?? record.captureType.capitalized)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        Text("\(record.width) × \(record.height) px")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let status {
                            Text(status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 2)
                    if !grid {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(record.fileSize), countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Menu { recordActions(record, available: available) } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Capture actions")
                }
                Text(record.timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(9)
            .background(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.18), lineWidth: selected ? 2 : 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { toggleSelection(record) }
            .accessibilityAction(named: selected ? "Deselect" : "Select") { toggleSelection(record) }
            .contextMenu { recordActions(record, available: available) }
        }
    }

    private func toggleSelection(_ record: CaptureRecord) {
        if library.selectedRecords.contains(record.id) {
            library.selectedRecords.remove(record.id)
        } else {
            library.selectedRecords.insert(record.id)
        }
    }

    @ViewBuilder
    private func recordActions(_ record: CaptureRecord, available: Bool) -> some View {
        // Captures whose file was moved or deleted since, and unsaved ones
        // from before History kept copies, have nothing to open or copy.
        Button("Open in Editor") {
            if let loaded = loadImage(for: record) {
                NotificationCenter.default.post(
                    name: .openEditor,
                    object: ImageWrapper(loaded.image, scale: loaded.scale)
                )
            }
        }
        .disabled(!available)
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.filePath)])
        }
        .disabled(!available || record.filePath.isEmpty)
        Button("Copy") {
            if let loaded = loadImage(for: record) {
                PasteboardHelper.copyImage(
                    loaded.image,
                    scale: loaded.scale,
                    showsConfirmation: true,
                    confirmationScreen: NSApp.keyWindow?.screen
                )
            }
        }
        .disabled(!available)
        Divider()
        // The history entry goes away; a saved screenshot file is kept.
        Button("Remove from History", role: .destructive) {
            removeThumbnailFromCache(for: record)
            historyManager.delete(record)
        }
    }

    /// Loads a record's screenshot with its backing scale (pixels per point),
    /// so Retina captures keep their on-screen size in the editor and when
    /// pasted.
    private func loadImage(for record: CaptureRecord) -> (image: CGImage, scale: CGFloat)? {
        ImageUtils.loadImage(at: historyManager.imageURL(for: record))
    }

    private func deleteSelected() {
        for record in library.results where library.selectedRecords.contains(record.id) {
            removeThumbnailFromCache(for: record)
        }
        historyManager.delete(recordIDs: library.selectedRecords)
        library.selectedRecords.removeAll()
    }

    private func removeThumbnailFromCache(for record: CaptureRecord) {
        if let path = record.thumbnailPath {
            historyThumbnailCache.removeObject(forKey: path as NSString)
        }
    }
}

private struct FileAvailability<Content: View>: View {
    let path: String
    /// Whether `path` is the user's screenshot file, not History's own copy.
    let isSaved: Bool
    /// Whether an image was ever written to `path`.
    let hasImage: Bool
    @ViewBuilder let content: (_ status: String?, _ available: Bool) -> Content
    @State private var missing = false
    @State private var refresh = 0

    var body: some View {
        content(status, !missing && (isSaved || hasImage))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh += 1
            }
            .task(id: Check(path: path, hasImage: hasImage, refresh: refresh)) {
                let exists = await Task.detached(priority: .utility) { [path] in
                    FileManager.default.fileExists(atPath: path)
                }.value
                if !Task.isCancelled { missing = !exists }
            }
    }

    private var status: String? {
        if isSaved { return missing ? "File missing" : nil }
        return missing || !hasImage ? "Not saved to disk" : "Only in History"
    }

    private struct Check: Hashable {
        let path: String
        let hasImage: Bool
        let refresh: Int
    }
}

private struct HistoryThumbnailImageView: View {
    let path: String?
    let cornerRadius: CGFloat
    @State private var image: NSImage?
    @State private var loadingPath: String?

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(.quaternary.opacity(0.55))
            .aspectRatio(16/10, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                } else {
                    Image(systemName: "photo")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                }
            }
            .onAppear {
                loadThumbnailIfNeeded()
            }
            .onChange(of: path) { _, _ in
                image = nil
                loadingPath = nil
                loadThumbnailIfNeeded()
            }
    }

    private func loadThumbnailIfNeeded() {
        guard let path else {
            image = nil
            return
        }
        let key = path as NSString
        if let cached = historyThumbnailCache.object(forKey: key) {
            image = cached
            return
        }
        guard loadingPath != path else { return }
        loadingPath = path

        DispatchQueue.global(qos: .utility).async {
            let loaded = NSImage(contentsOfFile: path)
            if let loaded {
                historyThumbnailCache.setObject(loaded, forKey: key)
            }
            DispatchQueue.main.async {
                guard loadingPath == path else { return }
                image = loaded
            }
        }
    }
}
