import CoreGraphics
import XCTest
@testable import Snapper

final class WindowShadowTests: XCTestCase {
    private func spread(_ window: CGRect, _ whole: CGRect, room: CGFloat = 100) -> CGFloat? {
        ScreenCaptureService.shadowSpread(window: .init(visible: window), withShadow: .init(visible: whole), room: room)
    }

    func testSpreadIsHowFarTheMiddleMoves() {
        // The boxes are what macOS drew for these windows.
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        XCTAssertEqual(spread(window, CGRect(x: 4, y: 4, width: 438, height: 338)), 23)
        XCTAssertEqual(spread(window, CGRect(x: 0, y: 1, width: 468, height: 367)), 34)
        XCTAssertEqual(spread(window, window), 0, "a window without a shadow")
        // A tiny one, with its faintest pixels missing on the left.
        XCTAssertEqual(spread(CGRect(x: 0, y: 0, width: 24, height: 16), CGRect(x: 5, y: 4, width: 61, height: 54)), 23)
        // Transparent at its left and bottom.
        XCTAssertEqual(
            spread(CGRect(x: 60, y: 0, width: 340, height: 200), CGRect(x: 64, y: 4, width: 378, height: 238)), 23
        )
    }

    func testSolidPartTellsTheSpreadExactly() {
        func spread(solid: CGRect, _ solidWithShadow: CGRect) -> CGFloat? {
            // An inactive window on macOS 26, without its faintest pixels at the left and top.
            ScreenCaptureService.shadowSpread(
                window: .init(visible: CGRect(x: 0, y: 0, width: 400, height: 304), solid: solid),
                withShadow: .init(visible: CGRect(x: 1, y: 1, width: 467, height: 371), solid: solidWithShadow), room: 100
            )
        }
        let window = CGRect(x: 0, y: 0, width: 400, height: 304)
        XCTAssertEqual(spread(solid: window, window.offsetBy(dx: 34, dy: 26)), 34)
        XCTAssertEqual(spread(solid: .null, .null), 34.5)
        // Nearly solid edges that the shadow below made solid.
        XCTAssertEqual(spread(solid: window.insetBy(dx: 5, dy: 5), window.offsetBy(dx: 34, dy: 26)), 34.5)
    }

    func testPictureThatFillsItsRoomIsRefused() {
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        // Enlarged to the width of 600, and to the height of 500.
        XCTAssertNil(spread(window, CGRect(x: 5, y: 5, width: 591, height: 456)))
        XCTAssertNil(spread(CGRect(x: 0, y: 0, width: 400, height: 200), CGRect(x: 4, y: 4, width: 592, height: 392)))
    }

    func testCursorPastAnEdgeOnlyMovesTheWindowFromTheLeftAndTop() {
        let visible = CGRect(x: 4, y: 4, width: 438, height: 338)
        func origin(_ whole: CGRect, left: Bool, above: Bool) -> CGPoint? {
            ScreenCaptureService.windowOrigin(visible: visible, withCursor: whole, room: 200, cursorIsLeft: left, cursorIsAbove: above)
        }
        XCTAssertEqual(origin(visible, left: true, above: true), .zero)
        XCTAssertEqual(origin(CGRect(x: 4, y: 4, width: 450, height: 350), left: false, above: false), .zero)
        XCTAssertEqual(origin(CGRect(x: 1, y: 2, width: 450, height: 345), left: true, above: true), CGPoint(x: 9, y: 5))
        // Enlarged to fill the room.
        XCTAssertNil(origin(CGRect(x: 5, y: 5, width: 636, height: 490), left: true, above: true))
    }

    func testRedrawnOrMovedWindowFallsShort() {
        func shrinkage(_ found: CGRect, _ expected: CGRect = CGRect(x: 23, y: 19, width: 400, height: 304)) -> CGFloat {
            ScreenCaptureService.shrinkage(of: expected, in: found)
        }
        XCTAssertEqual(shrinkage(CGRect(x: 23, y: 19, width: 400, height: 304)), 0)
        // What macOS 15 made of it when it redrew the picture.
        XCTAssertEqual(shrinkage(CGRect(x: 24, y: 20, width: 398, height: 302)), 1)
        // The shadow grew, as when the window becomes active.
        XCTAssertEqual(shrinkage(CGRect(x: 56, y: 38, width: 400, height: 304)), 33)
        // A cursor past the right and bottom.
        XCTAssertEqual(shrinkage(CGRect(x: 23, y: 19, width: 409, height: 315)), 0)
        // Transparent windows have nothing to go by, and must not be retried.
        XCTAssertEqual(shrinkage(.null, .null), 0)
        XCTAssertEqual(shrinkage(CGRect(x: 1, y: 1, width: 5, height: 5), .null), 0)
        XCTAssertEqual(shrinkage(.null), .infinity)
    }

    func testBoundsKeepTheFaintestPixels() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 90, height: 70, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        XCTAssertNil(ScreenCaptureService.bounds(of: try XCTUnwrap(context.makeImage())))

        // Bitmap contexts count up from the bottom.
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1 / 255))
        context.fill(CGRect(x: 7, y: 70 - 11 - 40, width: 60, height: 40))
        let faint = try XCTUnwrap(ScreenCaptureService.bounds(of: try XCTUnwrap(context.makeImage())))
        XCTAssertTrue(faint.solid.isNull)
        context.setFillColor(.white)
        context.fill(CGRect(x: 20, y: 30, width: 10, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        let bounds = try XCTUnwrap(ScreenCaptureService.bounds(of: image))
        XCTAssertEqual(bounds.visible, CGRect(x: 7, y: 11, width: 60, height: 40))
        XCTAssertEqual(bounds.solid, CGRect(x: 20, y: 30, width: 10, height: 10))
    }
}
