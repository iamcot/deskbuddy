import XCTest
@testable import DeskBuddy

final class CloudAutoRouterTests: XCTestCase {
    func testHaikuFirstIncludingFollowUps() {
        for text in ["Chào", "Phân tích FPT", "HPG mua ở 25 được không", "còn rủi ro thì sao?"] {
            let pick = CloudAutoRouter.pick(text)
            XCTAssertEqual(pick.model, "haiku")
            XCTAssertTrue(pick.automatic)
            XCTAssertEqual(pick.text, text)
        }
    }

    func testManualAndForwarding() {
        for tag in CloudAutoRouter.manualTags {
            let pick = CloudAutoRouter.pick(tag + " câu hỏi")
            XCTAssertFalse(pick.automatic)
            XCTAssertEqual(pick.model, String(tag.dropFirst()))
            XCTAssertEqual(pick.text, "câu hỏi")
        }
        let marker = CloudAutoRouter.marker
        XCTAssertTrue(CloudAutoRouter.shouldForward(marker, eligible: true, usedTools: false))
        XCTAssertFalse(CloudAutoRouter.shouldForward(marker, eligible: false, usedTools: false))
        XCTAssertFalse(CloudAutoRouter.shouldForward(marker, eligible: true, usedTools: true))
        XCTAssertFalse(CloudAutoRouter.shouldForward("quote " + marker, eligible: true, usedTools: false))
        XCTAssertEqual(BrainSession.stripNowStamp(BrainSession.nowStamp() + "\n[buddy-auto]\nhello"), "hello")
    }

    func testDecodeControlResponse() throws {
        let line = #"{"type":"control_response","response":{"subtype":"error","request_id":"set-model-1","error":"unknown"}}"#
        let ev = try JSONDecoder().decode(BrainEvent.self, from: Data(line.utf8))
        XCTAssertEqual(ev.type, "control_response")
        XCTAssertEqual(ev.response?.subtype, "error")
        XCTAssertEqual(ev.response?.requestId, "set-model-1")
    }
}
