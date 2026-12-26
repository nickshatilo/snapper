import AppKit

@Observable
final class CanvasState {
    struct Snapshot {
        let baseImage: CGImage
        let annotations: [any Annotation]
        let selectedAnnotationID: UUID?
        let selectedAnnotationIDs: Set<UUID>
    }

    var baseImage: CGImage
    var annotations: [any Annotation] = []
    var isOCRProcessing: Bool
    var recognizedTextRegionCount: Int = 0
    var hasSelectedText = false
    @ObservationIgnored var selectRecognizedText: (() -> Void)?
    @ObservationIgnored var copyRecognizedText: (() -> Void)?
    var zoomLevel: CGFloat = 1.0
    var panOffset: CGPoint = .zero
    @ObservationIgnored var focusCanvas: (() -> Void)?
    @ObservationIgnored var changeZoom: ((EditorCommand) -> Void)?
    var controlsHidden = false
    var showCommands = false
    var openGroup: ToolGroup?
    var isInteracting = false
    var resizingFontSize: CGFloat?
    var presentation = PresentationFrame()
    var selectedAnnotationID: UUID?
    var selectedAnnotationIDs: Set<UUID> = []
    let undoManager = UndoRedoManager()
    /// Installed by the canvas view so exporters can commit an in-progress
    /// inline text edit before rendering.
    @ObservationIgnored var pendingEditCommitHandler: (() -> Void)?
    @ObservationIgnored var commitInspectorField: (() -> Void)?
    /// Backing scale of the display the capture came from (2 on Retina).
    /// Exports carry it so an annotated capture keeps the point size of the
    /// original instead of pasting or opening at twice the size.
    let sourceScale: CGFloat
    /// The file this image was opened from. Saving asks before replacing it.
    let sourceURL: URL?
    private let sourceFile: CaptureFileVersion?
    /// Content at the last save or copy, initially the unedited capture.
    private(set) var savedRevision = 0
    private var exportedPreview: (revision: Int, rect: CGRect)?
    /// File this document was last saved to, which the next Save overwrites;
    /// nil until the first save.
    private(set) var lastSavedURL: URL?
    private var savedFile: CaptureFileVersion?

    var imageWidth: Int { baseImage.width }
    var imageHeight: Int { baseImage.height }

    /// True when closing the editor now would lose edits.
    var hasUnsavedChanges: Bool {
        let current = undoManager.contentRevision
        guard current != savedRevision else { return false }
        if let exportedPreview, exportedPreview.revision == current,
           exportedPreview.rect == activeCropPixelRect() { return false }
        return true
    }

    init(image: CGImage, scale: CGFloat = 1, source: URL? = nil) {
        self.sourceURL = source
        self.sourceFile = source.flatMap(Self.version)
        self.baseImage = image
        self.isOCRProcessing = false
        self.sourceScale = scale.isFinite ? max(scale, 1) : 1
    }

    func markSaved(to url: URL) {
        lastSavedURL = url
        savedFile = Self.version(of: url)
        markSaved()
    }

    /// Whether the last saved file is still the one this document wrote.
    var ownsSavedFile: Bool {
        guard let lastSavedURL, let savedFile else { return false }
        return Self.version(of: lastSavedURL) == savedFile
    }

    /// Whether this is the opened file, also after a move.
    func isOriginal(_ url: URL) -> Bool {
        guard let sourceURL, let file = Self.version(of: url) else { return false }
        return file == sourceFile || file == Self.version(of: sourceURL)
    }

    private static func version(of url: URL) -> CaptureFileVersion? {
        CaptureFileVersion(url.resolvingSymlinksInPath())
    }

