import AppKit
import Carbon.HIToolbox
import Vision

/// Steps the journeys after a capture share.
extension Stage {
    /// Drags out an area of the screen with the shortcut, and returns once
    /// Snapper has copied it, which is when it is ready for the next one.
    func captureAndCopyArea(_ area: CGRect) throws {
        let clipboard = NSPasteboard.general.changeCount
        let screen = NSScreen.screens[0].frame
        Input.press(kVK_ANSI_4, [.maskCommand, .maskShift])
        try waitFor("the area selector") { self.snapper.windows.contains { $0.frame.width >= screen.width && $0.layer > 1000 } }
        Input.pause(0.3)
        Input.drag(from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        try waitFor("the capture to be copied", timeout: 10) { NSPasteboard.general.changeCount != clipboard }
    }

    /// The middle of the newest thumbnail, once it has stopped moving.
    func newestThumbnail() throws -> CGPoint {
        var middle = CGPoint.zero
        var last = CGRect.null, since = Date()
        try waitFor("the thumbnail to settle", timeout: 10) {
            guard self.snapper.thumbnails != nil,
                  let picture = self.snapper.find("Screenshot", role: kAXImageRole) else { return false }
            if picture.frame != last { (last, since) = (picture.frame, Date()) }
            middle = CGPoint(x: last.midX.rounded(), y: last.midY.rounded())
            return last.width > 0 && Date().timeIntervalSince(since) > 0.3
        }
        return middle
    }

    /// What is on the screen now.
    func screenPicture(_ name: String) throws -> Pixels {
        let file = folder.appendingPathComponent("\(name).png")
        try Shell.run("/usr/sbin/screencapture", ["-x", file.path])
        guard let pixels = Pixels(file: file) else { throw Failure("Couldn't read the screen") }
        return pixels
    }
}

/// Failures that don't stop a journey, so one bug can't hide the checks after
/// it. The journey still fails, with all of them.
final class Problems {
    private let stage: Stage
    private var found: [String] = []
    init(_ stage: Stage) { self.stage = stage }

    func attempt(_ step: () throws -> Void) {
        do { try step() } catch {
            stage.note("Failed: \(error)")
            found.append("\(error)")
        }
    }

    func finish() throws { try expect(found.isEmpty, found.joined(separator: "; ")) }
}

/// Text a person, or anybody they send the picture to, could read in it.
func readText(in file: URL) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(url: file).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}
