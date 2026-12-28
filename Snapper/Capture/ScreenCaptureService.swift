import AppKit
import ScreenCaptureKit

/// All rects and points passed to this service are CG top-left global
/// coordinates (the native space of ScreenCaptureKit's `SCDisplay.frame`,
/// `SCWindow.frame`, and `SCStreamConfiguration.sourceRect`). Callers holding
/// AppKit screen rects must convert via `CoordinateSpace.appKitToCG` first.
final class ScreenCaptureService {
    struct MultiDisplayCapture {
        let image: CGImage
        let sourceRect: CGRect
        let scale: CGFloat
    }

    struct DisplayCapture {
        let frame: CGRect
        let scale: CGFloat
        let image: CGImage
    }

    struct RectCaptureContext {
        let displayFrame: CGRect
        let displayScale: CGFloat
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
    }

    /// One display's contents at its native pixel density.
    struct DisplaySnapshot {
        let displayID: CGDirectDisplayID
        let image: CGImage
    }

    /// Snapper's own floating UI (Quick Access overlay, pins, HUDs, the timer
    /// countdown, selection overlays) sits above the normal window level and
    /// must never end up in a screenshot. Its regular windows (editor,
    /// settings, history) are layer 0 and stay capturable like any other app's.
    static func isOwnOverlayWindow(ownerPID: pid_t?, layer: Int, ownPID: pid_t) -> Bool {
        ownerPID == ownPID && layer > 0
    }

    private func ownOverlayWindows(in content: SCShareableContent) -> [SCWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.filter {
            Self.isOwnOverlayWindow(
                ownerPID: $0.owningApplication?.processID,
                layer: $0.windowLayer,
                ownPID: ownPID
            )
        }
    }

    /// Always fetched fresh: the window list decides which overlays get
    /// excluded, and a stale one would miss a panel that appeared since.
    private func fetchShareableContent() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// Captures every display separately at its native scale, e.g. as the
    /// frozen backdrop for area selection.
    func captureDisplaySnapshots(showsCursor: Bool = false) async throws -> [DisplaySnapshot] {
        try ensureScreenCapturePermission()
        let content = try await fetchShareableContent()
        guard !content.displays.isEmpty else {
            throw CaptureError.noDisplay
        }

        let excludedWindows = ownOverlayWindows(in: content)
        var snapshots: [DisplaySnapshot] = []
        snapshots.reserveCapacity(content.displays.count)

        for display in content.displays {
            let scale = displayScaleFactor(for: display)
            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            let config = SCStreamConfiguration()
            config.width = max(1, Int(CGFloat(display.width) * scale))
            config.height = max(1, Int(CGFloat(display.height) * scale))
            config.showsCursor = showsCursor
            config.captureResolution = .best

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
            snapshots.append(DisplaySnapshot(displayID: display.displayID, image: image))
        }

        return snapshots
    }

    /// Captures the display `point` is on, or all of them in one picture
    /// without a point.
    func captureFullscreen(
        at point: CGPoint?,
        retinaScale: Bool = true,
        showsCursor: Bool = false
    ) async throws -> MultiDisplayCapture {
        try ensureScreenCapturePermission()
        let content = try await fetchShareableContent()
        var displays = content.displays
        if let point, let index = Self.displayIndex(at: point, in: displays.map(displayRect)) {
            displays = [displays[index]]
        }
        return try await captureDisplays(displays, in: content, retinaScale: retinaScale, showsCursor: showsCursor)
    }

