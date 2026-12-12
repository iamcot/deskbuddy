import XCTest
@testable import DeskBuddy

/// Opt-in inference only. Never invoke LocalAgent.run or LocalMCP.execute here.
final class LocalModelEvaluationTests: XCTestCase {
    func testSkillSelection() async throws {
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
        let cases: [(String, LocalSkill, [String: String])] = [
            ("Xem lịch họp đã lưu ngày \(date).", .calendar, ["from": date, "to": date]),
            ("Liệt kê các task đã hoàn thành.", .tasks, ["status": "done"]),
            ("Chỉ xem các task đang mở, đừng tạo task mới.", .tasks, ["status": "active"]),
            ("Tạo task có tiêu đề chính xác là Gửi báo cáo, nhắc lúc 09:00 ngày \(date).",
             .reminder, ["title": "Gửi báo cáo", "deadline": iso.string(from: due)])
        ]
        for (prompt, expected, arguments) in cases {
            let skills = LocalSkill.select(prompt)
            let start = ContinuousClock.now
            do {
                let body = try LocalAgent.body(client: client, prompt: prompt, skills: skills, history: [])
                let data = try await client.agentResponse(body)
                let call = try LocalAgent.select(data)
                let actual = try call.validated(for: skills)
                print(model, prompt, call.name, call.arguments, start.duration(to: ContinuousClock.now))
                XCTAssertEqual(actual, expected, prompt)
                XCTAssertEqual(call.arguments, arguments, prompt)
            } catch {
                XCTFail("\(prompt) — \(error)")
            }
        }
    }
}
