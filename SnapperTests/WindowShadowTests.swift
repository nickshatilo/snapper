import CoreGraphics
import XCTest
@testable import Snapper

final class WindowShadowTests: XCTestCase {
    private func spread(_ window: CGRect, _ whole: CGRect, room: CGFloat = 100) -> CGFloat? {
        ScreenCaptureService.shadowSpread(window: window, withShadow: whole, room: room)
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

    func testVisibleBoundsKeepTheFaintestPixels() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 90, height: 70, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        XCTAssertNil(ScreenCaptureService.visibleBounds(of: try XCTUnwrap(context.makeImage())))

        // Bitmap contexts count up from the bottom.
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1 / 255))
        context.fill(CGRect(x: 7, y: 70 - 11 - 40, width: 60, height: 40))
        context.setFillColor(.white)
        context.fill(CGRect(x: 20, y: 30, width: 10, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        XCTAssertEqual(ScreenCaptureService.visibleBounds(of: image), CGRect(x: 7, y: 11, width: 60, height: 40))
    }
}
