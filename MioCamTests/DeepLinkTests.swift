import Foundation
import XCTest
@testable import MioCam

final class DeepLinkTests: XCTestCase {
    func testSupportedLinks() throws {
        XCTAssertEqual(try parse("miocam://camera/Cam_123-abc"), .camera("Cam_123-abc"))
        XCTAssertEqual(try parse("miocam://records"), .records)
    }

    func testRejectsInvalidLinks() throws {
        for url in [
            "miocam://camera", "miocam://camera/", "miocam://camera/a/b",
            "miocam://camera/a%2Fb", "miocam://camera/%2E%2E", "miocam://camera/a%20b",
            "miocam://camera/__internal__", "miocam://camera/a?other=b",
            "miocam://camera/a#extra", "miocam://records/extra", "https://camera/a"
        ] {
            XCTAssertNil(try parse(url), url)
        }
    }

    private func parse(_ value: String) throws -> DeepLink? {
        DeepLink(url: try XCTUnwrap(URL(string: value)))
    }
}
