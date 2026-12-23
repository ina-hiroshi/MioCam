import XCTest
@testable import MioCam

final class CareTimelineTests: XCTestCase {
    private let end = Date(timeIntervalSince1970: 50_000)

    private func event(_ secondsAgo: TimeInterval, _ kind: WidgetVoice) -> WidgetEvent {
        WidgetEvent(kind: kind, at: end.addingTimeInterval(-secondsAgo))
    }

    func testFiltersAndClampsTheTwelveHourWindow() {
        let events = [
            event(-1, .meow), event(0, .bark), event(21_600, .cry),
            event(43_200, .meow), event(43_201, .bark)
        ]
        XCTAssertEqual(CareTimeline.peaks(events: events, endingAt: end, width: 120, halfWidth: 9), [
            .init(center: 9, kind: .meow), .init(center: 60, kind: .cry), .init(center: 111, kind: .bark)
        ])
    }

    func testOverlappingPeaksMergeAndKeepTheHigherCryShape() {
        let events = [event(15_000, .meow), event(24_000, .cry), event(30_000, .bark), event(0, .meow)]
        let peaks = CareTimeline.peaks(events: events, endingAt: end, width: 100, halfWidth: 11)
        XCTAssertEqual(peaks.map(\.kind), [.cry, .meow])
        XCTAssertEqual(peaks.count, 2)
        XCTAssertEqual(peaks.last?.center, 89)
    }

    func testSmallWidgetKeepsTheSamplePeaksSeparate() {
        let peaks = CareTimeline.peaks(
            events: [event(133 * 60, .cry), event(29 * 60, .cry)],
            endingAt: end, width: 130, halfWidth: 5.85, trailingClearance: 5
        )
        XCTAssertEqual(peaks.count, 2)
    }

    func testLatestPeakEndsBeforeTheCurrentTimeDot() {
        let peaks = CareTimeline.peaks(
            events: [event(0, .cry)], endingAt: end, width: 130,
            halfWidth: 6, trailingClearance: 5
        )
        XCTAssertEqual(peaks, [.init(center: 119, kind: .cry)])
    }

    func testNoPeaksWhenThereIsNoRoomOrNoEvents() {
        XCTAssertTrue(CareTimeline.peaks(events: [event(0, .cry)], endingAt: end, width: 10, halfWidth: 9).isEmpty)
        XCTAssertTrue(CareTimeline.peaks(events: [], endingAt: end, width: 120, halfWidth: 9).isEmpty)
    }
}
