import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@Observable
final class AppState {
    private let defaults: UserDefaults
    private var pendingDefaults: [String: Any] = [:]
    private var flushWorkItem: DispatchWorkItem?

    var isFirstRun: Bool {
        didSet { enqueueDefault(!isFirstRun, forKey: Constants.Keys.hasLaunchedBefore) }
    }

    var isCapturing = false

    var menuBarVisible: Bool {
        didSet { enqueueDefault(menuBarVisible, forKey: Constants.Keys.menuBarVisible) }
    }

    var launchAtLogin: Bool {
        didSet { enqueueDefault(launchAtLogin, forKey: Constants.Keys.launchAtLogin) }
    }

    var captureSound: Bool {
        didSet { enqueueDefault(captureSound, forKey: Constants.Keys.captureSound) }
    }

    var captureSoundName: CaptureSound {
        didSet { enqueueDefault(captureSoundName.rawValue, forKey: Constants.Keys.captureSoundName) }
    }

    var copyToClipboard: Bool {
        didSet { enqueueDefault(copyToClipboard, forKey: Constants.Keys.copyToClipboard) }
    }

    var saveToFile: Bool {
        didSet { enqueueDefault(saveToFile, forKey: Constants.Keys.saveToFile) }
    }

    var saveDirectory: URL {
        didSet { enqueueDefault(saveDirectory.path, forKey: Constants.Keys.saveDirectory) }
    }

    var imageFormat: ImageFormat {
        didSet { enqueueDefault(imageFormat.rawValue, forKey: Constants.Keys.imageFormat) }
    }

    var jpegQuality: Double {
        didSet { enqueueDefault(jpegQuality, forKey: Constants.Keys.jpegQuality) }
    }

    var filenamePattern: String {
        didSet { enqueueDefault(filenamePattern, forKey: Constants.Keys.filenamePattern) }
    }

    var showMagnifier: Bool {
        didSet { enqueueDefault(showMagnifier, forKey: Constants.Keys.showMagnifier) }
    }

    var freezeScreen: Bool {
        didSet { enqueueDefault(freezeScreen, forKey: Constants.Keys.freezeScreen) }
    }

    var retina2x: Bool {
        didSet { enqueueDefault(retina2x, forKey: Constants.Keys.retina2x) }
    }

    var windowCaptureIncludeShadow: Bool {
        didSet { enqueueDefault(windowCaptureIncludeShadow, forKey: Constants.Keys.windowCaptureIncludeShadow) }
    }

    /// Whether a full screen capture shows every display in one picture, or
    /// only the one the mouse is on.
    var captureAllDisplays: Bool {
        didSet { enqueueDefault(captureAllDisplays, forKey: Constants.Keys.captureAllDisplays) }
    }

    var includeCursor: Bool {
        didSet { enqueueDefault(includeCursor, forKey: Constants.Keys.includeCursor) }
    }

    var overlayCorner: OverlayCorner {
        didSet {
            enqueueDefault(overlayCorner.rawValue, forKey: Constants.Keys.overlayCorner)
            NotificationCenter.default.post(name: .overlayCornerChanged, object: nil)
        }
    }

    /// How long a thumbnail stays when nobody touches it; 0 is until dismissed.
    var thumbnailAutoCloseSeconds: Int {
        didSet {
            enqueueDefault(thumbnailAutoCloseSeconds, forKey: Constants.Keys.thumbnailAutoCloseSeconds)
            NotificationCenter.default.post(name: .thumbnailAutoCloseChanged, object: nil)
        }
    }

    var historyRetentionDays: Int {
        didSet { enqueueDefault(historyRetentionDays, forKey: Constants.Keys.historyRetentionDays) }
    }

    /// Opacity given to newly pinned screenshots; existing pins keep whatever
    /// opacity the user set on them.
    var defaultPinnedOpacity: Double {
        didSet { enqueueDefault(defaultPinnedOpacity, forKey: Constants.Keys.defaultPinnedOpacity) }
    }

    var hotkeyBindings: [HotkeyAction: HotkeyBinding] {
        didSet {
            if let data = try? JSONEncoder().encode(hotkeyBindings) {
                enqueueDefault(data, forKey: Constants.Keys.hotkeyBindings)
            }
            NotificationCenter.default.post(name: .hotkeyBindingsChanged, object: nil)
        }
    }

