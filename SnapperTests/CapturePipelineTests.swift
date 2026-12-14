import AppKit
import SwiftUI
import XCTest
@testable import Snapper

final class CapturePipelineTests: XCTestCase {
    @MainActor
    func testPaletteRoutesNumberKeysAndReturnAndCancelsWithEscape() throws {
        let owner = AllInOneHUDPanel()
        var received: [CaptureMode] = []
        let token = NotificationCenter.default.addObserver(forName: .startCapture, object: nil, queue: .main) {
            if let mode = $0.object as? CaptureMode { received.append(mode) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let expected: [CaptureMode] = [.area, .fullscreen, .window, .scroll, .ocr]
        for (index, keyCode) in [18, 19, 20, 21, 23, 53].enumerated() {
            owner.show()
            let panel = try XCTUnwrap(NSApp.windows.first {
                $0.isVisible && $0.contentView is NSHostingView<AllInOneHUDView>
            })
            defer { panel.close() }
            func press(_ character: String, _ code: Int) throws {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: UInt16(code)
                ))
                NSApp.sendEvent(event)
            }
            if keyCode == 53 {
                try press("\u{1B}", keyCode)
            } else {
                try press(String(index + 1), keyCode)
                try press("\r", 36)
            }
            XCTAssertFalse(panel.isVisible)
        }
        XCTAssertEqual(received, expected)
    }

    func testSpaceDragPreservesReverseSelectionAcrossDisplaysAndResumesAtEdge() {
        let screens = CGRect(x: -100, y: 0, width: 200, height: 100)
        var drag = AreaDrag(start: CGPoint(x: 70, y: 80))
        drag.update(to: CGPoint(x: 10, y: 40), within: screens)
        drag.moving = true
        drag.update(to: CGPoint(x: -70, y: 93), within: screens)
        XCTAssertEqual(drag.rect, CGRect(x: -70, y: 60, width: 60, height: 40))
        drag.moving = false
        drag.update(to: CGPoint(x: -75, y: 90), within: screens)
        XCTAssertEqual(drag.rect, CGRect(x: -75, y: 57, width: 65, height: 43))
    }

    func testNativeSingleDisplayReusesOriginalButResizesWhenRequested() throws {
        let image = try makeImage(width: 80, height: 40)
        let frame = CGRect(x: -40, y: 4, width: 40, height: 20)
        let displays = [(frame: frame, image: image)]
        let native = try XCTUnwrap(ScreenCaptureService.composeDisplays(displays, canvasScale: 2))
        XCTAssertTrue(native.image === image)
        XCTAssertEqual(native.unionRect, frame)
        let smaller = try XCTUnwrap(ScreenCaptureService.composeDisplays(displays, canvasScale: 1))
        XCTAssertEqual(smaller.image.width, 40)
        XCTAssertEqual(smaller.image.height, 20)
    }

    func testThinCapturesKeepNonemptyBoundedPreviews() throws {
        let tall = try XCTUnwrap(ImageUtils.generateThumbnail(makeImage(width: 80, height: 2400), maxWidth: 300))
        XCTAssertEqual(tall.width, 10)
        XCTAssertEqual(tall.height, 300)
        let wide = try XCTUnwrap(ImageUtils.generateThumbnail(makeImage(width: 2400, height: 1), maxWidth: 300))
        XCTAssertEqual(wide.width, 300)
        XCTAssertEqual(wide.height, 1)
    }

    @MainActor
    func testRetinaClipboardAndExportShareBothLosslessRepresentations() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let encoded = PasteboardHelper.ImageData(try makeImage(width: 80, height: 40), scale: 2)
        XCTAssertTrue(PasteboardHelper.copyImage(encoded, to: pasteboard))
        XCTAssertNil(encoded.data(for: .jpeg))
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        for (type, format) in [(NSPasteboard.PasteboardType.png, ImageFormat.png), (.tiff, .tiff)] {
            let data = try XCTUnwrap(pasteboard.data(forType: type))
            XCTAssertEqual(data, encoded.data(for: format))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(bitmap.pixelsWide, 80)
            XCTAssertEqual(bitmap.pixelsHigh, 40)
            XCTAssertEqual(bitmap.size.width, 40, accuracy: 0.1)
            XCTAssertEqual(bitmap.size.height, 20, accuracy: 0.1)
        }
    }

    @MainActor
    func testHistoryKeepsCaptureTimeAndDeletesOnlyChosenRecordsInOneUpdate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = HistoryManager(storeURL: directory.appendingPathComponent("History.store"))
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let result = CaptureResult(
            image: try makeImage(width: 4, height: 4), mode: .area, timestamp: timestamp,
            sourceRect: .zero, windowName: nil, applicationName: nil, scale: 1
        )
        let keep = UUID()
        let remove: Set<UUID> = [UUID(), UUID()]
        for id in remove.union([keep]) {
            manager.saveCapture(result: result, savedURL: nil, thumbnailURL: nil, recordID: id)
        }
        let inserted = expectation(description: "History inserted")
        DispatchQueue.main.async { inserted.fulfill() }
        wait(for: [inserted], timeout: 5)
        XCTAssertEqual(manager.fetchAll().count, 3)

        let updated = expectation(description: "A single history update")
        updated.assertForOverFulfill = true
        let observer = NotificationCenter.default.addObserver(forName: .historyDidChange, object: nil, queue: .main) { _ in
            updated.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        manager.delete(recordIDs: remove)
        let deleted = expectation(description: "Deletion applied")
        DispatchQueue.main.async { deleted.fulfill() }
        wait(for: [updated, deleted], timeout: 5)
        let records = manager.fetchAll()
        XCTAssertEqual(records.map(\.id), [keep])
        XCTAssertEqual(records.first?.timestamp, timestamp)
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try XCTUnwrap(context.makeImage())
    }
}
