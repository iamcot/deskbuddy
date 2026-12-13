import XCTest
@testable import DeskBuddy

final class MarketBridgeTests: XCTestCase {
    func testInvestmentLabelWaitsForAudit() {
        var message = ChatMessage(role: .assistant, streaming: true)
        message.route = ModelRoute(model: "opus", provider: "Claude CLI", skill: SkillDefinition.investment,
                                   reason: "", marketAccess: true)
        XCTAssertNil(message.investmentSourceLabel)
        message.streaming = false
        XCTAssertEqual(message.investmentSourceLabel, "Chưa xác minh dữ liệu qua MyFin")
        message.toolCalls = [ToolCall(name: "mcp__myfin__get_screener", argSummary: "", status: .error)]
        XCTAssertEqual(message.investmentSourceLabel, "Không lấy được dữ liệu từ MyFin")
        message.toolCalls.append(ToolCall(name: "mcp__myfin__get_market_snapshot", argSummary: "", status: .done))
        XCTAssertEqual(message.investmentSourceLabel, "MyFin · Kiểm tra ngày dữ liệu")
        message.failed = true
        XCTAssertNil(message.investmentSourceLabel)
    }

    func testRouteScope() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func route(_ mode: String, _ intent: AutoClassifier.Intent, files: Bool = false,
                   pasted: [String] = []) throws -> ModelRoute {
            let decision = ModelRouter.decide(typed: "test", pasted: pasted, mode: mode, defaults: defaults,
                                              intent: intent, files: files)
            guard case .turn(let value, _) = decision else { throw MarketBridgeTestError.missingRoute }
            return value
        }
        let investment = try route(ModelRouter.auto, .investment)
        XCTAssertEqual(investment.model, "opus")
        XCTAssertEqual(investment.marketAccess, true)
        XCTAssertNil(investment.fullLocalMCP)
        XCTAssertNil(try route(ModelRouter.auto, .investment, files: true).marketAccess)
        XCTAssertNil(try route(ModelRouter.auto, .investment, pasted: ["report"]).marketAccess)
        XCTAssertNil(try route(ModelRouter.only, .investment).marketAccess)
        XCTAssertNil(try route(ModelRouter.auto, .market).marketAccess)
        XCTAssertNil(try route(ModelRouter.auto, .fallback).marketAccess)
    }
    private enum MarketBridgeTestError: Error { case missingRoute }

    func testMarketConfigDoesNotExposeSecrets() throws {
        let url = URL(fileURLWithPath: "/tmp/example")
        let server = MCPManager.Server(name: "myfin", executable: url, arguments: ["private-arg"],
                                       environment: ["SECRET":"sensitive-value"])
        let config = try MarketBridge.config(server: server, audit: url, executable: url)
        let flags = CloudTurn.arguments("opus", marketConfig: config)
        XCTAssertTrue(flags.contains("--strict-mcp-config"))
        XCTAssertTrue(flags.contains("dontAsk"))
        XCTAssertTrue(flags.contains(MarketBridge.aliases.joined(separator: ",")))
        XCTAssertFalse(flags.joined().contains("private-arg"))
        XCTAssertFalse(flags.joined().contains("sensitive-value"))
        XCTAssertEqual(Set(MarketBridge.tools), Set(["get_market_snapshot","get_symbol_analysis",
                                                     "get_signal_performance","get_screener"]))
        XCTAssertFalse(CloudTurn.arguments("opus").contains("--allowedTools"))
    }

    func testOnlySanitizedResultIsReturned() throws {
        let data = #"{"ok":true,"symbol":"ABC","in_watchlist":true,"nested":{"watchlist":["PRIVATE"]}}"#
        let raw = try JSONSerialization.jsonObject(with: Data(data.utf8))
        let sources: [[String:Any]] = [["structuredContent":raw], ["content":[["type":"text","text":data]]]]
        for source in sources {
            let result = try MarketBridge.result(source)
            let encoded = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
            XCTAssertFalse(encoded.contains("watchlist"))
            XCTAssertFalse(encoded.contains("PRIVATE"))
            XCTAssertTrue(encoded.contains("ABC"))
        }
        XCTAssertThrowsError(try MarketBridge.result(["structuredContent":["ok":false]]))
        XCTAssertThrowsError(try MarketBridge.result(["isError":true,"structuredContent":raw]))
    }

    func testLiveDiscoveryOnly() async throws {
        guard let path = ProcessInfo.processInfo.environment["DESKBUDDY_MARKET_BRIDGE"] else {
            throw XCTSkip("Opt in with DESKBUDDY_MARKET_BRIDGE pointing at the built DeskBuddy executable")
        }
        let myfin = try MCPManager.configured("myfin")
        let audit = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: audit)
        defer { try? FileManager.default.removeItem(at: audit) }
        let server = MCPManager.Server(name: "myfin", executable: URL(fileURLWithPath: path),
            arguments: [MarketBridge.flag, try MarketBridge.fingerprint(myfin), audit.path], environment: [:])
        let tools = try await MCPManager.discover(server)
        XCTAssertEqual(Set(tools.map { $0.id.name }), Set(MarketBridge.tools))
        XCTAssertTrue(try Data(contentsOf: audit).isEmpty)
    }
}
