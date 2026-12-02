import XCTest
@testable import DeskBuddy

/// Skin bạch tuộc: số session trên bảng tên + giấy trên xúc tu (docs/OCTOPUS.md).
final class SessionDisplayTests: XCTestCase {
    func testPlateText() {
        XCTAssertNil(SessionDisplay.plateText(count: 0))
        XCTAssertEqual(SessionDisplay.plateText(count: 1), "1")
        XCTAssertEqual(SessionDisplay.plateText(count: 8), "8")
        XCTAssertEqual(SessionDisplay.plateText(count: 9), "8+")
    }

    func testPaperCount() {
        XCTAssertEqual(SessionDisplay.paperCount(count: 3, anchors: 8), 3)
        XCTAssertEqual(SessionDisplay.paperCount(count: 12, anchors: 8), 8)
        XCTAssertEqual(SessionDisplay.paperCount(count: 5, anchors: 4), 4)
        XCTAssertEqual(SessionDisplay.paperCount(count: 0, anchors: 8), 0)
    }

    func testFreeAnchorsSkipsHandSlot() {
        let a = [(0.2, 0.75), (0.8, 0.76), (0.57, 0.94)]
        let f = SessionDisplay.freeAnchors(a, reserved: (0.84, 0.8))
        XCTAssertEqual(f.count, 2)
        XCTAssertEqual(f[1].0, 0.57, accuracy: 1e-9)   // giữ thứ tự, tờ thứ 2 sang giữa đáy
        XCTAssertEqual(SessionDisplay.freeAnchors(a, reserved: nil).count, 3)
    }

    func testPaperOrderPutsWaitingFirst() {
        let o = SessionDisplay.paperOrder([.idle, .working, .waitingForUser, .stale, .working])
        XCTAssertEqual(o, [.waitingForUser, .stale, .working, .working, .idle])
    }

    func testStacksLeftAndRight() {
        let a = [(0.2, 0.75), (0.8, 0.76), (0.57, 0.94)]
        let st = SessionDisplay.stackPoints(a)
        XCTAssertEqual(st.count, 2)
        XCTAssertEqual(st[0].0, 0.2, accuracy: 1e-9)
        XCTAssertEqual(st[1].0, 0.8, accuracy: 1e-9)
        // còn một bên (bên kia cầm ly) → một xấp
        XCTAssertEqual(SessionDisplay.stackPoints([(0.2, 0.75), (0.3, 0.9)]).count, 1)
    }

    func testStackLayoutAlternatesAndCaps() {
        let l = SessionDisplay.stackLayout(count: 12, stacks: [(0.2, 0.75), (0.8, 0.76)])
        XCTAssertEqual(l.count, 8)                       // 2 xấp × 4 tờ
        XCTAssertLessThan(l[0].x, 0.5); XCTAssertGreaterThan(l[1].x, 0.5)
        XCTAssertEqual(l[2].depth, 1)
        XCTAssertLessThan(l[2].x, l[0].x)                // tờ sau lệch ra ngoài
        XCTAssertLessThan(l[2].y, l[0].y)                // và lên trên
        XCTAssertEqual(SessionDisplay.stackLayout(count: 9, stacks: [(0.2, 0.75)]).count, 4)
    }

    func testPixelFontHasAllGlyphs() {
        for ch in "0123456789+" { XCTAssertEqual(PixelFont.glyphs[ch]?.count, 5, "\(ch)") }
        XCTAssertEqual(PixelFont.width(of: "8+"), 7)
    }

    func testParsePlatesAndPapers() throws {
        let json = """
        {"cell": 256,
         "badgeAnchors": {"idle": [[0.5, 0.6]]},
         "plates": {"idle": [[0.4, 0.55, 0.2, 0.1], [0.41, 0.56, 0.2, 0.1]]},
         "paperAnchors": {"idle": [[[0.1, 0.8], [0.9, 0.8]]]},
         "paper": {"scale": 0.2, "pivot": [0.5, 0.9]}}
        """
        let m = try XCTUnwrap(SpriteSheetMeta.parse(Data(json.utf8)))
        XCTAssertTrue(m.usesPlate)
        XCTAssertEqual(m.plate(state: "idle", frame: 1), PlateRect(x: 0.41, y: 0.56, w: 0.2, h: 0.1))
        // frame thiếu → frame gần nhất; state thiếu → idle
        XCTAssertEqual(m.plate(state: "idle", frame: 3), PlateRect(x: 0.41, y: 0.56, w: 0.2, h: 0.1))
        XCTAssertEqual(m.plate(state: "walk", frame: 0), PlateRect(x: 0.4, y: 0.55, w: 0.2, h: 0.1))
        XCTAssertEqual(m.paperAnchors(state: "idle", frame: 2).count, 2)
        XCTAssertEqual(m.paperScale, 0.2, accuracy: 1e-9)
        XCTAssertEqual(m.paperPivot.1, 0.9, accuracy: 1e-9)
    }

    func testCrabJsonHasNoPlate() throws {
        let json = #"{"cell": 237, "badgeAnchors": {"idle": [[0.57, 0.21]]}}"#
        let m = try XCTUnwrap(SpriteSheetMeta.parse(Data(json.utf8)))
        XCTAssertFalse(m.usesPlate)
        XCTAssertNil(m.plate(state: "idle", frame: 0))
    }

    func testPlateRectMirrorsWhenFlipped() {
        let r = PlateRect(x: 0.1, y: 0.5, w: 0.2, h: 0.1)
        let a = MascotGeometry(size: 100, padding: 0, flipped: false).plateRect(r)
        let b = MascotGeometry(size: 100, padding: 0, flipped: true).plateRect(r)
        XCTAssertEqual(a.minX, 10, accuracy: 1e-9)
        XCTAssertEqual(b.minX, 70, accuracy: 1e-9)
        XCTAssertEqual(b.minY, 50, accuracy: 1e-9)
        XCTAssertEqual(b.width, 20, accuracy: 1e-9)
    }
}
