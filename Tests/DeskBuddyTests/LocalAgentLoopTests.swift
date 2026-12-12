import XCTest
@testable import DeskBuddy

final class LocalAgentLoopTests: XCTestCase {
    private static let tasks = #"{"done":true,"message":{"tool_calls":[{"function":{"name":"list_tasks","arguments":{}}}]}}"#
    private static let calendar = #"{"done":true,"message":{"tool_calls":[{"function":{"name":"get_saved_calendar","arguments":{"from":"2026-12-15","to":"2026-12-15"}}}]}}"#
    private static let write = #"{"done":true,"message":{"tool_calls":[{"function":{"name":"add_task","arguments":{"title":"test","deadline":"2030-01-01T09:00:00+07:00"}}}]}}"#
    private static let answer = #"{"done":true,"message":{"content":"Kết quả"}}"#

    @MainActor
    func testTwoReadsThenAnswer() async throws {
        var replies = [Self.tasks, Self.calendar, Self.answer]
        var calls = [LocalCall]()
        let result = try await LocalAgent.run("Việc và lịch", history: [], client: OllamaClient(),
            skills: LocalSkill.allCases, infer: { data in
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                XCTAssertEqual(messages.filter { $0["role"] as? String == "tool" }.count, calls.count)
                if !calls.isEmpty {
                    let tools = try XCTUnwrap(json["tools"] as? [[String: Any]])
                    XCTAssertFalse(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "add_task" })
                    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("SKIPPED_ROW"))
                }
                guard !replies.isEmpty else { throw LocalAgent.LoopFailure.limit }
                return Data(replies.removeFirst().utf8)
            }, read: { call in
                if call.name == "list_tasks" {
                    XCTAssertEqual(call.arguments["status"], "active")
                    return #"[{"status":"skipped","title":"SKIPPED_ROW"}]"#
                }
                return "[]"
            }, record: { calls.append($0) })
        XCTAssertEqual(calls.map { $0.name }, ["list_tasks", "get_saved_calendar"])
        XCTAssertTrue(result.contains("Kết quả"))
    }

    @MainActor
    func testBatchValidationBeforeReading() async throws {
        let raw = #"{"done":true,"message":{"tool_calls":[{"function":{"name":"list_tasks","arguments":{}}},{"function":{"name":"foreign","arguments":{}}}]}}"#
        do {
            _ = try await LocalAgent.run("Xem việc", history: [], client: OllamaClient(), skills: [.tasks],
                infer: { _ in Data(raw.utf8) }, read: { _ in XCTFail(); return "[]" }, record: { _ in XCTFail() })
            XCTFail("Unknown tool must stop the batch")
        } catch LocalCall.Problem.denied {}
    }

    @MainActor
    func testNoToolAndMissingTime() async throws {
        for reply in [Self.answer, Self.write] {
            let result = try await LocalAgent.run("Nhắc mình gọi mẹ", history: [], client: OllamaClient(),
                skills: LocalSkill.allCases, infer: { _ in Data(reply.utf8) },
                read: { _ in XCTFail(); return "" }, record: { _ in XCTFail() })
            XCTAssertTrue(result.contains(reply == Self.answer ? "Kết quả" : "mấy giờ"))
        }
    }

    @MainActor
    func testRepeatAndWriteAfterReadStopBeforeExecution() async throws {
        for next in [Self.tasks, Self.write] {
            var count = 0
            do {
                _ = try await LocalAgent.run("Xem việc lúc 9h", history: [], client: OllamaClient(),
                    skills: LocalSkill.allCases, infer: { _ in Data((count == 0 ? Self.tasks : next).utf8) },
                    read: { _ in "[]" }, record: { _ in count += 1 })
                XCTFail("Unexpected completion")
            } catch LocalAgent.LoopFailure.repeated { XCTAssertEqual(next, Self.tasks) }
              catch LocalAgent.LoopFailure.mixedWrite { XCTAssertEqual(next, Self.write) }
            XCTAssertEqual(count, 1)
        }
    }
}
