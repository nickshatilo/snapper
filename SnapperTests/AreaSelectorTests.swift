import XCTest
@testable import Snapper

final class AreaSelectorTests: XCTestCase {
    /// Two displays side by side, the left one with a negative origin.
    private let displays = CGRect(x: -100, y: 0, width: 300, height: 200)
    private let frame = AreaFrame(rect: CGRect(x: 20, y: 40, width: 100, height: 60))

    func testPressingTheFrameTakesHoldOfItsSidesOrItsMiddle() {
        XCTAssertEqual(frame.grip(at: CGPoint(x: 70, y: 70)), .init())
        XCTAssertEqual(frame.grip(at: CGPoint(x: 16, y: 104)), .init(x: -1, y: 1))
        XCTAssertEqual(frame.grip(at: CGPoint(x: 70, y: 38)), .init(x: 0, y: -1))
        XCTAssertNil(frame.grip(at: CGPoint(x: 70, y: 20)))
        let tiny = AreaFrame(rect: CGRect(x: 0, y: 0, width: 8, height: 8))
        XCTAssertEqual(tiny.grip(at: CGPoint(x: 4, y: 4)), .init(), "A tiny area can still be moved")
    }

    func testMovingKeepsTheSizeAndStaysOnTheDisplays() {
        let moved = frame.dragged(.init(), by: CGPoint(x: -500, y: 25), within: displays)
        XCTAssertEqual(moved.rect, CGRect(x: -100, y: 65, width: 100, height: 60))
    }

    func testResizingMovesOnlyTheHeldSidesAndNeverTurnsInsideOut() {
        let wider = frame.dragged(.init(x: 1, y: -1), by: CGPoint(x: 10, y: -10), within: displays)
        XCTAssertEqual(wider.rect, CGRect(x: 20, y: 30, width: 110, height: 70))
        let largest = frame.dragged(.init(x: 1, y: 1), by: CGPoint(x: 999, y: 999), within: displays)
        XCTAssertEqual(largest.rect, CGRect(x: 20, y: 40, width: 180, height: 160))
        let smallest = frame.dragged(.init(x: -1), by: CGPoint(x: 999, y: 0), within: displays)
        XCTAssertEqual(smallest.rect, CGRect(x: 114, y: 40, width: 6, height: 60))
    }
}
