import CoreGraphics
import XCTest
@testable import Snapper

final class CaptureExclusionTests: XCTestCase {
    private let ownPID: pid_t = 4242
    private let otherPID: pid_t = 777

    func testOwnFloatingWindowIsExcluded() {
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

        XCTAssertTrue(ScreenCaptureService.isOwnOverlayWindow(
            ownerPID: ownPID,
            layer: floatingLayer,
            ownPID: ownPID
        ))
    }

    func testOwnSelectionOverlayLevelIsExcluded() {
        let overlayLayer = Int(CGWindowLevelForKey(.maximumWindow))

        XCTAssertTrue(ScreenCaptureService.isOwnOverlayWindow(
            ownerPID: ownPID,
            layer: overlayLayer,
            ownPID: ownPID
        ))
    }

    func testOwnNormalLevelWindowStaysCapturable() {
        XCTAssertFalse(ScreenCaptureService.isOwnOverlayWindow(
            ownerPID: ownPID,
            layer: 0,
            ownPID: ownPID
        ))
    }

    func testOtherApplicationsFloatingWindowStaysCapturable() {
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

        XCTAssertFalse(ScreenCaptureService.isOwnOverlayWindow(
            ownerPID: otherPID,
            layer: floatingLayer,
            ownPID: ownPID
        ))
    }

    func testWindowWithoutOwnerStaysCapturable() {
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

        XCTAssertFalse(ScreenCaptureService.isOwnOverlayWindow(
            ownerPID: nil,
            layer: floatingLayer,
            ownPID: ownPID
        ))
    }

    // MARK: - Which app a capture shows

    private let area = CGRect(x: 100, y: 100, width: 200, height: 100)

    private func window(_ name: String, pid: pid_t, _ frame: CGRect, layer: Int = 0) -> ScreenWindow {
        ScreenWindow(ownerPID: pid, appName: name, layer: layer, frame: frame)
    }

    func testAreaBelongsToTheAppWithTheMostVisibleArea() {
        // Notes is larger but mostly covered; Safari's two windows add up.
        let windows = [
            window("Safari", pid: 1, CGRect(x: 100, y: 100, width: 70, height: 100)),
            window("Safari", pid: 1, CGRect(x: 170, y: 100, width: 50, height: 100)),
            window("Notes", pid: 2, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
            window("Mail", pid: 3, CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        ]
        XCTAssertEqual(ScreenWindow.appFilling(area, windows: windows), "Safari")
        XCTAssertEqual(ScreenWindow.appFilling(area, windows: Array(windows.dropFirst())), "Notes")
        XCTAssertEqual(ScreenWindow.appFilling(area, windows: Array(windows.dropFirst(3))), "Mail")
    }

    func testAreaThatIsMostlyDesktopHasNoApp() {
        let corner = window("Safari", pid: 1, CGRect(x: 0, y: 0, width: 180, height: 500))
        XCTAssertNil(ScreenWindow.appFilling(area, windows: [corner]))
        XCTAssertNil(ScreenWindow.appFilling(area, windows: [window("Safari", pid: 1, CGRect(x: 0, y: 0, width: 50, height: 50))]))
        XCTAssertNil(ScreenWindow.appFilling(area, windows: []))
    }

    func testFullScreenBelongsToTheFrontmostNormalWindow() {
        XCTAssertEqual(ScreenWindow.frontmostApp(windows: [
            window("Player", pid: 1, area, layer: 3),
            window("Helper", pid: 2, CGRect(x: 0, y: 0, width: 1, height: 1)),
            window("Safari", pid: 3, area),
            window("Notes", pid: 4, area),
        ]), "Safari")
        let floating = window("Player", pid: 1, area, layer: 3)
        XCTAssertEqual(ScreenWindow.frontmostApp(windows: [floating]), "Player")
        XCTAssertNil(ScreenWindow.frontmostApp(windows: []))
    }
}
