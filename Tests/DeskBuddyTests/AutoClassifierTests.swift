import XCTest
@testable import DeskBuddy

final class AutoClassifierTests: XCTestCase {
    func testRoutingRequiresInference() {
        for mode in [ModelRouter.auto, ModelRouter.only, BrainSession.localAlias, BrainSession.thinkingAlias] {
            XCTAssertTrue(AutoClassifier.needed("xin chào", mode: mode))
            guard case .block = ModelRouter.decide(typed: "xin chào", pasted: [], mode: mode)
            else { return XCTFail("Missing classification") }
            for intent in [AutoClassifier.Intent.teams, .market] {
                guard case .turn(let route, _) = ModelRouter.decide(typed: "test", pasted: [], mode: mode, intent: intent)
                else { return XCTFail() }
                XCTAssertEqual(route.fullLocalMCP, true)
                XCTAssertFalse(route.isCloud)
            }
        }
    }

    func testOrdinaryChatStreamsWithoutCatalog() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for mode in [ModelRouter.auto, ModelRouter.only, BrainSession.localAlias] {
            guard case .turn(let route, _) = ModelRouter.decide(typed: "test", pasted: [], mode: mode,
                defaults: defaults, intent: .general) else { return XCTFail() }
            XCTAssertFalse(route.isCloud)
            XCTAssertNotEqual(route.fullLocalMCP, true)
            XCTAssertEqual(route.allowedSkills, [])
        }
    }

    func testRecoveryAndPrivacy() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func route(_ text: String, _ mode: String) throws -> ModelRoute {
            guard case .turn(let route, _) = ModelRouter.decide(typed: text, pasted: [], mode: mode,
                                                               defaults: defaults, intent: .fallback)
            else { throw LocalCall.Problem.invalid }
            return route
        }
        XCTAssertEqual(try route("example", ModelRouter.auto).skill, "auto-recovery")
        XCTAssertFalse(try route("Teams", ModelRouter.auto).isCloud)
        XCTAssertFalse(try route("example", ModelRouter.only).isCloud)
        let result = AutoClassifier.learn(#"{"answer":"OK","intent":"market"}"#, prompt: "Example", defaults: defaults)
        XCTAssertEqual(result, "OK")
        XCTAssertEqual(AutoClassifier.recalled("example", defaults: defaults), .market)
        XCTAssertTrue(AutoClassifier.needed("example", mode: ModelRouter.auto))
        XCTAssertNil(AutoClassifier.recalled("other", defaults: defaults))
    }

    @MainActor
    func testTeamsRetryAndTypedArguments() async throws {
        var catalog = LocalCatalog()
        let tools = try MCPManager.catalog("deskbuddy") { _ in
            ["tools":[["name":"read_teams_today","inputSchema":["type":"object"]] as [String:Any]]]
        }
        try catalog.add(MCPManager.bundled, tools: tools)
        var replies = [
            #"{"done":true,"message":{"content":"No access"}}"#,
            #"{"done":true,"message":{"tool_calls":[{"function":{"name":"read_teams_today","arguments":{"since":"2026-12-11","skip":["A"],"include_muted":false}}}]}}"#,
            #"{"done":true,"message":{"content":"OK"}}"#
        ]
        var calls = [String]()
        let answer = try await catalog.run("xem chat hôm thứ 6", history: [], client: OllamaClient(),
            guide: "", intent: "teams", trace: nil, infer: { _ in
                guard !replies.isEmpty else { throw LocalAgent.LoopFailure.limit }
                return Data(replies.removeFirst().utf8)
            }, execute: { entry, data in
                let args = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
                XCTAssertEqual(args["skip"] as? [String], ["A"])
                XCTAssertEqual(args["include_muted"] as? Bool, false)
                return "{}"
            }, record: { calls.append($0) }, done: {}, balances: { XCTFail(); return "" })
        XCTAssertEqual(answer, "OK")
        XCTAssertEqual(calls, ["read_teams_today"])
    }

    func testSecondaryStockSelectionAndRouting() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mixed = try JSONDecoder().decode(AutoClassifier.Result.self,
            from: Data(#"{"asksForStockPicks":true,"intent":"market"}"#.utf8))
        XCTAssertEqual(mixed.resolved, .investment)
        XCTAssertEqual(AutoClassifier.Result(intent: .market, asksForStockPicks: false).resolved, .market)
        XCTAssertEqual(AutoClassifier.Result(intent: .teams, asksForStockPicks: true).resolved, .teams)
        guard case .turn(let auto, _) = ModelRouter.decide(typed: "test", pasted: [], mode: ModelRouter.auto,
            defaults: defaults, intent: mixed.resolved),
              case .turn(let local, _) = ModelRouter.decide(typed: "test", pasted: [], mode: ModelRouter.only,
            defaults: defaults, intent: mixed.resolved) else { return XCTFail() }
        XCTAssertEqual(auto.model, "opus")
        XCTAssertEqual(auto.marketAccess, true)
        XCTAssertFalse(local.isCloud)
        XCTAssertNil(local.marketAccess)
    }

    func testOperationSeparatesTopicFromRequiredAction() throws {
        let feedback = AutoClassifier.Result(intent: .otherTool, asksForStockPicks: false, operation: .chat)
        XCTAssertEqual(feedback.resolved, .general)
        let rewrite = AutoClassifier.Result(intent: .teams, asksForStockPicks: false, operation: .rewrite)
        XCTAssertEqual(rewrite.resolved, .general)
        let mode = rewrite.routingMode(ModelRouter.auto, hasReference: true)
        guard case .turn(let route, _) = ModelRouter.decide(typed: "test", pasted: [], mode: mode,
                                                           intent: rewrite.resolved) else { return XCTFail() }
        XCTAssertFalse(route.isCloud)
        XCTAssertNil(route.fullLocalMCP)
        let fresh = AutoClassifier.Result(intent: .teams, asksForStockPicks: false, followUp: true, operation: .task)
        XCTAssertEqual(fresh.resolved, .teams)
        XCTAssertEqual(fresh.routingMode(ModelRouter.auto, hasReference: true), ModelRouter.auto)
        XCTAssertEqual(AutoClassifier.Result(intent: .otherTool, asksForStockPicks: false, operation: .task).resolved, .otherTool)
    }

    func testMixedStockRequestAndChatConflicts() {
        for topic in [AutoClassifier.Intent.general, .market, .historicalMarket, .investment] {
            let mixed = AutoClassifier.Result(intent: topic, asksForStockPicks: true, followUp: true, operation: .rewrite)
            XCTAssertEqual(mixed.resolved, .investment)
            XCTAssertEqual(mixed.routingMode(ModelRouter.auto, hasReference: true), ModelRouter.auto)
        }
        for topic in [AutoClassifier.Intent.teams, .tasks, .calendar, .balance, .otherTool] {
            let privateRequest = AutoClassifier.Result(intent: topic, asksForStockPicks: true, operation: .task)
            XCTAssertEqual(privateRequest.resolved, topic)
        }
        let feedback = AutoClassifier.Result(intent: .reminder, asksForStockPicks: false,
                                             account: "PRIVATE", operation: .chat)
        XCTAssertEqual(feedback.resolved, .general)
        XCTAssertFalse(feedback.diagnostic.contains("PRIVATE"))
        XCTAssertTrue(feedback.diagnostic.contains("intent=reminder"))
        XCTAssertTrue(feedback.diagnostic.contains("resolved=general"))
        XCTAssertEqual(AutoClassifier.Result(intent: .reminder, asksForStockPicks: false, operation: .task).resolved, .reminder)
    }

    func testLiveIntent() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"] == BrainSession.localAlias
        else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL to the local classifier") }
        for (text, intent) in [("ê xem chat hôm thứ 6 có gì cần quan tâm không", AutoClassifier.Intent.teams),
                               ("còn lịch họp tuần sau sao ta ? với có hành động nào từ meeting tuần vừa rồi ko", .meetingReview),
                               ("thế thị trường tuần rồi cần để ý gì", .market),
                               ("Thế thị trường tuần trước thì sao? Có mã nào đáng quan tâm không?", .investment),
                               ("Chọn giúp vài cổ phiếu đáng theo dõi và tổng kết phiên hôm qua.", .investment),
                               ("Tổng kết thị trường tuần qua, không cần đề xuất cổ phiếu.", .market),
                               ("techcom còn nhiêu tiền đó ?", .balance),
                               ("Nhắc mình gửi báo cáo lúc 9 giờ sáng mai.", .reminder),
                               ("mà sao bạn trả lời chậm vậy", .general),
                               ("xin chào", .general), ("ủa sao lâu dợ", .general)] {
            let result = try await AutoClassifier.classifyTurn(text)
            XCTAssertEqual(result.resolved, intent, text + " · " + result.diagnostic)
        }
    }
}
