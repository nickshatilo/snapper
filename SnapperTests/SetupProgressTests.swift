import XCTest
@testable import Snapper

final class SetupProgressTests: XCTestCase {
    func testSetupReturnsToItsStepAfterARelaunchUntilItIsFinished() throws {
        let suite = "SetupProgressTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(SetupProgress(defaults: defaults).step, .permissions)
        SetupProgress(defaults: defaults).step = .tryIt
        let relaunched = SetupProgress(defaults: defaults)
        XCTAssertEqual(relaunched.step, .tryIt)
        relaunched.finish()
        XCTAssertEqual(SetupProgress(defaults: defaults).step, .permissions)
    }

    func testAsksOnlyForThePermissionACaptureNeedsNext() throws {
        let suite = "SetupProgressTests-\(UUID().uuidString)"
        let progress = SetupProgress(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(progress.missingPermission(hasShortcut: true), .screenRecording)
        progress.screenCaptureGranted = true
        XCTAssertEqual(progress.missingPermission(hasShortcut: true), .accessibility)
        XCTAssertNil(progress.missingPermission(hasShortcut: false))
        progress.accessibilityGranted = true
        XCTAssertNil(progress.missingPermission(hasShortcut: true))
    }

    func testLosingScreenRecordingWinsOverAnEarlierCapture() throws {
        let progress = SetupProgress(defaults: try XCTUnwrap(UserDefaults(suiteName: "SetupProgressTests-\(UUID().uuidString)")))
        progress.screenCaptureGranted = true
        let bitmap = EditorFixTests.Bitmap(width: 2, height: 2)
        progress.capture = bitmap.image()
        progress.accessibilityGranted = false
        XCTAssertNotNil(progress.capture)
        progress.screenCaptureGranted = false
        XCTAssertNil(progress.capture)
        XCTAssertEqual(progress.missingPermission(hasShortcut: true), .screenRecording)
    }
}
