import XCTest
@testable import DeskBuddy

/// Opt-in inference only. Never invoke LocalAgent.run or LocalMCP.execute here.
final class LocalModelEvaluationTests: XCTestCase {
    private static let referenceTime = Date()

    func testSkillSelection() async throws {
        try await evaluate(fullCatalog: false)
    }

    func testFullCatalog() async throws {
        try await evaluate(fullCatalog: true)
    }

    func testFullCatalogReadPolicy() async throws {
        guard ProcessInfo.processInfo.environment["DESKBUDDY_COMPARE_POLICY"] == "1" else {
            throw XCTSkip("Optional comparison with explicit read policy")
        }
        try await evaluate(fullCatalog: true, compare: true)
    }

    private func evaluate(fullCatalog: Bool, compare: Bool = false) async throws {
        guard let model = ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_MODEL"],
              !model.isEmpty else { throw XCTSkip("Set DESKBUDDY_EVAL_MODEL to run local inference") }
        let client = try OllamaClient(model: model, context: 32768)
        let now = Self.referenceTime
        let label = compare ? "ReadPolicy" : (fullCatalog ? "Full" : "Router")
        func infer(_ prompt: String, _ skills: [LocalSkill]) async throws -> Data {
            let raw = try LocalAgent.body(client: client, prompt: prompt, skills: skills, history: [], now: now)
            var body = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
            var options = try XCTUnwrap(body["options"] as? [String: Any])
            options["seed"] = 42
            body["options"] = options
            if compare {
                var messages = try XCTUnwrap(body["messages"] as? [[String: String]])
                let system = try XCTUnwrap(messages.first?["content"])
                messages[0]["content"] = system + "\nFor personal data requests, use the matching read tool. Optional filters may be omitted. Never answer from memory. Only ask for missing required inputs. A reminder time is required only when creating a reminder."
                body["messages"] = messages
            }
            let payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let data = try await client.agentResponse(payload)
            if let reply = try? JSONDecoder().decode(LocalAgent.Selection.self, from: data) {
                let tools = (reply.message.tool_calls ?? []).map { LocalSkill(rawValue: $0.function.name)?.rawValue ?? "unknown" }
                print(label, prompt, "calls", tools, "textChars", reply.message.content?.count ?? 0)
            }
            return data
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        let calendar = Calendar(identifier: .gregorian)
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now))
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
            var skills = LocalSkill.allCases
            if !fullCatalog {
                let intent = try await AutoClassifier.classify(prompt)
                guard case .turn(let route, _) = AutoClassifier.decision(intent, typed: prompt, pasted: [], files: false),
                      let skill = LocalSkill(rawValue: route.skill) else { XCTFail(prompt); continue }
                skills = [skill]
            }
            let start = ContinuousClock.now
            do {
                let data = try await infer(prompt, skills)
                // Synthetic prompts only. Never print raw reasoning or personal chat in traces.
                let call: LocalCall
                do {
                    call = try LocalAgent.select(data)
                } catch LocalAgent.SelectionFailure.textOnly {
                    if ProcessInfo.processInfo.environment["DESKBUDDY_EVAL_PREVIEW"] == "1",
                       let answer = try? OllamaClient.parse(data, status: 200, filterQwen: true) {
                        let preview = String(answer.message.content.prefix(500))
                        print(label, "textOnly", String(reflecting: preview))
                    }
                    throw LocalAgent.SelectionFailure.textOnly
                }
                let actual = try call.validated(for: skills)
                print(label, model, prompt, skills.count, actual.rawValue, start.duration(to: ContinuousClock.now))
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
                let data = try await infer(prompt, LocalSkill.allCases)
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
