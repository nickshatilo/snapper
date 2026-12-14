import AppKit
import XCTest
@testable import Snapper

final class SmartRedactionTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)

    private func word(_ text: String, _ x: CGFloat, _ y: CGFloat, width: CGFloat = 40) -> OCRTextBlock {
        OCRTextBlock(text: text, imageRect: CGRect(x: x, y: y, width: width, height: 18))
    }

    func testSplitEmailAndInternationalPhoneCoverWholeRunsWithoutLabels() {
        let blocks = [
            word("✉️ Email", 10, 160), word("hello", 65, 160), word("@", 110, 160, width: 18),
            word("example.com", 134, 160, width: 105),
            word("Call", 10, 90), word("+1", 65, 90), word("(415)", 110, 90),
            word("555", 156, 90), word("0189", 201, 90)
        ]
        let hits = SmartRedaction.matches(in: blocks, annotations: [], bounds: bounds)
        XCTAssertEqual(hits.map(\.kind), [.email, .number])
        for (hit, row) in zip(hits, [blocks[0...3], blocks[4...8]]) {
            XCTAssertFalse(hit.rect.intersects(row.first!.imageRect))
            for block in row.dropFirst() { XCTAssertTrue(hit.rect.contains(block.imageRect)) }
        }
    }

    func testSeparatedColumnsAndDatesDoNotBecomePhoneNumbers() {
        let blocks = [
            word("2026-04-25", 10, 150), word("12345", 10, 100),
            word("67890", 270, 100), word("8:30 pm", 10, 55)
        ]
        XCTAssertTrue(SmartRedaction.matches(in: blocks, annotations: [], bounds: bounds).isEmpty)
    }

    func testLineFallbackMasksWholeBoxAndClampsAtImageEdges() {
        let blocks = [
            word("Card 4242 4242 4242 4242", 0, 182, width: 220),
            word("192.0.2.1", 300, 0, width: 100)
        ]
        let hits = SmartRedaction.matches(in: blocks, annotations: [], bounds: bounds)
        XCTAssertEqual(hits.map(\.kind), [.number, .network])
        for (hit, block) in zip(hits, blocks) {
            XCTAssertTrue(bounds.contains(hit.rect))
            XCTAssertTrue(hit.rect.contains(block.imageRect))
        }
    }

    func testPartialCoverSuppressesClipboardTextButStillOffersFullRedaction() {
        let contact = word("user@example.com", 10, 90, width: 160)
        let note = word("Sent", 215, 90)
        let cover = SmartRedaction.Match(kind: .email, rect: CGRect(x: 50, y: 90, width: 40, height: 18)).cover
        let blocks = [contact, note]
        XCTAssertEqual(SmartRedaction.visibleText(blocks, annotations: [cover]), [note])
        XCTAssertEqual(SmartRedaction.matches(in: blocks, annotations: [cover], bounds: bounds).count, 1)
        cover.isVisible = false
        XCTAssertEqual(SmartRedaction.visibleText(blocks, annotations: [cover]), blocks)
    }

    @MainActor
    func testAnnotationsAndCaptureRedactTogetherAsOneUndoStep() throws {
        let source = EditorFixTests.Bitmap(width: 400, height: 200)
        source.fill(bounds, r: 1, g: 1, b: 1)
        let state = CanvasState(image: source.image())
        let note = TextAnnotation(position: CGPoint(x: 25, y: 50), text: "name@example.com",
                                  fontName: "Helvetica", fontSize: 18, color: .black)
        state.annotations = [note]
        let blocks = [word("123-45-6789", 10, 150, width: 100)]
        let hits = SmartRedaction.matches(in: blocks, annotations: state.annotations, bounds: bounds)
        XCTAssertEqual(hits.map(\.kind), [.number, .email])
        state.addAnnotations(hits.map(\.cover))
        XCTAssertTrue(SmartRedaction.matches(in: blocks, annotations: state.annotations, bounds: bounds).isEmpty)
        XCTAssertTrue(SmartRedaction.visibleText(blocks, annotations: state.annotations).isEmpty)
        let output = try XCTUnwrap(state.renderFinalImage())
        let rendered = EditorFixTests.Bitmap(width: 400, height: 200)
        rendered.context.draw(output, in: bounds)
        for hit in hits {
            let pixel = rendered.pixel(x: Int(hit.rect.midX), y: Int(hit.rect.midY))
            XCTAssertEqual(pixel.a, 255)
            XCTAssertEqual(pixel.r, 0)
        }
        XCTAssertEqual(rendered.pixel(x: 395, y: 100).r, 255)

        state.undoManager.undo(state: state)
        XCTAssertEqual(state.annotations.map(\.id), [note.id])
        XCTAssertEqual(SmartRedaction.visibleText(blocks, annotations: state.annotations), blocks)
        state.undoManager.redo(state: state)
        XCTAssertTrue(SmartRedaction.visibleText(blocks, annotations: state.annotations).isEmpty)
    }

    @MainActor
    func testVisionFindsAndCoversRenderedEmailInExport() async throws {
        let area = CGRect(x: 0, y: 0, width: 960, height: 260)
        let source = EditorFixTests.Bitmap(width: 960, height: 260)
        source.fill(area, r: 1, g: 1, b: 1)
        let label = TextAnnotation(position: CGPoint(x: 80, y: 95), text: "contact@example.com",
                                   fontName: "Helvetica", fontSize: 64, color: .black)
        label.render(in: source.context)
        let state = CanvasState(image: source.image())
        let blocks = try await TextRecognitionService.recognizeTextBlocks(in: state.baseImage)
        let hits = SmartRedaction.matches(in: blocks, annotations: [], bounds: area)
        let email = try XCTUnwrap(hits.first { $0.kind == .email })
        XCTAssertTrue(email.rect.contains(CGPoint(x: label.boundingRect.midX, y: label.boundingRect.midY)))
        state.addAnnotations([email.cover])
        let output = try XCTUnwrap(state.renderFinalImage())
        let rendered = EditorFixTests.Bitmap(width: 960, height: 260)
        rendered.context.draw(output, in: area)
        // The entire central strip, including spaces between glyphs, must be opaque.
        for x in Int(label.boundingRect.minX + 20)..<Int(label.boundingRect.maxX - 20) {
            let pixel = rendered.pixel(x: x, y: Int(label.boundingRect.midY))
            XCTAssertEqual(pixel.r, 0)
            XCTAssertEqual(pixel.a, 255)
        }
    }
}
