import AppKit
import XCTest
@testable import Snapper

final class CaptureAuditTests: XCTestCase {
    func testHidingMenuRequiresShortcutThatCanStartCapture() {
        XCTAssertFalse(HotkeyManager.hasCaptureShortcut([HotkeyAction]()))
        XCTAssertFalse(HotkeyManager.hasCaptureShortcut([HotkeyAction.toggleDesktopIcons]))
        XCTAssertTrue(HotkeyManager.hasCaptureShortcut([HotkeyAction.allInOneHUD]))
        XCTAssertTrue(HotkeyManager.hasCaptureShortcut([HotkeyAction.toggleDesktopIcons, .captureArea]))
    }

    func testOCRPreservesNewerClipboardAndDistinguishesErrorsFromNoText() {
        typealias Outcome = OCRCaptureController.RecognitionOutcome
        XCTAssertEqual(Outcome(text: nil, initialChangeCount: 2, currentChangeCount: 2), .failed)
        XCTAssertEqual(Outcome(text: "", initialChangeCount: 2, currentChangeCount: 2), .empty)
        XCTAssertEqual(Outcome(text: "hello", initialChangeCount: 2, currentChangeCount: 2), .copy("hello"))
        XCTAssertEqual(Outcome(text: "hello", initialChangeCount: 2, currentChangeCount: 3), .clipboardChanged)
    }

    func testCopyTextPrefersACodeUnlessTheTextAroundItIsLarger() {
        let link = RecognizedCode(payload: "https://menu.example.com/a", imageRect: CGRect(x: 100, y: 300, width: 200, height: 200))
        let caption = OCRTextBlock(text: "Scan me", imageRect: CGRect(x: 120, y: 250, width: 120, height: 24))
        let page = OCRTextBlock(text: "A page of text", imageRect: CGRect(x: 0, y: 0, width: 900, height: 240))
        let noise = OCRTextBlock(text: "%#", imageRect: CGRect(x: 150, y: 350, width: 40, height: 20))
        func content(_ blocks: [OCRTextBlock], _ codes: [RecognizedCode]) -> [String] {
            let content = CopiedContent(blocks: blocks, codes: codes)
            return [content.text, content.message]
        }

        XCTAssertEqual(content([caption, noise], [link]), ["https://menu.example.com/a", "Copied link to menu.example.com"])
        XCTAssertEqual(content([page, noise], [link]), ["A page of text", "Copied the text, not the code"])
        XCTAssertEqual(content([page], []), ["A page of text", "Copied"])

        let product = RecognizedCode(payload: "4006381333931", imageRect: CGRect(x: 0, y: 40, width: 100, height: 20))
        let digits = OCRTextBlock(text: "4006381333931", imageRect: CGRect(x: 0, y: 0, width: 100, height: 40))
        XCTAssertEqual(content([digits], [product]), ["4006381333931", "Copied code"])
        // The digits as Vision reads them, and a link without its start.
        let groups = ["4", "006381", "333931"].enumerated().map { index, text in
            OCRTextBlock(text: text, imageRect: CGRect(x: index * 40, y: 0, width: 36, height: 40))
        }
        XCTAssertEqual(content(groups, [product])[1], "Copied code")
        let printed = OCRTextBlock(text: "Menu.example.com/a", imageRect: CGRect(x: 0, y: 200, width: 600, height: 90))
        XCTAssertEqual(content([printed], [link])[1], "Copied link to menu.example.com")
        // A word that happens to be in the link is still the page's heading.
        let heading = OCRTextBlock(text: "menu", imageRect: CGRect(x: 0, y: 600, width: 600, height: 160))
        XCTAssertEqual(content([heading], [link]), ["menu", "Copied the text, not the code"])
        XCTAssertEqual(content([], [link, product]), ["https://menu.example.com/a\n4006381333931", "Copied 2 codes"])
    }

    func testCodesAreCopiedExactly() {
        let code = RecognizedCode(payload: " a\tb \n", imageRect: CGRect(x: 0, y: 0, width: 100, height: 100))
        let text = CopiedContent(blocks: [], codes: [code]).text
        XCTAssertEqual(
            OCRCaptureController.RecognitionOutcome(text: text, initialChangeCount: 2, currentChangeCount: 2), .copy(" a\tb \n")
        )
    }

    @MainActor
    func testTallCaptureRecognizesBothEndsAndOverlapOnlyOnce() async throws {
        let source = EditorFixTests.Bitmap(width: 720, height: 8400)
        source.fill(CGRect(x: 0, y: 0, width: 720, height: 8400), r: 1, g: 1, b: 1)
        let labels = ["Morning", "Afternoon", "Evening"]
        let positions: [CGFloat] = [8100, 4200, 100]
        for (text, y) in zip(labels, positions) {
            let label = TextAnnotation(position: CGPoint(x: 80, y: y), text: text,
                                       fontName: "Helvetica", fontSize: 56, color: .black)
            label.render(in: source.context)
        }
        let blocks = try await TextRecognitionService.recognizeTextBlocks(in: source.image())
        XCTAssertEqual(blocks.map { $0.text.lowercased() }, labels.map { $0.lowercased() })
        for (block, y) in zip(blocks, positions) {
            XCTAssertEqual(block.imageRect.midY, y, accuracy: 65)
        }
    }

    func testLiveSelectionComposesOnlySelectedPixelsAtParticipatingDisplayScale() throws {
        func display(_ x: Int, scale: Int, red: CGFloat) -> ScreenCaptureService.DisplayCapture {
            let bitmap = EditorFixTests.Bitmap(width: 80 * scale, height: 60 * scale)
            bitmap.fill(CGRect(x: 0, y: 0, width: 80 * scale, height: 60 * scale), r: red, g: 0, b: 0)
            return .init(frame: CGRect(x: x, y: -10, width: 80, height: 60),
                         scale: CGFloat(scale), image: bitmap.image())
        }
        let displays = [display(-80, scale: 1, red: 1), display(0, scale: 1, red: 0), display(80, scale: 2, red: 1)]
        let selection = CGRect(x: -10, y: 15, width: 90, height: 12)
        let capture = try ScreenCaptureService.composeDisplays(displays, selection: selection)
        XCTAssertEqual(capture.sourceRect, selection)
        XCTAssertEqual(capture.scale, 1)
        XCTAssertEqual(capture.image.width, 90)
        XCTAssertEqual(capture.image.height, 12)
        let result = EditorFixTests.Bitmap(width: 90, height: 12)
        result.context.draw(capture.image, in: CGRect(x: 0, y: 0, width: 90, height: 12))
        XCTAssertEqual(result.pixel(x: 9, y: 6).r, 255)
        XCTAssertEqual(result.pixel(x: 10, y: 6).r, 0)
        XCTAssertEqual(result.pixel(x: 89, y: 6).a, 255)
        let retina = try ScreenCaptureService.composeDisplays(displays, selection: selection.offsetBy(dx: 5, dy: 0))
        XCTAssertEqual(retina.scale, 2)
        XCTAssertEqual(retina.image.width, 180)
    }
}
