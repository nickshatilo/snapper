import ImageIO
import XCTest
@testable import Snapper

extension XCTestCase {
    /// Fails for a file whose name says one format and whose bytes are another.
    func assertContentMatchesName(of url: URL, file: StaticString = #filePath, line: UInt = #line) {
        let type = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
        XCTAssertEqual(
            type, ImageFormat(pathExtension: url.pathExtension).contentType.identifier,
            url.lastPathComponent, file: file, line: line
        )
    }
}
