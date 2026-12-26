import Foundation

/// Shows and hides desktop icons with the system's own "Show Items" settings (Desktop & Dock).
/// The desktop follows them live, and the user can always undo the change in System Settings.
enum DesktopIconsHelper {
    private static let finder = "com.apple.finder"
    private static let windowManager = "com.apple.WindowManager"
    private static let workerQueue = DispatchQueue(label: "com.snapper.desktopicons", qos: .userInitiated)

    /// The queue keeps quick repeated toggles in order, and a Finder restart off the main thread.
    static func toggle() {
        workerQueue.async {
            let current = readSettings()
            apply(current.toggled(), over: current)
        }
    }

    private static func readSettings() -> DesktopIconSettings {
        // Without this, a change just made in System Settings can be missed.
        CFPreferencesAppSynchronize(finder as CFString)
        CFPreferencesAppSynchronize(windowManager as CFString)
        return DesktopIconSettings(
            createDesktop: bool("CreateDesktop", in: finder),
            stageManager: bool("GloballyEnabled", in: windowManager),
            hiddenOnDesktop: bool("StandardHideDesktopIcons", in: windowManager),
            hiddenInStageManager: bool("HideDesktop", in: windowManager)
        )
    }

    private static func apply(_ new: DesktopIconSettings, over old: DesktopIconSettings) {
        if new.hiddenOnDesktop != old.hiddenOnDesktop {
            set(new.hiddenOnDesktop, for: "StandardHideDesktopIcons", in: windowManager)
        }
        if new.hiddenInStageManager != old.hiddenInStageManager {
            set(new.hiddenInStageManager, for: "HideDesktop", in: windowManager)
        }
        if new.createDesktop != old.createDesktop {
            set(new.createDesktop, for: "CreateDesktop", in: finder)
            // Finder reads this one only at launch. An organisation can lock it,
            // and then a restart would close windows for nothing.
            if readSettings().createDesktop { restartFinder() }
        }
        guard readSettings().iconsVisible != new.iconsVisible else { return }
        DispatchQueue.main.async {
            PasteboardHelper.showStatus("Couldn’t change desktop icons", systemImage: "exclamationmark.triangle")
        }
    }

    private static func bool(_ key: String, in domain: String) -> Bool? {
        (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? NSNumber)?.boolValue
    }

    private static func set(_ value: Bool, for key: String, in domain: String) {
        CFPreferencesSetAppValue(key as CFString, value as CFBoolean, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }

    private static func restartFinder() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Finder"]
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }
}

/// The system settings that decide whether desktop icons show. Unset ones take the system's defaults.
struct DesktopIconSettings: Equatable {
    /// Finder's older switch for the whole desktop. Snapper 2.0 turned it off to hide icons.
    var createDesktop: Bool
    var stageManager: Bool
    var hiddenOnDesktop: Bool
    var hiddenInStageManager: Bool

    init(
        createDesktop: Bool? = nil,
        stageManager: Bool? = nil,
        hiddenOnDesktop: Bool? = nil,
        hiddenInStageManager: Bool? = nil
    ) {
        self.createDesktop = createDesktop ?? true
        self.stageManager = stageManager ?? false
        self.hiddenOnDesktop = hiddenOnDesktop ?? false
        // Stage Manager hides icons unless told otherwise.
        self.hiddenInStageManager = hiddenInStageManager ?? true
    }

    var iconsVisible: Bool {
        createDesktop && !(stageManager ? hiddenInStageManager : hiddenOnDesktop)
    }

    /// Changes only the setting for the current mode, so the user's choice for the other one stays.
    func toggled() -> DesktopIconSettings {
        var new = self
        if stageManager {
            new.hiddenInStageManager = iconsVisible
        } else {
            new.hiddenOnDesktop = iconsVisible
        }
        // Never turned off again: only undoing the old way of hiding needs a Finder restart.
        new.createDesktop = true
        return new
    }
}
