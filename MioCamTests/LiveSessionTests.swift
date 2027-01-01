import Foundation
import XCTest
@testable import MioCam

final class LiveSessionTests: XCTestCase {
    func testTorchCanAlwaysBeTurnedOff() {
        let on = CameraControl(facing: .back, torch: true)
        XCTAssertTrue(on.canToggleTorch(available: false))
        XCTAssertTrue(on.canToggleTorch(available: nil))
        let off = CameraControl(facing: .back, torch: false)
        XCTAssertFalse(off.canToggleTorch(available: false))
        XCTAssertFalse(off.canToggleTorch(available: nil))
        XCTAssertTrue(off.canToggleTorch(available: true))
        XCTAssertFalse(CameraControl(facing: .front, torch: false).canToggleTorch(available: true))
    }
    func testMergesRecordsNewestFirstWithStableTiesAndNoDuplicates() {
        let first = event("same", camera: "a", time: 30)
        let tied = event("same", camera: "b", time: 30)
        let middle = event("middle", camera: "b", time: 20)
        let last = event("last", camera: "a", time: 10)

        XCTAssertEqual(MonitorViewModel.mergeRecords([[middle, tied], [], [last, first], [first]]),
                       [first, tied, middle, last])
        XCTAssertEqual(MonitorViewModel.mergeRecords([]), [])
    }

    private func event(_ id: String, camera: String, time: TimeInterval) -> CareEvent {
        CareEvent(id: id, cameraId: camera, kind: .cry, occurredAt: Date(timeIntervalSince1970: time))
    }
}
