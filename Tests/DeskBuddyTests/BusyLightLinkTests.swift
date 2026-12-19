import XCTest
@testable import DeskBuddy

final class BusyLightLinkTests: XCTestCase {
    func testMoodToLight() {
        XCTAssertEqual(BusyLightLink.light(for: .noSession), .free)
        XCTAssertEqual(BusyLightLink.light(for: .idle), .free)
        XCTAssertEqual(BusyLightLink.light(for: .working), .busy)
        XCTAssertEqual(BusyLightLink.light(for: .error), .busy)
        XCTAssertEqual(BusyLightLink.light(for: .attention), .waiting)
    }

    // Byte gửi xuống phải khớp firmware hardware/busylight (bl_state_t).
    func testWireValues() {
        XCTAssertEqual(BusyLightLink.Light.free.rawValue, 0)
        XCTAssertEqual(BusyLightLink.Light.busy.rawValue, 1)
        XCTAssertEqual(BusyLightLink.Light.waiting.rawValue, 2)
        XCTAssertEqual(BusyLightLink.Light.off.rawValue, 3)
    }
}
