import AppKit

/// Moves the keyboard to the newest thumbnail. Thumbnails never take it by
/// themselves, so this is the way there without a mouse. Only there while a
/// thumbnail is.
final class GoToThumbnailMenuItem: NSMenuItem {
    private var observer: NSObjectProtocol?

    init() {
        super.init(title: "Go to Thumbnail", action: #selector(goToThumbnail), keyEquivalent: "")
        target = self
        observer = NotificationCenter.default.addObserver(
            forName: .thumbnailsShownOrHidden, object: nil, queue: .main
        ) { [weak self] _ in self?.refresh() }
        refresh()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) not supported") }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    private func refresh() {
        isHidden = !QuickAccessManager.isShowingThumbnails
    }

    @objc private func goToThumbnail() {
        NotificationCenter.default.post(name: .goToThumbnail, object: nil)
    }
}

extension Notification.Name {
    static let goToThumbnail = Notification.Name("goToThumbnail")
    static let thumbnailsShownOrHidden = Notification.Name("thumbnailsShownOrHidden")
}
