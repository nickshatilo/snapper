import Foundation

/// One ask for a capture, and the one answer it gets. Main thread only.
final class CaptureRequest: @unchecked Sendable {
    enum Outcome {
        case image(CaptureResult)
        /// What was read, also when a newer clipboard item was kept instead.
        case text(String)
        case cancelled
        case failed(Error)
        /// Another capture was already under way.
        case busy
    }

    let mode: CaptureMode
    /// Counts down first.
    let seconds: Int?
    private(set) var isCancelled = false
    /// Set by whoever carries out the request, to stop doing so.
    var onCancel: (() -> Void)?
    var completion: ((Outcome) -> Void)?

    init(_ mode: CaptureMode, seconds: Int? = nil, completion: ((Outcome) -> Void)? = nil) {
        self.mode = mode
        self.seconds = seconds
        self.completion = completion
    }

    /// Only the first call counts.
    func finish(_ outcome: Outcome) {
        let completion = completion
        self.completion = nil
        onCancel = nil
        completion?(outcome)
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        let onCancel = onCancel
        finish(.cancelled)
        onCancel?()
    }
}
