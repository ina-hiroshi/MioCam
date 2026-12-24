import XCTest
@testable import MioCam

final class LiveSoundNoticeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100_000)

    func testNoEventHasNoNotice() {
        XCTAssertNil(SoundNoticeState.resolve(event: nil, now: now))
    }

    func testNewUntilSixtySeconds() {
        XCTAssertEqual(notice(secondsAgo: 59.9)?.isNew, true)
        XCTAssertEqual(notice(secondsAgo: 60)?.isNew, false)
    }

    func testTwelveHourBoundary() {
        XCTAssertEqual(notice(secondsAgo: 43_199)?.isNew, false)
        XCTAssertEqual(notice(secondsAgo: 43_200)?.isNew, false)
        XCTAssertNil(notice(secondsAgo: 43_201))
    }

    func testFutureEventIsTreatedAsNow() {
        let state = notice(secondsAgo: -120)
        XCTAssertEqual(state?.elapsed, 0)
        XCTAssertEqual(state?.isNew, true)
    }

    func testRelativeTimeUsesMinutesThenHours() {
        let ja = Locale(identifier: "ja")
        XCTAssertEqual(notice(secondsAgo: 5)?.relativeTime(locale: ja), "今")
        XCTAssertEqual(notice(secondsAgo: 5 * 60)?.relativeTime(locale: ja), "5分前")
        XCTAssertEqual(notice(secondsAgo: 150 * 60)?.relativeTime(locale: ja), "2時間前")
    }

    private func notice(secondsAgo: TimeInterval) -> SoundNoticeState? {
        let event = CareEvent(id: "event", cameraId: "camera", kind: .cry,
                              occurredAt: now.addingTimeInterval(-secondsAgo))
        return SoundNoticeState.resolve(event: event, now: now)
    }
}
