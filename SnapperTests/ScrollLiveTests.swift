import AppKit
import ScreenCaptureKit
import XCTest
@testable import Snapper

final class ScrollLiveTests: XCTestCase {
    // Capture only our own fixture. Programmatic scrolling lets us exercise
    // real stream delivery without sending any input to another application.
    @MainActor
    func testNativeScrollViewStreamThroughPNGExport() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess(), "Live stream requires Screen Recording access")
        let rect = CGRect(x: 0, y: 0, width: 480, height: 320)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: rect)
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 480, height: 542))
        for index in 0..<18 {
            let field = NSTextField(labelWithString: "Line \(index)    •    \(index * 103 + 19)   Scroll capture")
            field.frame = CGRect(x: 26, y: index * 30 + 4, width: 420, height: 24)
            document.addSubview(field)
        }
        scroll.documentView = document
        window.contentView = scroll
        window.center()
        window.orderFrontRegardless()
        func show(_ offset: Int) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 222 - offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            window.displayIfNeeded()
        }
        show(0)
        try await Task.sleep(nanoseconds: 200_000_000)
        let content = try await ScreenCaptureService().getShareableContent()
        let target = try XCTUnwrap(content.windows.first { $0.windowID == window.windowNumber })
        let context = ScreenCaptureService.RectCaptureContext(
            displayFrame: rect, displayScale: 2, filter: SCContentFilter(desktopIndependentWindow: target),
            configuration: SCStreamConfiguration()
        )
        let recorder = ScrollCaptureRecorder()
        try await recorder.startCapturing(rect: rect, context: context)
        do {
            let initial = await recorder.nextFrame(after: 0, timeout: 2)
            var last = try XCTUnwrap(initial)
            let stitcher = ScrollStitcher(initialImage: last.image)
            var offset = 0
            for delta in [88, 97, 36, 1] {
                offset += delta
                show(offset)
                var sequence = last.sequence
                var observed: Int?
                for _ in 0..<8 {
                    guard let next = await recorder.nextFrame(after: sequence, timeout: 1) else { break }
                    sequence = next.sequence
                    if let estimate = ScrollMotionEstimator().estimate(previous: last.image, current: next.image) {
                        observed = estimate.verticalShift
                        XCTAssertTrue(stitcher.append(frame: next.image, verticalShift: estimate.verticalShift))
                        last = next
                        break
                    }
                }
                XCTAssertEqual(observed, delta * 2)
            }
            await recorder.stopCapturing()
            let data = try XCTUnwrap(ImageUtils.encodedData(stitcher.image, format: .png, scale: 2))
            let output = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(output.pixelsWide, 960)
            XCTAssertEqual(output.pixelsHigh, 1084)
        } catch {
            await recorder.stopCapturing()
            throw error
        }
    }
}

extension ScrollLiveTests {
    @MainActor
    func testMissingInputPermissionDoesNotReturnFalseSingleFrameSuccess() async throws {
        try XCTSkipUnless(CGPreflightScreenCaptureAccess() && !CGPreflightPostEventAccess() && !AXIsProcessTrusted(),
                          "Requires Screen Recording access without Accessibility")
        let frame = try XCTUnwrap(NSScreen.main).visibleFrame
        var failure: ScrollCaptureError?
        let coordinator = ScrollCaptureCoordinator(
            appState: AppState(),
            finishCapture: { _, _ in XCTFail("No input was posted") },
            handleError: { error, _ in failure = error as? ScrollCaptureError },
            onSessionEnd: {}
        )
        await coordinator.runCaptureSession(
            appKitRect: CGRect(x: frame.midX, y: frame.midY, width: 250, height: 150),
            primaryScreenMaxY: CoordinateSpace.primaryScreenMaxY, options: CaptureOptions()
        )
        XCTAssertEqual(failure, .accessibilityRequired)
    }
}
