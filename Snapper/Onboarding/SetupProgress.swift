import AppKit

/// Where someone is in setup, what their Mac allows so far and what they captured.
@Observable
final class SetupProgress {
    enum Step: Int, CaseIterable {
        case permissions = 1, shortcuts, tryIt
    }

    enum Permission {
        case screenRecording, accessibility
    }

    static let stepKey = "setupStep"

    /// Kept across launches, because macOS can restart Snapper when it grants
    /// Screen Recording.
    var step: Step {
        didSet { defaults.set(step.rawValue, forKey: Self.stepKey) }
    }
    var accessibilityGranted = false
    var screenCaptureGranted = false {
        didSet {
            // An earlier capture no longer shows that everything works.
            if !screenCaptureGranted, capture != nil { capture = nil }
        }
    }
    /// macOS can keep telling a running app "no" after someone said yes, so
    /// from here on offer to reopen Snapper.
    var askedForScreenRecording = false
    var capture: CGImage?

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        step = Step(rawValue: defaults.integer(forKey: Self.stepKey)) ?? .permissions
    }

    /// The one thing to fix before a capture can work. Accessibility only
    /// matters to someone who has a shortcut to press.
    func missingPermission(hasShortcut: Bool) -> Permission? {
        if !screenCaptureGranted { return .screenRecording }
        return hasShortcut && !accessibilityGranted ? .accessibility : nil
    }

    func refreshPermissions() {
        accessibilityGranted = PermissionChecker.isAccessibilityGranted()
        screenCaptureGranted = PermissionChecker.isScreenCaptureGranted()
    }

    func finish() {
        defaults.removeObject(forKey: Self.stepKey)
    }
}
