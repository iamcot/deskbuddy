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

extension MyFinTests {
    @MainActor
    func testStandaloneProposal() async throws {
        let proposal = #"{"done":true,"message":{"tool_calls":[{"function":{"name":"finance_overview","arguments":{}}}]}}"#
        let answer = try await LocalAgent.run("Techcom còn bao nhiêu?", history: [], client: OllamaClient(),
            skills: LocalSkill.allCases, showBalances: { "Đã hủy" }, infer: { body in
                XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("finance_overview"))
                return Data(proposal.utf8)
            }, record: { _ in XCTFail() })
        XCTAssertEqual(answer, "Đã hủy")
        do {
            _ = try await LocalAgent.run("test", history: [], client: OllamaClient(),
                skills: LocalSkill.allCases, infer: { _ in Data(proposal.utf8) }, record: { _ in XCTFail() })
            XCTFail("Missing permission")
        } catch LocalCall.Problem.denied {}
    }

    // Only evaluate the model's proposal. Never launch MyFin or read personal data.
    func testBalanceSelection() async throws {
        guard let model = ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"], !model.isEmpty
        else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL") }
        let client = try OllamaClient(model: model, context: 32768)
        for (prompt, expected) in [("techcom còn nhiêu tiền đó ?", ["finance_overview"]),
                                   ("bank techcom đang dư nhiêu?", ["finance_overview"]),
                                   ("Tài khoản của mình còn bao nhiêu tiền?", ["finance_overview"]),
                                   ("Số dư khả dụng nghĩa là gì?", [])] {
            let intent = try await AutoClassifier.classify(prompt)
            XCTAssertEqual(intent == .balance, !expected.isEmpty)
            let skills = intent == .balance ? [] : LocalSkill.allCases
            let body = try LocalAgent.body(client: client, prompt: prompt, skills: skills,
                                           history: [], offerBalances: true)
            let data = try await client.agentResponse(body)
            let reply = try JSONDecoder().decode(LocalAgent.Selection.self, from: data)
            XCTAssertTrue(reply.done && reply.done_reason != "length")
            let calls = reply.message.tool_calls ?? []
            XCTAssertEqual(calls.map { $0.function.name }, expected, prompt)
            XCTAssertTrue(calls.allSatisfy { $0.function.arguments.isEmpty })
            if expected.isEmpty {
                XCTAssertFalse((reply.message.content ?? "").isEmpty)
            }
        }
    }
}

extension MyFinTests {
    func testLocalBalanceRouting() {
        for question in ["techcom còn nhiêu tiền đó ?", "bank techcom đang dư nhiêu?", "Số dư tài khoản của mình"] {
            guard case .turn(let route, _) = ModelRouter.decide(typed: question, pasted: [], mode: ModelRouter.auto, intent: .balance)
            else { return XCTFail(question) }
            XCTAssertEqual(route.skill, BalanceLookup.skill)
            XCTAssertEqual(route.provider, "Ollama")
            XCTAssertEqual(route.allowedSkills, [])
        }
        if case .turn(let route, _) = ModelRouter.decide(typed: "Xem số dư", pasted: ["data"], mode: ModelRouter.only, intent: .balance) {
            XCTAssertNotEqual(route.skill, BalanceLookup.skill)
        }
    }

    @MainActor
    func testUnverifiedTextNeverDisplayed() async throws {
        let question = "techcom còn nhiêu tiền đó ?"
        let result = try await LocalAgent.run(question, history: [], client: OllamaClient(), skills: [],
            balanceOnly: true, showBalances: { "Đã hủy" }, infer: { data in
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
                let tools = try XCTUnwrap(body["tools"] as? [[String:Any]])
                XCTAssertEqual(tools.count, 1)
                XCTAssertEqual((tools.first?["function"] as? [String:Any])?["name"] as? String, "finance_overview")
                return Data(#"{"done":true,"message":{"content":"Số dư hiện tại là 999999 đồng"}}"#.utf8)
            }, record: { _ in XCTFail() })
        XCTAssertEqual(result, "Đã hủy")
        let missing = try await LocalAgent.run(question, history: [], client: OllamaClient(), skills: [],
            balanceOnly: true, infer: { _ in XCTFail(); return Data() }, record: { _ in XCTFail() })
        XCTAssertEqual(missing, BalanceLookup.unavailable)
    }
}

extension MyFinTests {
    func testSessionBalancesExcludedFromPersistenceAndHistory() throws {
        let question = ChatMessage(role: .user, text: "@myfin")
        var reply = ChatMessage(role: .assistant, text: "MyFin")
        reply.sessionBalances = "PRIVATE_BALANCE_123"
        let data = try JSONEncoder().encode(reply)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_BALANCE_123"))
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: data).sessionBalances)
        let history = LocalContext.history([question, reply], prompt: "next")
        XCTAssertFalse(history.contains { $0["content"]?.contains("PRIVATE_BALANCE_123") == true })
    }
}
