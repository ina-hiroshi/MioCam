import XCTest
@testable import MioCam

final class SoundEventPolicyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 0)

    func testSingleWindowDoesNotStartEvent() {
        var policy = SoundEventPolicy()
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start), [])
        XCTAssertEqual(policy.ingest([:], at: start.addingTimeInterval(1)), [])
        XCTAssertEqual(policy.ingest([.cry: 0.2], at: start.addingTimeInterval(2)), [])
    }

    func testTwoOfThreeWindowsStartOneContinuingEvent() {
        var policy = SoundEventPolicy()
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start), [])
        XCTAssertEqual(policy.ingest([:], at: start.addingTimeInterval(1)), [])
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start.addingTimeInterval(2)), [.cry])
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start.addingTimeInterval(40)), [])
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start.addingTimeInterval(80)), [])
    }

    func testSixtySecondsOfSilenceAllowsSecondEvent() {
        var policy = SoundEventPolicy()
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start), [])
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start.addingTimeInterval(1)), [.cry])
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start.addingTimeInterval(61)), [])
        XCTAssertEqual(policy.ingest([.cry: 0.9], at: start.addingTimeInterval(62)), [.cry])
    }

    func testKindsStartSeparateEvents() {
        var policy = SoundEventPolicy()
        XCTAssertEqual(policy.ingest([.cry: 0.9, .bark: 0.9], at: start), [])
        XCTAssertEqual(policy.ingest([.cry: 0.9, .meow: 0.9], at: start.addingTimeInterval(1)), [.cry])
        XCTAssertEqual(policy.ingest([.bark: 0.9, .meow: 0.9], at: start.addingTimeInterval(2)), [.bark, .meow])
    }
}
