import XCTest
@testable import DeskBuddy

final class MyFinTests: XCTestCase {
    func testExplicitCommandOnly() {
        guard case .turn(let route, let text) = ModelRouter.decide(typed: "@myfin", pasted: [], mode: ModelRouter.only)
        else { return XCTFail() }
        XCTAssertEqual(route.provider, "DeskBuddy")
        XCTAssertEqual(route.skill, "myfin-balances")
        XCTAssertEqual(text, "@myfin")
        XCTAssertNil(route.allowedSkills)
        guard case .block = ModelRouter.decide(typed: "@myfin", pasted: ["x"], mode: ModelRouter.only),
              case .block = ModelRouter.decide(typed: "@myfin add_transaction", pasted: [], mode: ModelRouter.auto)
        else { return XCTFail() }
    }

    func testBalanceProjectionAndErrors() throws {
        let raw = #"{"ok":true,"net_worth":{"accounts":[{"name":"Test","balance":-42}]},"month":"private"}"#
        let object = try JSONSerialization.jsonObject(with: Data(raw.utf8))
        let structured = try MCPManager.balanceText(["structuredContent": object])
        XCTAssertEqual(structured, "Test · -42 ₫")
        XCTAssertEqual(try MCPManager.balanceText(["content": [["type":"text", "text": raw]]]), structured)
        XCTAssertThrowsError(try MCPManager.balanceText(["isError": true, "structuredContent": object]))
        XCTAssertThrowsError(try MCPManager.balanceText(["structuredContent": ["ok": false, "net_worth": ["accounts": []]] as [String: Any]]))
        XCTAssertThrowsError(try MCPManager.balanceText(["content": [["text":"invalid"]]]))
    }
}
