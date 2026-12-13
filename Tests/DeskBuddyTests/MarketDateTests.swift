import XCTest
@testable import DeskBuddy

final class MarketDateTests: XCTestCase {
    @MainActor
    func testLatestAndDatedSnapshot() async throws {
        let server = MCPManager.Server(name: "myfin", executable: URL(fileURLWithPath: "/dev/null"),
                                       arguments: [], environment: [:])
        let tools = try MCPManager.catalog("myfin") { _ in
            ["tools":[["name":"get_market_snapshot","inputSchema":["type":"object"]] as [String:Any]]]
        }
        var catalog = LocalCatalog()
        try catalog.add(server, tools: tools)
        for intent in ["market", "historicalMarket"] {
            let historical = intent == "historicalMarket"
            var summary = ""
            var count = 0
            _ = try await catalog.run("test", history: [], client: OllamaClient(), guide: "", intent: intent,
                trace: nil, infer: { payload in
                    count += 1
                    if count == 1 {
                        return Data(#"{"done":true,"message":{"tool_calls":[{"function":{"name":"mcp__myfin__get_market_snapshot","arguments":{"date":"2026-12-04"}}}]}}"#.utf8)
                    }
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String:Any])
                    let messages = try XCTUnwrap(body["messages"] as? [[String:Any]])
                    let calls = try XCTUnwrap(messages.dropLast().last?["tool_calls"] as? [[String:Any]])
                    let function = try XCTUnwrap(calls.first?["function"] as? [String:Any])
                    XCTAssertEqual((function["arguments"] as? [String:String])?["date"], historical ? "2026-12-04" : nil)
                    return Data(#"{"done":true,"message":{"content":"OK"}}"#.utf8)
                }, execute: { _, data in
                    let args = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:String])
                    XCTAssertEqual(args, historical ? ["date":"2026-12-04"] : [:])
                    return historical ? #"{"as_of":"2026-12-04"}"# : #"{"as_of":"2026-12-11"}"#
                }, snapshot: { summary = $0 }, record: { _ in }, done: {}, balances: { XCTFail(); return "" })
            XCTAssertEqual(summary, historical ? "2026-12-04 → 2026-12-04" : "mới nhất → 2026-12-11")
        }
    }

    func testStaleAndInvalidDates() {
        XCTAssertEqual(LocalCatalog.snapshotSummary([:], result: #"{"as_of":"2026-12-04","data_stale":true}"#),
                       "mới nhất → 2026-12-04 · dữ liệu cũ")
        XCTAssertEqual(LocalCatalog.snapshotSummary(["date":"private"], result: #"{"as_of":"sensitive"}"#),
                       "ngày khác → chưa rõ ngày")
    }

    func testLiveMarketPeriods() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"] == BrainSession.localAlias
        else { throw XCTSkip("Enable local classification") }
        let latest = try await AutoClassifier.classify("thị trường tuần trước sao ta")
        let dated = try await AutoClassifier.classify("Xem thị trường phiên 04/12/2026")
        XCTAssertEqual(latest, .market)
        XCTAssertEqual(dated, .historicalMarket)
    }
}