    /// The display `point` is on, or the nearest one: at the very edge the
    /// mouse can be reported just outside of them all.
    static func displayIndex(at point: CGPoint, in frames: [CGRect]) -> Int? {
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
        }
        return frames.firstIndex { $0.contains(point) }
            ?? frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }

    struct WindowCapture {
        let image: CGImage
        /// Pixels per point of `image`.
        let scale: CGFloat
    }

    func captureWindow(
        _ window: SCWindow,
        retinaScale: Bool = true,
        includeShadow: Bool = true,
        showsCursor: Bool = false
    ) async throws -> WindowCapture {
        try ensureScreenCapturePermission()
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let filterScale = CGFloat(filter.pointPixelScale)
        let nativeScale: CGFloat
        if filterScale > 0 {
            nativeScale = filterScale
        } else {
            let content = try await fetchShareableContent()
            nativeScale = displayScale(for: window.frame, in: content)
        }

        let scale = retinaScale ? nativeScale : 1.0
        if includeShadow || showsCursor, let image = try await captureWithRoom(
            filter, frame: window.frame, nativeScale: nativeScale, scale: scale, shadow: includeShadow, showsCursor: showsCursor
        ) {
            return WindowCapture(image: image, scale: scale)
        }
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: Self.windowConfiguration(size: window.frame.size, scale: scale, shadow: false)
        )
        return WindowCapture(image: image, scale: scale)
    }

    private static func windowConfiguration(size: CGSize, scale: CGFloat, shadow: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.showsCursor = false
        config.captureResolution = .best
        config.shouldBeOpaque = false
        config.ignoreShadowsSingleWindow = !shadow
        // Keeps the part of a shadow that is past the edge of the screen.
        config.ignoreGlobalClipSingleWindow = true
        return config
    }

    /// The window with its shadow, the cursor or both, cut out of a picture
    /// with room around them. Asked for exactly their size, macOS 15 often
    /// redraws the picture a little blurred, even if nothing has changed.
    ///
    /// ScreenCaptureKit doesn't say how large a shadow is (`contentRect` leaves
    /// it out), so compare the window with and without it. Now and then macOS
    /// enlarges a picture, or the window changes in between. Try again then.
    private func captureWithRoom(
        _ filter: SCContentFilter, frame: CGRect, nativeScale: CGFloat, scale: CGFloat, shadow: Bool, showsCursor: Bool
    ) async throws -> CGImage? {
        func capture(room: CGFloat, spread: CGFloat = 0, shadow: Bool, cursor: Bool = false) async throws -> CGImage {
            let extra = 2 * (room + spread)
            let config = Self.windowConfiguration(
                size: CGSize(width: frame.width + extra, height: frame.height + extra), scale: nativeScale, shadow: shadow
            )
            config.showsCursor = cursor
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }

        func cut(from picture: CGImage, at origin: CGPoint = .zero, spread: CGFloat) -> CGImage? {
            let size = CGSize(width: frame.width + 2 * spread, height: frame.height + 2 * spread)
            func pixels(_ scale: CGFloat) -> CGSize {
                CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
            }
            return Self.cut(CGRect(origin: origin, size: pixels(nativeScale)), from: picture, size: pixels(scale))
        }

        // The largest cursor reaches less far. One that stays inside doesn't
        // change the outline, so it can be in the picture from the start.
        let pointer = CGEvent(source: nil)?.location ?? CGPoint(x: frame.maxX, y: frame.maxY)
        let cursorStaysInside = frame.insetBy(dx: 100, dy: 100).contains(pointer)
        var cursorTries = 6
        var best: (image: CGImage, shrinkage: CGFloat)?
        func keep(_ image: CGImage?, _ shrinkage: CGFloat) {
            if let image, shrinkage < best?.shrinkage ?? .infinity { best = (image, shrinkage) }
        }

        // The last time with more room, for a huge shadow.
        for room in [100, 100, 100, 300] as [CGFloat] {
            let plain = try await capture(room: 0, shadow: false)
            guard let window = Self.bounds(of: plain) else { break }
            // Without a shadow, the size is known, and the cursor comes later.
            let picture = shadow || cursorStaysInside
                ? try await capture(room: room, shadow: shadow, cursor: showsCursor && cursorStaysInside) : plain
            guard let whole = Self.bounds(of: picture),
                  let pixels = Self.shadowSpread(window: window, withShadow: whole, room: room * nativeScale) else { continue }
            let spread = (pixels / nativeScale).rounded()
            // How far down the window is depends on its shadow.
            let down = whole.solid.isNull ? 0 : whole.solid.minY - window.solid.minY
            let shrinkage = Self.shrinkage(of: window.solid.offsetBy(dx: spread * nativeScale, dy: down), in: whole.solid)
            guard showsCursor, !cursorStaysInside else {
                if shrinkage == 0, let image = cut(from: picture, spread: spread) { return image }
                keep(cut(from: picture, spread: spread), shrinkage)
                continue
            }

            // A cursor that reaches past the window counts as part of it.
            while cursorTries > 0 {
                cursorTries -= 1
                let picture = try await capture(room: 100, spread: spread, shadow: shadow, cursor: true)
                guard let withCursor = Self.bounds(of: picture), let origin = Self.windowOrigin(
                    visible: whole.visible, withCursor: withCursor.visible, room: 200 * nativeScale,
                    cursorIsLeft: pointer.x < frame.midX, cursorIsAbove: pointer.y < frame.midY
                ) else { continue }
                let shrinkage = max(
                    shrinkage, Self.shrinkage(of: whole.solid.offsetBy(dx: origin.x, dy: origin.y), in: withCursor.solid)
                )
                if shrinkage == 0, let image = cut(from: picture, at: origin, spread: spread) { return image }
                keep(cut(from: picture, at: origin, spread: spread), shrinkage)
                break
            }
            // Without the cursor is better than nothing.
            keep(cut(from: picture, spread: spread), 1000 + shrinkage)
            if cursorTries == 0 { break }
        }
        return best?.image
    }

    /// How far, in pixels, the solid part of a window falls short of where it
    /// should reach. A picture that macOS redrew or one of another moment does
    /// at some side. Reaching further is fine: a cursor or a shadow under
    /// nearly solid pixels does that. A window without solid pixels passes.
    static func shrinkage(of expected: CGRect, in found: CGRect) -> CGFloat {
        guard !expected.isNull else { return 0 }
        guard !found.isNull else { return .infinity }
        return max(
            0, found.minX - expected.minX, expected.maxX - found.maxX, found.minY - expected.minY, expected.maxY - found.maxY
        )
    }

    /// Where the window starts in a picture with room for the cursor, in
    /// pixels. A cursor that reaches past the left or top moves the window by
    /// that much, which shows at the far side. One that reaches past the right
    /// or bottom moves nothing. `nil` if macOS enlarged the picture.
    static func windowOrigin(
        visible: CGRect, withCursor whole: CGRect, room: CGFloat, cursorIsLeft: Bool, cursorIsAbove: Bool
    ) -> CGPoint? {
        let right = whole.maxX - visible.maxX, down = whole.maxY - visible.maxY
        guard max(right, down) < room * 0.75 else { return nil }
        return CGPoint(x: cursorIsLeft ? max(0, right) : 0, y: cursorIsAbove ? max(0, down) : 0)
    }

    /// Copies a part, counting down from the top, without keeping the rest.
    private static func cut(_ part: CGRect, from image: CGImage, size: CGSize) -> CGImage? {
        guard let cropped = image.cropping(to: part), let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: ImageUtils.outputColorSpace(for: [image]), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// macOS leaves as much room for the shadow on the left as on the right,
    /// and puts the picture at the top left. So the solid part of the window
    /// moves by the spread. If it has none, or a shadow below made more of it
    /// solid, the middle of what is visible does, give or take a half: the
    /// faintest pixels can be missing on one side.
    /// All in pixels; `nil` if the picture fills its room, so its scale is off.
    static func shadowSpread(window: Bounds, withShadow whole: Bounds, room: CGFloat) -> CGFloat? {
        let across = whole.visible.midX - window.visible.midX, down = whole.visible.midY - window.visible.midY
        guard min(across, down) >= 0, max(across, down) < room - 2 else { return nil }
        guard !window.solid.isNull, whole.solid.size == window.solid.size else { return min(across, down) }
        return whole.solid.minX - window.solid.minX
    }

    struct Bounds {
        /// The part that isn't fully transparent.
        var visible: CGRect
        /// The part that is fully solid; null without any.
        var solid = CGRect.null
    }

    /// In pixels counting down from the top.
    static func bounds(of image: CGImage) -> Bounds? {
        let width = image.width, height = image.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let alpha = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        // From each side inwards, so an ordinary window takes a few lines.
        func part(atLeast least: UInt8) -> CGRect? {
            func rowHasSome(_ y: Int) -> Bool { (0..<width).contains { alpha[y * width + $0] >= least } }
            guard let top = (0..<height).first(where: rowHasSome),
                  let bottom = (0..<height).last(where: rowHasSome) else { return nil }
            func columnHasSome(_ x: Int) -> Bool { (top...bottom).contains { alpha[$0 * width + x] >= least } }
            guard let left = (0..<width).first(where: columnHasSome),
                  let right = (0..<width).last(where: columnHasSome) else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }
        return part(atLeast: 1).map { Bounds(visible: $0, solid: part(atLeast: 255) ?? .null) }
    }

    func captureRect(_ rect: CGRect, retinaScale: Bool = true, showsCursor: Bool = false) async throws -> CGImage {
        try ensureScreenCapturePermission()
        let content = try await fetchShareableContent()
        let intersectingDisplays = content.displays.filter {
            !displayRect($0).intersection(rect).isEmpty
        }

        if intersectingDisplays.count > 1 {
            return try await captureDisplays(
                intersectingDisplays, in: content, retinaScale: retinaScale, showsCursor: showsCursor, selection: rect
            ).image
        }

        let context = try await prepareRectCapture(for: rect, content: content, retinaScale: retinaScale)
        context.configuration.showsCursor = showsCursor
        return try await captureRect(rect, using: context)
    }

    func prepareRectCapture(
        for rect: CGRect,
        content: SCShareableContent? = nil,
        retinaScale: Bool = true
    ) async throws -> RectCaptureContext {
        try ensureScreenCapturePermission()
        let resolvedContent: SCShareableContent
        if let content {
            resolvedContent = content
        } else {
            resolvedContent = try await fetchShareableContent()
        }
        guard let display = resolveDisplay(for: rect, in: resolvedContent) else {
            throw CaptureError.noDisplay
        }

        let displayFrame = CGRect(
            x: CGFloat(display.frame.origin.x),
            y: CGFloat(display.frame.origin.y),
            width: CGFloat(display.frame.width),
            height: CGFloat(display.frame.height)
        )

        let scale = retinaScale ? displayScaleFactor(for: display) : 1.0
        let filter = SCContentFilter(
            display: display,
            excludingWindows: ownOverlayWindows(in: resolvedContent)
        )
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.captureResolution = .best
        config.width = max(1, Int(CGFloat(display.width) * scale))
        config.height = max(1, Int(CGFloat(display.height) * scale))

        return RectCaptureContext(
            displayFrame: displayFrame,
            displayScale: scale,
            filter: filter,
            configuration: config
        )
    }

    func captureRect(_ rect: CGRect, using context: RectCaptureContext) async throws -> CGImage {
        try ensureScreenCapturePermission()

        let fullImage = try await SCScreenshotManager.captureImage(
            contentFilter: context.filter,
            configuration: context.configuration
        )

        return try crop(rect: rect, from: fullImage, sourceRect: context.displayFrame, scale: context.displayScale)
    }

    func getShareableContent() async throws -> SCShareableContent {
        try ensureScreenCapturePermission()
        return try await fetchShareableContent()
    }

    private func ensureScreenCapturePermission() throws {
        guard PermissionChecker.isScreenCaptureGranted() else {
            throw CaptureError.permissionDenied
        }
    }

    /// The display holding most of `rect` (by intersection area), so a rect
    /// straddling two displays resolves to where the bulk of it is rather
    /// than wherever its top-left corner happens to sit. Callers that stream
    /// a single display must still clip `rect` to the returned display.
    private func resolveDisplay(for rect: CGRect, in content: SCShareableContent) -> SCDisplay? {
        var bestDisplay: SCDisplay?
        var bestArea: CGFloat = 0
        for display in content.displays {
            let overlap = displayRect(display).intersection(rect)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if bestDisplay == nil || area > bestArea {
                bestDisplay = display
                bestArea = area
            }
        }
        if let bestDisplay {
            return bestDisplay
        }
        // Degenerate (zero-size) rects: fall back to the display containing the origin.
        return content.displays.first(where: { displayRect($0).contains(rect.origin) })
            ?? content.displays.first
    }

    private func captureDisplays(
        _ displays: [SCDisplay],
        in content: SCShareableContent,
        retinaScale: Bool,
        showsCursor: Bool,
        selection: CGRect? = nil
    ) async throws -> MultiDisplayCapture {
        guard !displays.isEmpty else {
            throw CaptureError.noDisplay
        }

        let excludedWindows = ownOverlayWindows(in: content)
        var capturedDisplays: [DisplayCapture] = []
        capturedDisplays.reserveCapacity(displays.count)

        for display in displays {
            let frame = displayRect(display)
            let scale = retinaScale ? displayScaleFactor(for: display) : 1.0
            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            let config = SCStreamConfiguration()
            config.width = max(1, Int(frame.width * scale))
            config.height = max(1, Int(frame.height * scale))
            config.showsCursor = showsCursor
            config.captureResolution = .best

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
            capturedDisplays.append(DisplayCapture(frame: frame, scale: scale, image: image))
        }

        return try Self.composeDisplays(capturedDisplays, selection: selection)
    }

    /// Composes ScreenCaptureKit display images into one image whose pixel
    /// coordinates use the same top-left convention as the display frames.
    /// The bitmap context itself remains in native Quartz bottom-left space so
    /// drawing a CGImage does not mirror its contents vertically.
    static func composeDisplays(
        _ captures: [DisplayCapture],
        selection: CGRect? = nil
    ) throws -> MultiDisplayCapture {
        let capturedDisplays = selection.map { rect in
            captures.filter { !$0.frame.intersection(rect).isEmpty }
        } ?? captures
        guard !capturedDisplays.isEmpty else {
            throw CaptureError.noDisplay
        }

        // Each display's scale is already 1.0 when Retina capture is off.
        let canvasScale = max(1.0, capturedDisplays.map(\.scale).max() ?? 1.0)
        guard let composed = composeDisplays(
            capturedDisplays.map { (frame: $0.frame, image: $0.image) },
            canvasScale: canvasScale,
            selection: selection
        ) else {
            throw CaptureError.cropFailed
        }

        return MultiDisplayCapture(
            image: composed.image,
            sourceRect: composed.unionRect,
            scale: canvasScale
        )
    }

    /// Composes per-display images into one canvas laid out in CG top-left
    /// global space: the result's top-left pixel is `unionRect`'s top-left,
    /// matching what `crop()` expects. Display frames are CG global points.
    static func composeDisplays(
        _ displays: [(frame: CGRect, image: CGImage)],
        canvasScale: CGFloat,
        selection: CGRect? = nil
    ) -> (image: CGImage, unionRect: CGRect)? {
        guard !displays.isEmpty else { return nil }
        // Clip at draw time so a small cross-display selection never allocates
        // a full desktop-sized Retina canvas just to crop it again.
        let unionRect = selection ?? displays
            .map(\.frame)
            .reduce(CGRect.null) { partial, frame in
                partial.union(frame)
            }
        let canvasWidth = max(1, Int((unionRect.width * canvasScale).rounded(.up)))
        let canvasHeight = max(1, Int((unionRect.height * canvasScale).rounded(.up)))

        // A single display at the requested resolution already is the canvas.
        // Keep the original pixels and profile without allocating a second frame.
        if displays.count == 1, let display = displays.first, display.frame == unionRect,
           display.image.width == canvasWidth, display.image.height == canvasHeight {
            return (display.image, unionRect)
        }

        guard let context = CGContext(
            data: nil,
            width: canvasWidth,
            height: canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: ImageUtils.outputColorSpace(for: displays.map(\.image)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .high

        for display in displays {
            // Display frames use top-left global coordinates, while the bitmap
            // context uses bottom-left coordinates. Convert only the placement;
            // flipping the context would also mirror each captured image.
            let targetRect = CGRect(
                x: (display.frame.minX - unionRect.minX) * canvasScale,
                y: (unionRect.maxY - display.frame.maxY) * canvasScale,
                width: display.frame.width * canvasScale,
                height: display.frame.height * canvasScale
            ).integral
            context.draw(display.image, in: targetRect)
        }

        guard let image = context.makeImage() else { return nil }
        return (image, unionRect)
    }

    private func crop(rect: CGRect, from image: CGImage, sourceRect: CGRect, scale: CGFloat) throws -> CGImage {
        // Both rects are CG top-left global point-space; scale into pixel-space.
        let localRect = CGRect(
            x: (rect.minX - sourceRect.minX) * scale,
            y: (rect.minY - sourceRect.minY) * scale,
            width: rect.width * scale,
            height: rect.height * scale
        ).integral

        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let cropRect = localRect.intersection(imageBounds)
        guard cropRect.width > 0, cropRect.height > 0,
              let croppedImage = image.cropping(to: cropRect) else {
            throw CaptureError.cropFailed
        }
        return croppedImage
    }

    private func displayRect(_ display: SCDisplay) -> CGRect {
        CGRect(
            x: CGFloat(display.frame.origin.x),
            y: CGFloat(display.frame.origin.y),
            width: CGFloat(display.frame.width),
            height: CGFloat(display.frame.height)
        )
    }

    private func displayScale(for rect: CGRect, in content: SCShareableContent) -> CGFloat {
        guard let display = resolveDisplay(for: rect, in: content) else { return 1 }
        return displayScaleFactor(for: display)
    }

    private func displayScaleFactor(for display: SCDisplay) -> CGFloat {
        // Called from background tasks, so avoid NSScreen (main-thread AppKit
        // state). The current mode's backing pixel width over its point width is
        // the display's backing scale factor.
        guard let mode = CGDisplayCopyDisplayMode(display.displayID), mode.width > 0 else {
            return 2.0
        }
        return max(1, CGFloat(mode.pixelWidth) / CGFloat(mode.width))
    }
}

enum CaptureError: Error, LocalizedError {
    case noDisplay
    case noWindow
    case cropFailed
    case permissionDenied
    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No display found"
        case .noWindow: return "No window found"
        case .cropFailed: return "Failed to crop image"
        case .permissionDenied: return "Screen capture permission denied"
        }
    }
}
