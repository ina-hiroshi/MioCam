import Network
import XCTest
@testable import MioCam

final class LiveRecoveryPolicyTests: XCTestCase {
    private func action(online: Bool = true, connected: Bool = false, scheduled: Bool = false,
                        offlineMessage: Bool = false, stopped: Bool = false) -> LiveRecoveryPolicy.Action {
        LiveRecoveryPolicy.action(isOnline: online, isConnected: connected, isReconnectScheduled: scheduled,
                                  hasOfflineMessage: offlineMessage, hasStoppedRetrying: stopped)
    }

    func testOfflineCameraDoesNothing() {
        XCTAssertEqual(action(online: false, offlineMessage: true, stopped: true), .none)
    }

    func testReturnedCameraReconnects() {
        XCTAssertEqual(action(offlineMessage: true), .reconnect)
        XCTAssertEqual(action(offlineMessage: true, stopped: true), .reconnect)
    }

    func testConnectedOrScheduledSessionOnlyClearsMessage() {
        XCTAssertEqual(action(connected: true, offlineMessage: true), .clearOfflineMessage)
        XCTAssertEqual(action(scheduled: true, offlineMessage: true), .clearOfflineMessage)
        XCTAssertEqual(action(connected: true, stopped: true), .none)
        XCTAssertEqual(action(scheduled: true, stopped: true), .none)
    }

    func testStoppedSessionReconnectsWhenCameraIsSeen() {
        XCTAssertEqual(action(stopped: true), .reconnect)
        XCTAssertEqual(action(), .none)
    }

    func testPathChangeDetectsRecoveryOnSameInterface() {
        var detector = NetworkPathChangeDetector()
        XCTAssertFalse(detector.update(isSatisfied: false, interfaces: []))
        XCTAssertFalse(detector.update(isSatisfied: true, interfaces: [.wifi]))
        XCTAssertFalse(detector.update(isSatisfied: true, interfaces: [.wifi]))
        XCTAssertFalse(detector.update(isSatisfied: false, interfaces: []))
        XCTAssertTrue(detector.update(isSatisfied: true, interfaces: [.wifi]))
        XCTAssertFalse(detector.update(isSatisfied: true, interfaces: [.wifi]))
        XCTAssertTrue(detector.update(isSatisfied: true, interfaces: [.cellular]))
    }
}
