import XCTest
@testable import Snapper

final class AutomationTests: XCTestCase {
    func testLinksOnlyReachWhatTheyName() throws {
        let known: [(String, URLCommand)] = [
            ("snapper://capture/area", .capture(.area)),
            ("SNAPPER://Capture/window/", .capture(.window)),
            ("snapper://capture/scroll", .capture(.scroll)),
            ("snapper://capture/text", .capture(.ocr)),
            // Nothing is captured without a click or a countdown.
            ("snapper://capture/screen", .capture(.fullscreen, seconds: 3)),
            ("snapper://capture/timer", .capture(.fullscreen, seconds: 3)),
            ("snapper://capture/timer?seconds=60", .capture(.fullscreen, seconds: 60)),
            ("snapper://history", .history),
            ("snapper://settings", .settings),
        ]
        for (link, command) in known {
            XCTAssertEqual(URLCommand(try XCTUnwrap(URL(string: link))), command, link)
        }

        let unknown = [
            "snapper://", "snapper:capture/area", "snapper:///capture/area", "https://capture/area", "file:///capture/area",
            "snapper://capture", "snapper://capture/", "snapper://capture/fullscreen", "snapper://capture/area/now",
            "snapper://capture/../history", "snapper://history/clear", "snapper://delete",
            "snapper://capture/screen?path=/tmp/a.png", "snapper://capture/area?", "snapper://settings?saveDirectory=/tmp",
            "snapper://capture/screen?seconds=0", "snapper://capture/timer?seconds=2", "snapper://capture/timer?seconds=61",
            "snapper://capture/timer?seconds=", "snapper://capture/timer?seconds", "snapper://capture/timer?seconds=5.5",
            "snapper://capture/timer?seconds=5&seconds=6", "snapper://capture/timer?seconds=5&path=/tmp/a.png",
            "snapper://capture/timer?Seconds=5", "snapper://user@capture/area", "snapper://capture:80/area", "snapper://capture/area#x",
        ]
        for link in unknown {
            XCTAssertNil(URLCommand(try XCTUnwrap(URL(string: link))), link)
        }
    }
}
