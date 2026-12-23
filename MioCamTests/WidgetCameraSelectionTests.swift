import XCTest
@testable import MioCam

final class WidgetCameraSelectionTests: XCTestCase {
    private let snapshot = WidgetSnapshot.sample(at: Date())

    func testShowsTheLastViewedCameraWhenNoneIsChosen() {
        XCTAssertEqual(snapshot.cameraID(chosen: nil, lastViewed: "sample-living"), "sample-living")
    }

    func testChosenCameraTakesPriority() {
        XCTAssertEqual(snapshot.cameraID(chosen: "sample-bedroom", lastViewed: "sample-living"), "sample-bedroom")
    }

    func testFallsBackWhenTheLastViewedCameraIsGone() {
        XCTAssertNil(snapshot.cameraID(chosen: nil, lastViewed: "revoked"))
        XCTAssertNil(snapshot.cameraID(chosen: nil, lastViewed: nil))
    }
}
