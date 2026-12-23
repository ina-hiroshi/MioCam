import Foundation
import XCTest
@testable import MioCam

final class LiveSessionTests: XCTestCase {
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
