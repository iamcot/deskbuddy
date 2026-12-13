import XCTest
@testable import DeskBuddy

final class SkillPermissionTests: XCTestCase {
    func testBriefRouteAndRevocation() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let brief = try SkillDefinition.load(SkillDefinition.brief)
        let calendar = try SkillDefinition.load("get_saved_calendar")
        let tasks = try SkillDefinition.load("list_tasks")
        func decide(_ pasted: [String] = []) -> ModelRouter.Decision {
            ModelRouter.decide(typed: "@brief", pasted: pasted, mode: ModelRouter.only, defaults: defaults)
        }
        guard case .turn(let route, let text) = decide() else { return XCTFail() }
        XCTAssertFalse(route.isCloud)
        XCTAssertEqual(text, "@brief")
        XCTAssertEqual(route.allowedSkills, ["list_tasks", "get_saved_calendar"])
        guard case .block = decide(["create task"]) else { return XCTFail() }
        for skill in [brief, tasks, calendar] {
            defaults.set(true, forKey: skill.disabledKey)
            XCTAssertThrowsError(try brief.authorizedTools(defaults))
            guard case .block = decide() else { return XCTFail(skill.id) }
            defaults.removeObject(forKey: skill.disabledKey)
        }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 7 * 3600))
        let calls = try brief.briefCalls(now: Date(timeIntervalSince1970: 18 * 3600), zone: zone, defaults: defaults)
        XCTAssertEqual(calls[0].arguments, ["status":"active"])
        XCTAssertEqual(calls[1].arguments, ["from":"1970-01-02", "to":"1970-01-02"])
    }

    func testBriefCannotGrantWriteOrCloud() {
        for text in ["Missing permissions",
                     "---\nname: daily-brief\nallowed_tools: [list_tasks, add_task]\n---\nRead",
                     "---\nname: daily-brief\nallowed_tools: [list_tasks, get_saved_calendar]\nmodel: opus\n---\nRead"] {
            XCTAssertThrowsError(try SkillDefinition.parse(SkillDefinition.brief, text: text))
        }
    }

    func testToolStatusSurvivesLaterFailure() throws {
        var answer = ChatMessage(role: .assistant)
        answer.route = ModelRoute(model: BrainSession.localAlias, provider: "Ollama", skill: "chat", reason: "")
        XCTAssertEqual(answer.localSourceLabel, "Không gọi MCP trong lượt này")
        answer.toolCalls.append(ToolCall(name: "list_tasks", argSummary: "", status: .running))
        answer.finishRunningTools(.done)
        answer.toolCalls.append(ToolCall(name: "get_saved_calendar", argSummary: "", status: .running))
        answer.finishRunningTools(.error)
        let saved = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(answer))
        XCTAssertNil(saved.localSourceLabel)
        XCTAssertEqual(saved.toolCalls.map { $0.status }, [.done, .error])
    }

    @MainActor
    func testBriefUsesBothReadsBeforeOneSynthesis() async throws {
        var recorded: [String] = []
        var completed = 0
        var turns = 0
        _ = try await LocalAgent.run("@brief", history: [["role":"assistant","content":"PRIVATE_HISTORY"]],
            client: OllamaClient(), skills: [.tasks, .calendar], brief: true, didRead: { completed += 1 },
            infer: { data in
                turns += 1
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
                XCTAssertNil(body["tools"])
                XCTAssertEqual(messages.compactMap { $0["tool_name"] as? String }, ["list_tasks","get_saved_calendar"])
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_HISTORY"))
                return Data(#"{"done":true,"message":{"content":"Bản tin"}}"#.utf8)
            }, read: { _ in "[]" }, record: { recorded.append($0.name) })
        XCTAssertEqual(recorded, ["list_tasks", "get_saved_calendar"])
        XCTAssertEqual(completed, 2)
        XCTAssertEqual(turns, 1)
    }
}
