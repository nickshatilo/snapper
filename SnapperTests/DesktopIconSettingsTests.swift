import XCTest
@testable import Snapper

final class DesktopIconSettingsTests: XCTestCase {
    func testToggleHidesAndShowsWithoutTouchingFinder() {
        let shown = DesktopIconSettings()
        XCTAssertTrue(shown.iconsVisible)

        let hidden = shown.toggled()
        XCTAssertFalse(hidden.iconsVisible)
        XCTAssertTrue(hidden.createDesktop)
        XCTAssertEqual(hidden.toggled(), shown)
    }

    func testStageManagerUsesItsOwnSettingAndHidesByDefault() {
        let unset = DesktopIconSettings(stageManager: true)
        XCTAssertFalse(unset.iconsVisible)

        let shown = unset.toggled()
        XCTAssertTrue(shown.iconsVisible)
        XCTAssertEqual(shown.hiddenOnDesktop, unset.hiddenOnDesktop)
    }

    func testOneToggleBringsBackIconsHiddenThroughFinder() {
        for stageManager in [false, true] {
            for alsoHidden in [false, true] {
                let old = DesktopIconSettings(
                    createDesktop: false,
                    stageManager: stageManager,
                    hiddenOnDesktop: alsoHidden,
                    hiddenInStageManager: alsoHidden
                )
                XCTAssertFalse(old.iconsVisible)
                XCTAssertTrue(old.toggled().iconsVisible)
            }
        }
    }
}
