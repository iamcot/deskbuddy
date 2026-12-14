import XCTest
@testable import DeskBuddy

final class CloudAutoRouterTests: XCTestCase {
    private func model(_ text: String, lastOpus: Date? = nil) -> String {
        CloudAutoRouter.pick(text, lastOpus: lastOpus).model
    }

    func testChatGoesToSonnet() {
        XCTAssertEqual(model("Chào em, hôm nay thế nào"), "haiku")
        XCTAssertEqual(model("Nhắc anh 3h chiều họp với team SAP"), "haiku")
        XCTAssertEqual(model("viết giùm anh cái email xin nghỉ phép"), "haiku")
    }

    func testAnalysisGoesToOpus() {
        XCTAssertEqual(model("Phân tích giúp anh báo cáo tài chính quý 3 của FPT"), "opus")
        XCTAssertEqual(model("phan tich danh muc dau tu cua anh"), "opus")
        XCTAssertEqual(model("So sánh hai phương án kiến trúc này"), "opus")
        XCTAssertEqual(model("P/E của VNM bây giờ có rẻ không"), "opus")
        XCTAssertEqual(model("Analyze this valuation"), "opus")
    }

    func testTickerWithTradeWord() {
        XCTAssertEqual(model("HPG mua ở 25 được không"), "opus")
        XCTAssertEqual(model("SAP giá bao nhiêu"), "haiku")
    }

    func testManualTag() {
        let pick = CloudAutoRouter.pick("@opus viết bài thơ", lastOpus: nil)
        XCTAssertEqual(pick.model, "opus")
        XCTAssertEqual(pick.text, "viết bài thơ")
        XCTAssertEqual(model("@sonnet phân tích cổ phiếu"), "sonnet")
        XCTAssertEqual(model("@haiku phân tích cổ phiếu"), "haiku")
    }

    func testFollowUpStaysOnOpus() {
        let now = Date()
        XCTAssertEqual(CloudAutoRouter.pick("còn rủi ro thì sao?", lastOpus: now.addingTimeInterval(-60), now: now).model, "opus")
        XCTAssertEqual(CloudAutoRouter.pick("ok cảm ơn em", lastOpus: now.addingTimeInterval(-60), now: now).model, "haiku")
        XCTAssertEqual(CloudAutoRouter.pick("còn rủi ro thì sao?", lastOpus: now.addingTimeInterval(-3600), now: now).model, "haiku")
    }

    func testDecodeControlResponse() throws {
        let line = #"{"type":"control_response","response":{"subtype":"error","request_id":"set-model-1","error":"unknown"}}"#
        let ev = try JSONDecoder().decode(BrainEvent.self, from: Data(line.utf8))
        XCTAssertEqual(ev.type, "control_response")
        XCTAssertEqual(ev.response?.subtype, "error")
        XCTAssertEqual(ev.response?.requestId, "set-model-1")
    }
}