    /// Records the current document as exported, clearing `hasUnsavedChanges`
    /// until the next edit, undo or redo.
    func markSaved() {
        // A subsequent adjustment must not merge away the exported revision.
        undoManager.endCoalescing()
        // The user can still cancel a preview. Exporting just that region
        // must never mark edits outside the crop as saved.
        if let crop = activeCropPixelRect(),
           crop != CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight) {
            exportedPreview = (undoManager.contentRevision, crop)
        } else {
            exportedPreview = nil
            savedRevision = undoManager.contentRevision
        }
    }

    /// Commits any in-progress edit (e.g. inline text) so the model matches
    /// what the user sees. Call before exporting.
    func commitPendingEdits() {
        pendingEditCommitHandler?()
        commitInspectorField?()
    }

    func addAnnotation(_ annotation: any Annotation) {
        annotations.append(annotation)
        undoManager.recordAdd(annotation: annotation, state: self)
    }

    /// One gesture can create several annotations, such as a set of masks.
    func addAnnotations(_ items: [any Annotation]) {
        guard !items.isEmpty else { return }
        annotations.append(contentsOf: items)
        undoManager.recordAdditions(items)
    }

    func togglePresentation() {
        var updated = presentation
        updated.enabled.toggle()
        setPresentation(updated)
    }

    func setPresentation(_ updated: PresentationFrame, coalescingKey: String? = nil) {
        guard presentation != updated else { return }
        let previous = presentation
        presentation = updated
        undoManager.recordPresentation(old: previous, new: updated, coalescingKey: coalescingKey)
    }

    func removeAnnotation(id: UUID) {
        removeAnnotations(ids: [id])
    }

    /// Removes the given annotations as a single undo step; undo restores
    /// each one at its original stacking position.
    func removeAnnotations(ids: Set<UUID>) {
        let indices = annotations.indices
            .filter { ids.contains(annotations[$0].id) }
            .sorted(by: >)
        guard !indices.isEmpty else { return }

        // Remove from the top down so each recorded index is valid at the
        // moment of removal; undo re-inserts in reverse order.
        var removals: [(annotation: any Annotation, index: Int)] = []
        for index in indices {
            removals.append((annotations.remove(at: index), index))
        }

        selectedAnnotationIDs.subtract(ids)
        if let selectedAnnotationID, ids.contains(selectedAnnotationID) {
            self.selectedAnnotationID = selectedAnnotationIDs.first
        }
        undoManager.recordRemovals(removals, state: self)
    }

    /// Replaces several annotations as one undo step. Calls sharing a
    /// `coalescingKey` in quick succession (a slider drag, a colour-panel
    /// session) collapse into a single entry.
    func replaceAnnotations(_ updatedAnnotations: [any Annotation], coalescingKey: String?) {
        var changes: [(old: any Annotation, new: any Annotation)] = []
        for updated in updatedAnnotations {
            guard let index = annotations.firstIndex(where: { $0.id == updated.id }) else { continue }
            let previous = annotations[index].duplicate()
            annotations[index] = updated
            changes.append((previous, updated.duplicate()))
        }
        undoManager.recordModifications(changes, coalescingKey: coalescingKey, state: self)
    }

    func selectedAnnotation() -> (any Annotation)? {
        guard let selectedAnnotationID else { return nil }
        return annotations.first(where: { $0.id == selectedAnnotationID })
    }

    func selectedAnnotations() -> [any Annotation] {
        let ids = effectiveSelectedAnnotationIDs()
        guard !ids.isEmpty else { return [] }
        return annotations.filter { ids.contains($0.id) }
    }

    func replaceAnnotation(_ updatedAnnotation: any Annotation, recordUndo: Bool = true) {
        guard let index = annotations.firstIndex(where: { $0.id == updatedAnnotation.id }) else { return }

        let previous = annotations[index].duplicate()
        annotations[index] = updatedAnnotation
        selectedAnnotationID = updatedAnnotation.id
        selectedAnnotationIDs.insert(updatedAnnotation.id)

        if recordUndo {
            undoManager.recordModify(
                oldAnnotation: previous,
                newAnnotation: updatedAnnotation.duplicate(),
                state: self
            )
        }
    }

    @discardableResult
    func bringAnnotationToFront(id: UUID, recordUndo: Bool = true) -> Bool {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return false }

        if index == annotations.count - 1 {
            selectedAnnotationID = id
            selectedAnnotationIDs = [id]
            return true
        }

        let oldSnapshot = recordUndo ? makeSnapshot() : nil

        let annotation = annotations.remove(at: index)
        let maxZOrder = annotations.map(\.zOrder).max() ?? 0
        annotation.zOrder = max(maxZOrder + 1, annotation.zOrder + 1)
        annotations.append(annotation)
        selectedAnnotationID = id
        selectedAnnotationIDs = [id]

        if recordUndo, let oldSnapshot {
            let newSnapshot = makeSnapshot()
            undoManager.recordSnapshot(oldState: oldSnapshot, newState: newSnapshot, state: self)
        }

        return true
    }

    /// Snapshots capture document state only. The crop rectangle is transient
    /// crop-tool UI state; keeping it in history would let undo restore an
    /// invisible crop that still clips every export.
    func makeSnapshot() -> Snapshot {
        let documentAnnotations = annotations.filter { !($0 is CropAnnotation) }
        let documentIDs = Set(documentAnnotations.map(\.id))
        let selectedID = selectedAnnotationID.flatMap { documentIDs.contains($0) ? $0 : nil }
        return Snapshot(
            baseImage: baseImage,
            annotations: documentAnnotations.map { $0.duplicate() },
            selectedAnnotationID: selectedID,
            selectedAnnotationIDs: selectedAnnotationIDs.intersection(documentIDs)
        )
    }

    func restore(from snapshot: Snapshot) {
        // Keep the live crop-tool rectangle (if any); it isn't part of history.
        var liveCrops = annotations.filter { $0 is CropAnnotation }
        if snapshot.baseImage.width != baseImage.width || snapshot.baseImage.height != baseImage.height {
            // The live crop rect is in the current image's coordinates; when
            // the image changes size, start over at the restored image's full
            // bounds, as entering the crop tool fresh would.
            let restoredBounds = CGRect(x: 0, y: 0, width: snapshot.baseImage.width, height: snapshot.baseImage.height)
            liveCrops = liveCrops.map { crop in
                let reset = CropAnnotation(id: crop.id, rect: restoredBounds)
                reset.zOrder = crop.zOrder
                reset.isVisible = crop.isVisible
                return reset
            }
        }
        baseImage = snapshot.baseImage
        annotations = snapshot.annotations.map { $0.duplicate() } + liveCrops
        selectedAnnotationID = snapshot.selectedAnnotationID
        selectedAnnotationIDs = snapshot.selectedAnnotationIDs
    }

    /// The active crop rectangle snapped to whole pixels and clamped to the
    /// image, or nil when there is no usable crop. Snapping avoids
    /// resampling (softening) the whole image on a fractional offset.
    func activeCropPixelRect() -> CGRect? {
        guard let crop = annotations.last(where: { $0 is CropAnnotation }) as? CropAnnotation else { return nil }
        let rect = crop.rect
        return Self.pixelAlignedCropRect(rect, imageWidth: baseImage.width, imageHeight: baseImage.height)
    }

    static func pixelAlignedCropRect(_ rect: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect? {
        let standardized = rect.standardized
        guard standardized.minX.isFinite, standardized.minY.isFinite,
              standardized.maxX.isFinite, standardized.maxY.isFinite else { return nil }
        let minX = min(max(standardized.minX.rounded(), 0), CGFloat(imageWidth))
        let minY = min(max(standardized.minY.rounded(), 0), CGFloat(imageHeight))
        let maxX = min(max(standardized.maxX.rounded(), 0), CGFloat(imageWidth))
        let maxY = min(max(standardized.maxY.rounded(), 0), CGFloat(imageHeight))
        let aligned = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard aligned.width > 1, aligned.height > 1 else { return nil }
        return aligned
    }

    @discardableResult
    func applyActiveCrop() -> Bool {
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        guard let cropRect = activeCropPixelRect() else {
            return false
        }
        if cropRect == imageBounds {
            // Accepting the default crop changes only the tool state.
            annotations.removeAll { $0 is CropAnnotation }
            selectedAnnotationID = nil
            selectedAnnotationIDs = []
            return true
        }
        guard let croppedBaseImage = croppedImage(in: cropRect) else { return false }
        let oldSnapshot = makeSnapshot()

        let translation = CGPoint(x: -cropRect.minX, y: -cropRect.minY)
        var translatedAnnotations: [any Annotation] = []

        for annotation in annotations where !(annotation is CropAnnotation) {
            guard let translated = AnnotationGeometry.translated(annotation, by: translation) else { continue }
            translated.zOrder = annotation.zOrder
            translated.isVisible = annotation.isVisible

            if let blur = translated as? BlurAnnotation {
                let updated = BlurAnnotation(
                    id: blur.id,
                    rect: blur.rect,
                    intensity: blur.intensity,
                    sourceImage: croppedBaseImage
                )
                updated.zOrder = blur.zOrder
                updated.isVisible = blur.isVisible
                translatedAnnotations.append(updated)
                continue
            }

            if let pixelate = translated as? PixelateAnnotation {
                let updated = PixelateAnnotation(
                    id: pixelate.id,
                    rect: pixelate.rect,
                    blockSize: pixelate.blockSize,
                    sourceImage: croppedBaseImage
                )
                updated.zOrder = pixelate.zOrder
                updated.isVisible = pixelate.isVisible
                translatedAnnotations.append(updated)
                continue
            }

            translatedAnnotations.append(translated)
        }

        baseImage = croppedBaseImage
        annotations = translatedAnnotations
        selectedAnnotationID = nil
        selectedAnnotationIDs = []
        let newSnapshot = makeSnapshot()
        undoManager.recordSnapshot(oldState: oldSnapshot, newState: newSnapshot, state: self)
        return true
    }

    private func effectiveSelectedAnnotationIDs() -> Set<UUID> {
        if selectedAnnotationIDs.isEmpty, let selectedAnnotationID {
            return [selectedAnnotationID]
        }
        return selectedAnnotationIDs
    }

    private func croppedImage(in rect: CGRect) -> CGImage? {
        // Annotation coordinates are bottom-up. CGImage crops from the top.
        baseImage.cropping(to: CGRect(x: rect.minX, y: CGFloat(baseImage.height) - rect.maxY,
                                      width: rect.width, height: rect.height))
    }

    func renderFinalImage() -> CGImage? {
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let exportRect = activeCropPixelRect() ?? imageBounds

        if !presentation.enabled && !annotations.contains(where: { $0.isVisible && !($0 is CropAnnotation) }) {
            // The input is already a finished, immutable bitmap. Avoid a
            // full-resolution redraw for an untouched capture or a crop alone.
            if exportRect == imageBounds { return baseImage }
            return croppedImage(in: exportRect)
        }

        let padding = presentation.padding
        let outputWidth = Int(exportRect.width + 2 * padding)
        let outputHeight = Int(exportRect.height + 2 * padding)

        guard let context = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: ImageUtils.outputColorSpace(for: [baseImage]),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Frame the cropped region in the same pass as the capture, so no
        // second full-resolution buffer or resampling is needed.
        context.saveGState()
        context.translateBy(x: padding - exportRect.minX, y: padding - exportRect.minY)
        presentation.drawBackground(in: context, imageRect: exportRect)
        presentation.clip(in: context, imageRect: exportRect)
        context.draw(baseImage, in: imageBounds)

        // Crop is applied as final output bounds, not rendered as overlay pixels.
        SpotlightAnnotation.render(renderOrder.filter { $0.isVisible && !($0 is CropAnnotation) }, in: context)
        context.restoreGState()

        return context.makeImage()
    }
}
