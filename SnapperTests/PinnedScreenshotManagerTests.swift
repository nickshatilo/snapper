import AppKit
import XCTest
@testable import Snapper

/// Saves are due 0.5 s after pinning. Instead of measuring elapsed time, these
/// tests queue a later main-queue block and check what ran before it. Overdue
/// blocks still run in deadline order, so a slow machine can't change the result.
@MainActor
final class PinnedScreenshotManagerTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var directory: URL!
    private var manager: PinnedScreenshotManager!

    override func setUp() async throws {
        suite = "PinnedScreenshotManagerTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manager = PinnedScreenshotManager(
            appState: AppState(defaults: defaults), defaults: defaults, pinsDirectory: pinsDirectory
        )
    }

    override func tearDown() async throws {
        manager = nil
        for case let panel as PinnedScreenshotPanel in NSApp.windows {
            panel.orderOut(nil)
        }
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: directory)
    }

    func testConstantChangesDoNotPostponeNewPinsFirstSave() throws {
        let id = try pin()
        let panel = try panel(id)
        XCTAssertFalse(isSaved(id), "pinning must not wait for the image to be written")

        var step: CGFloat = 0
        runMainQueue(for: 0.75) {
            step += 1
            panel.setFrameOrigin(NSPoint(x: 100 + step, y: 100))
            panel.setContentSize(NSSize(width: 200 + step, height: 120))
            panel.currentOpacity = step.truncatingRemainder(dividingBy: 2) == 0 ? 0.5 : 0.6
        }
        XCTAssertTrue(isSaved(id))
    }

    func testPinningMoreImagesDoesNotPostponeFirstSave() throws {
        let first = try pin()
        XCTAssertFalse(isSaved(first))
        runMainQueue(for: 0.75, every: 0.1) { _ = try? self.pin() }
        XCTAssertTrue(isSaved(first))
    }

    func testTwoPinsInQuickSuccessionAreBothSaved() throws {
        let first = try pin()
        let second = try pin()
        XCTAssertFalse(isSaved(first))
        XCTAssertFalse(isSaved(second))
        runMainQueue(for: 0.75)
        XCTAssertTrue(isSaved(first))
        XCTAssertTrue(isSaved(second))
    }

    func testChangesAfterFirstSaveAreStillCoalesced() throws {
        let id = try pin()
        let panel = try panel(id)
        runMainQueue(for: 0.75)
        XCTAssertTrue(isSaved(id))
        let savedX = try XCTUnwrap(state(id)?["x"] as? Double)

        panel.setFrameOrigin(NSPoint(x: savedX + 10, y: 100))
        // Runs after the first move's save was due, and before the second's.
        let between = expectation(description: "between the two saves")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
            XCTAssertEqual(self.state(id)?["x"] as? Double, savedX, "the second move restarts the delay")
            between.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.3)
        panel.setFrameOrigin(NSPoint(x: savedX + 20, y: 100))
        wait(for: [between], timeout: 30)
        runMainQueue(for: 0.75)
        XCTAssertEqual(state(id)?["x"] as? Double, savedX + 20)
    }

    func testFlushSavesPendingPin() throws {
        let id = try pin()
        XCTAssertFalse(isSaved(id))
        manager.flushPendingPersist()
        XCTAssertTrue(isSaved(id))
    }

    func testQuittingRetriesAPinThatCouldNotBeWritten() throws {
        // A file where the folder belongs makes every write fail.
        try Data().write(to: pinsDirectory)
        let id = try pin()
        manager.flushPendingPersist()
        XCTAssertFalse(isSaved(id))
        manager.flushPendingPersist()
        XCTAssertFalse(isSaved(id))

        try FileManager.default.removeItem(at: pinsDirectory)
        manager.flushPendingPersist()
        XCTAssertTrue(isSaved(id))
    }

    func testClosingPinBeforeItsSaveLeavesOnlyOtherPins() throws {
        let other = try pin()
        manager.flushPendingPersist()
        let closed = try pin()
        XCTAssertFalse(isSaved(closed))
        try panel(closed).perform(NSSelectorFromString("closePanel"))
        runMainQueue(for: 0.75)
        XCTAssertNil(state(closed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: imageURL(closed).path))
        XCTAssertTrue(isSaved(other))
    }

    func testLockingNewPinSavesItAtOnce() throws {
        let id = try pin()
        XCTAssertFalse(isSaved(id))
        try panel(id).perform(NSSelectorFromString("toggleLock"))
        XCTAssertTrue(isSaved(id))
        XCTAssertEqual(state(id)?["locked"] as? Bool, true)
    }

    func testSourceFileChangedBeforeSaveKeepsOriginalImage() throws {
        let overwritten = directory.appendingPathComponent("overwritten.png")
        let deleted = directory.appendingPathComponent("deleted.png")
        for url in [overwritten, deleted] {
            XCTAssertTrue(ImageUtils.save(solidImage(red: 1, blue: 0), to: url, format: .png))
        }
        // Fully transparent, so the pixels aren't decoded by drawing the pin.
        let ids = try [overwritten, deleted].map { url in
            try pin(try XCTUnwrap(ImageUtils.loadImage(at: url)).image, opacity: 0)
        }
        ids.forEach { XCTAssertFalse(isSaved($0)) }

        // Overwrite in place: an atomic write would leave the old file readable.
        let replacement = try XCTUnwrap(
            ImageUtils.encodedData(solidImage(red: 0, blue: 1), format: .png, scale: 1)
        )
        try replacement.write(to: overwritten)
        try FileManager.default.removeItem(at: deleted)
        runMainQueue(for: 0.75)

        for id in ids {
            XCTAssertTrue(isSaved(id))
            let drawn = EditorFixTests.Bitmap(width: 200, height: 120)
            let saved = try XCTUnwrap(ImageUtils.loadImage(at: imageURL(id))).image
            drawn.context.draw(saved, in: CGRect(x: 0, y: 0, width: 200, height: 120))
            let pixel = drawn.pixel(x: 100, y: 60)
            XCTAssertGreaterThan(pixel.r, 240)
            XCTAssertLessThan(pixel.b, 15)
        }
    }

    private var pinsDirectory: URL { directory.appendingPathComponent("Pins", isDirectory: true) }

    private func pin(_ image: CGImage? = nil, opacity: CGFloat? = nil) throws -> UUID {
        let id = UUID()
        manager.pinImage(
            image ?? solidImage(red: 1, blue: 0),
            frame: NSRect(x: 100, y: 100, width: 200, height: 120), id: id, opacity: opacity
        )
        return id
    }

    private func panel(_ id: UUID) throws -> PinnedScreenshotPanel {
        try XCTUnwrap(NSApp.windows.compactMap { $0 as? PinnedScreenshotPanel }.first { $0.imageID == id })
    }

    private func solidImage(red: CGFloat, blue: CGFloat) -> CGImage {
        let bitmap = EditorFixTests.Bitmap(width: 200, height: 120)
        bitmap.fill(CGRect(x: 0, y: 0, width: 200, height: 120), r: red, g: 0, b: blue)
        return bitmap.image()
    }

    private func imageURL(_ id: UUID) -> URL {
        pinsDirectory.appendingPathComponent("\(id.uuidString).png")
    }

    private func state(_ id: UUID) -> [String: Any]? {
        (defaults.array(forKey: Constants.Keys.pinnedScreenshots) as? [[String: Any]])?
            .first { $0["id"] as? String == id.uuidString }
    }

    private func isSaved(_ id: UUID) -> Bool {
        state(id) != nil && FileManager.default.fileExists(atPath: imageURL(id).path)
    }

    /// Runs the main queue until a block due in `delay` seconds has run,
    /// calling `change` repeatedly until then.
    private func runMainQueue(for delay: TimeInterval, every interval: TimeInterval = 0.02, change: (() -> Void)? = nil) {
        let done = expectation(description: "main queue reached the deadline")
        let timer = change.map { change in
            Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in change() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            timer?.invalidate()
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
    }
}
