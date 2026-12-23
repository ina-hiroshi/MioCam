import XCTest
import FirebaseFirestore
@testable import MioCam

final class PairingTests: XCTestCase {
    func testPairedMonitorDecodesMillisecondsAndNullableFields() throws {
        let monitor = try XCTUnwrap(PairedMonitor(dictionary: [
            "monitorUserId": "user", "displayName": "Name", "pairedAt": 1_500
        ]))
        XCTAssertEqual(monitor.id, "user")
        XCTAssertEqual(monitor.displayName, "Name")
        XCTAssertEqual(monitor.pairedAt, Date(timeIntervalSince1970: 1.5))

        let anonymous = try XCTUnwrap(PairedMonitor(dictionary: [
            "monitorUserId": "anonymous", "displayName": NSNull(), "pairedAt": NSNull()
        ]))
        XCTAssertNil(anonymous.displayName)
        XCTAssertNil(anonymous.pairedAt)
        XCTAssertNil(PairedMonitor(dictionary: [
            "monitorUserId": "user", "displayName": "Name", "pairedAt": "invalid"
        ]))
    }

    func testCameraDocumentNameTakesPriorityWhenNonEmpty() {
        let link = MonitorLinkModel(
            id: "link", monitorUserId: "user", cameraId: "camera", cameraDeviceName: "Link name",
            pairedAt: Timestamp(date: Date()), isActive: true
        )
        XCTAssertEqual(link.resolvedCameraName(deviceName: "Camera name"), "Camera name")
        XCTAssertEqual(link.resolvedCameraName(deviceName: ""), "Link name")
        XCTAssertEqual(link.resolvedCameraName(deviceName: nil), "Link name")
    }

    func testOnlyOlderSessionForSameUserAndDeviceIsReplaced() {
        let monitor = ConnectedMonitorInfo(
            id: "old", monitorUserId: "user", monitorDeviceId: "device",
            displayName: "Name", deviceName: "Phone"
        )
        XCTAssertFalse(monitor.isOlderSession(than: "new", monitorUserId: "user", monitorDeviceId: "other"))
        XCTAssertFalse(monitor.isOlderSession(than: "new", monitorUserId: "other", monitorDeviceId: "device"))
        XCTAssertFalse(monitor.isOlderSession(than: "old", monitorUserId: "user", monitorDeviceId: "device"))
        XCTAssertTrue(monitor.isOlderSession(than: "new", monitorUserId: "user", monitorDeviceId: "device"))
    }
}