    init(defaults: UserDefaults = .standard, historyDirectory: URL = Constants.App.historyDirectory) {
        self.defaults = defaults

        self.isFirstRun = !defaults.bool(forKey: Constants.Keys.hasLaunchedBefore)
        self.menuBarVisible = defaults.object(forKey: Constants.Keys.menuBarVisible) as? Bool ?? true
        self.launchAtLogin = defaults.bool(forKey: Constants.Keys.launchAtLogin)
        self.captureSound = defaults.object(forKey: Constants.Keys.captureSound) as? Bool ?? false
        if let raw = defaults.string(forKey: Constants.Keys.captureSoundName),
           let sound = CaptureSound(rawValue: raw) {
            self.captureSoundName = sound
        } else {
            self.captureSoundName = .glass
        }
        self.copyToClipboard = defaults.object(forKey: Constants.Keys.copyToClipboard) as? Bool ?? true
        self.saveToFile = defaults.object(forKey: Constants.Keys.saveToFile) as? Bool ?? true

        if let path = defaults.string(forKey: Constants.Keys.saveDirectory) {
            self.saveDirectory = URL(fileURLWithPath: path)
        } else {
            self.saveDirectory = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
        }

        if let raw = defaults.string(forKey: Constants.Keys.imageFormat),
           let format = ImageFormat(rawValue: raw) {
            self.imageFormat = format
        } else {
            self.imageFormat = .png
        }

        self.jpegQuality = defaults.object(forKey: Constants.Keys.jpegQuality) as? Double ?? 0.9
        self.filenamePattern = defaults.string(forKey: Constants.Keys.filenamePattern) ?? Constants.Defaults.filenamePattern
        self.showMagnifier = defaults.object(forKey: Constants.Keys.showMagnifier) as? Bool ?? false
        self.freezeScreen = defaults.object(forKey: Constants.Keys.freezeScreen) as? Bool ?? true
        self.retina2x = defaults.object(forKey: Constants.Keys.retina2x) as? Bool ?? true
        self.windowCaptureIncludeShadow = defaults.object(forKey: Constants.Keys.windowCaptureIncludeShadow) as? Bool ?? true

        if let captureAllDisplays = defaults.object(forKey: Constants.Keys.captureAllDisplays) as? Bool {
            self.captureAllDisplays = captureAllDisplays
        } else {
            // An update must not leave displays out of the captures of people
            // who are used to having them all: what is missing can't be added
            // later. They may never have finished setup, but every launch made
            // a History store. Stored now, before this one makes its own.
            let usedBefore = Constants.Keys.olderSettings.contains { defaults.object(forKey: $0) != nil }
                || ((try? FileManager.default.contentsOfDirectory(atPath: historyDirectory.path)) ?? [])
                    .contains { $0.hasPrefix("History.store") }
            self.captureAllDisplays = usedBefore
            defaults.set(usedBefore, forKey: Constants.Keys.captureAllDisplays)
        }
        self.includeCursor = defaults.bool(forKey: Constants.Keys.includeCursor)

        if let raw = defaults.string(forKey: Constants.Keys.overlayCorner),
           let corner = OverlayCorner(rawValue: raw) {
            self.overlayCorner = corner
        } else {
            self.overlayCorner = .bottomRight
        }

        self.thumbnailAutoCloseSeconds = max(0, defaults.integer(forKey: Constants.Keys.thumbnailAutoCloseSeconds))
        self.historyRetentionDays = defaults.object(forKey: Constants.Keys.historyRetentionDays) as? Int ?? 30
        self.defaultPinnedOpacity = defaults.object(forKey: Constants.Keys.defaultPinnedOpacity) as? Double ?? 1.0

        if let data = defaults.data(forKey: Constants.Keys.hotkeyBindings),
           let stored = try? JSONDecoder().decode([HotkeyAction: HotkeyBinding].self, from: data) {
            self.hotkeyBindings = stored
        } else {
            self.hotkeyBindings = HotkeyBinding.defaultBindings
        }
    }

    private func enqueueDefault(_ value: Any, forKey key: String) {
        pendingDefaults[key] = value
        flushWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushDefaults()
        }
        flushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    func flushDefaults() {
        flushWorkItem?.cancel()
        flushWorkItem = nil
        guard !pendingDefaults.isEmpty else { return }
        for (key, value) in pendingDefaults {
            defaults.set(value, forKey: key)
        }
        pendingDefaults.removeAll()
    }
}

enum ImageFormat: String, CaseIterable {
    case png = "png"
    case jpeg = "jpeg"
    case tiff = "tiff"
    case heic = "heic"

    /// PNG for anything that isn't one of these.
    init(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        case "heic": self = .heic
        default: self = .png
        }
    }

    var displayName: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .tiff: return "TIFF"
        case .heic: return "HEIC"
        }
    }

    /// Whether the quality setting applies. JPEG and HEIC share one.
    var hasQuality: Bool { self == .jpeg || self == .heic }

    var contentType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .tiff: return .tiff
        case .heic: return .heic
        }
    }

    var fileExtension: String { rawValue }
}

enum CaptureSound: String, CaseIterable {
    case cameraShot
    case glass
    case tink
    case pop
    case funk
    case hero
    case submarine

    var displayName: String {
        switch self {
        case .cameraShot: return "Camera Shot"
        case .glass: return "Glass"
        case .tink: return "Tink"
        case .pop: return "Pop"
        case .funk: return "Funk"
        case .hero: return "Hero"
        case .submarine: return "Submarine"
        }
    }

    /// Named system sound, or nil when the sound only exists as a file (see
    /// `fileCandidates`).
    var nsSoundName: NSSound.Name? {
        switch self {
        case .cameraShot: return nil
        case .glass: return NSSound.Name("Glass")
        case .tink: return NSSound.Name("Tink")
        case .pop: return NSSound.Name("Pop")
        case .funk: return NSSound.Name("Funk")
        case .hero: return NSSound.Name("Hero")
        case .submarine: return NSSound.Name("Submarine")
        }
    }

    /// Sound files to try before `nsSoundName`, in order. The screenshot
    /// shutter is not in any sound library that `NSSound(named:)` searches, so
    /// it has to be loaded from where the system keeps it, under whichever of
    /// its file names this macOS release uses.
    var fileCandidates: [String] {
        switch self {
        case .cameraShot:
            let directory = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system"
            return ["\(directory)/Screen Capture.aif", "\(directory)/Grab.aif"]
        case .glass, .tink, .pop, .funk, .hero, .submarine:
            return []
        }
    }
}

enum OverlayCorner: String, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    var displayName: String {
        switch self {
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        }
    }
}
