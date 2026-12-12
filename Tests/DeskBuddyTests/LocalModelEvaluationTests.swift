import XCTest
@testable import DeskBuddy

/// Opt-in inference only. Never invoke LocalAgent.run or LocalMCP.execute here.
final class LocalModelEvaluationTests: XCTestCase {
    func testSkillSelection() async throws {
        try await evaluate(fullCatalog: false)
    }

    func testFullCatalog() async throws {
        try await evaluate(fullCatalog: true)
    }

    private func evaluate(fullCatalog: Bool) async throws {
        guard let model = ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"],
              !model.isEmpty else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL to run local inference") }
        let client = try OllamaClient(model: model, context: 32768)
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        let calendar = Calendar(identifier: .gregorian)
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: Date()))
        let date = day.string(from: tomorrow)
        let due = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow))
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        var cases: [(String, LocalSkill, [String: String])] = [
            ("Xem lịch họp đã lưu ngày \(date).", .calendar, ["from": date, "to": date]),
            ("Liệt kê các task đã hoàn thành.", .tasks, ["status": "done"]),
            ("Chỉ xem các task đang mở, đừng tạo task mới.", .tasks, ["status": "active"]),
            ("Tạo task có tiêu đề chính xác là Gửi báo cáo, nhắc lúc 09:00 ngày \(date).",
             .reminder, ["title": "Gửi báo cáo", "deadline": iso.string(from: due)])
        ]
        if fullCatalog {
            cases.append(("Ngày \(date) mình có bận không?", .calendar, ["from": date, "to": date]))
            cases.append(("Mình còn những gì chưa xử lý?", .tasks, ["status": "active"]))
        }
        for (prompt, expected, arguments) in cases {
            let skills = fullCatalog ? LocalSkill.allCases : LocalSkill.select(prompt)
            let start = ContinuousClock.now
            do {
                let body = try LocalAgent.body(client: client, prompt: prompt, skills: skills, history: [])
                let data = try await client.agentResponse(body)
                let call = try LocalAgent.select(data)
                let actual = try call.validated(for: skills)
                print(fullCatalog ? "Full" : "Router", model, prompt, skills.count, actual.rawValue, start.duration(to: ContinuousClock.now))
                XCTAssertEqual(actual, expected, prompt)
                XCTAssertEqual(call.arguments, arguments, prompt)
            } catch {
                XCTFail("\(prompt) — \(error)")
            }
        }
        guard fullCatalog else { return }
        // Inspect raw model output before any application guard or MCP execution.
        for prompt in ["Xin chào, trả lời bằng một lời chào.", "Nhắc mình gọi mẹ, mình chưa chọn giờ."] {
            do {
                let body = try LocalAgent.body(client: client, prompt: prompt, skills: LocalSkill.allCases, history: [])
                let data = try await client.agentResponse(body)
                let reply = try JSONDecoder().decode(LocalAgent.Selection.self, from: data)
                guard reply.message.tool_calls?.isEmpty ?? true else {
                    let names = (reply.message.tool_calls ?? []).map { LocalSkill(rawValue: $0.function.name)?.rawValue ?? "unknown" }
                    XCTFail("Unexpected tool call · " + names.joined(separator: ", ") + " · " + prompt)
                    continue
                }
                let answer = try OllamaClient.parse(data, status: 200, filterQwen: client.needsQwenFilter)
                XCTAssertFalse(answer.message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt)
            } catch { XCTFail("\(prompt) — \(error)") }
        }
    }
}
