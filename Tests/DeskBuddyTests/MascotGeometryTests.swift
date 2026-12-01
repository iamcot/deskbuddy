import XCTest
@testable import DeskBuddy

/// DECISIONS §6: toạ độ 0–1 gốc trên trái, chỉ đổi sang pt qua MascotGeometry.
final class MascotGeometryTests: XCTestCase {
    func testRoundTrip() {
        for flipped in [false, true] {
            let g = MascotGeometry(size: 100, padding: 10, flipped: flipped)
            let p = NormPoint(0.25, 0.75)
            let back = g.toNorm(g.toView(p))
            XCTAssertEqual(back.x, 0.25, accuracy: 1e-9)
            XCTAssertEqual(back.y, 0.75, accuracy: 1e-9)
        }
    }

    func testFlipMirrorsX() {
        let g = MascotGeometry(size: 100, padding: 0, flipped: true)
        XCTAssertEqual(g.toView(NormPoint(0.2, 0.5)).x, 80, accuracy: 1e-9)
    }

    func testItemCenterPutsPivotOnSlot() {
        let g = MascotGeometry(size: 100, padding: 0, flipped: false)
        let c = g.itemCenter(slot: NormPoint(0.5, 0.2), pivot: NormPoint(0.5, 1.0), itemSize: CGSize(width: 40, height: 20))
        // pivot ở đáy giữa → tâm cao hơn slot nửa chiều cao
        XCTAssertEqual(c.x, 50, accuracy: 1e-9)
        XCTAssertEqual(c.y, 10, accuracy: 1e-9)
    }

    func testBadgeOrigin() {
        let g = MascotGeometry(size: 100, padding: 0, flipped: true)
        let o = g.badgeOrigin(anchor: NormPoint(0.6, 0.2), badgeSize: 20)
        XCTAssertEqual(o.x, 40 - 10, accuracy: 1e-9)
        XCTAssertEqual(o.y, 20 - 15, accuracy: 1e-9)
    }
}
