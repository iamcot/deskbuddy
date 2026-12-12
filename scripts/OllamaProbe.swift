import Foundation

@main
struct OllamaProbe {
    // Synthetic schemas only. Never dispatch the returned calls.
    static func checkTools(_ client: OllamaClient) async throws {
        let tools = [("list_tasks", "Liệt kê công việc"), ("get_saved_calendar", "Đọc lịch đã lưu")]
        let schemas: [[String: Any]] = tools.map { name, description in
            let parameters: [String: Any] = ["type": "object", "properties": [String: String]()]
            let function: [String: Any] = ["name": name, "description": description, "parameters": parameters]
            return ["type": "function", "function": function]
        }
        var passed = true
        for (prompt, expected) in [("Cho mình xem lịch họp đã lưu", "get_saved_calendar"),
                                   ("Mình còn những việc gì cần làm?", "list_tasks")] {
            guard let request = try client.request(prompt).httpBody,
                  var body = try JSONSerialization.jsonObject(with: request) as? [String: Any]
            else { throw OllamaClient.Failure.malformed }
            body["tools"] = schemas
            let payload = try JSONSerialization.data(withJSONObject: body)
            let start = ContinuousClock.now
            let data = try await client.agentResponse(payload)
            let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = response?["message"] as? [String: Any]
            let calls = message?["tool_calls"] as? [[String: Any]]
            let function = calls?.first?["function"] as? [String: Any]
            let ok = response?["done"] as? Bool == true && response?["done_reason"] as? String != "length"
                && calls?.count == 1 && function?["name"] as? String == expected
                && (function?["arguments"] as? [String: Any])?.isEmpty == true
            print(expected, ok ? "PASS" : "FAIL", start.duration(to: ContinuousClock.now))
            passed = passed && ok
        }
        if !passed { exit(1) }
    }

    static func main() async {
        let args = CommandLine.arguments
        let model = args.count > 1 ? args[1] : OllamaClient.defaultModel
        let context = args.count > 2 ? Int(args[2]) ?? 0 : 32768
        do {
            let client = try OllamaClient(model: model, context: context)
            print("Model \(model), context \(context)")
            let clock = ContinuousClock()
            let start = clock.now
            let reply = try await client.chat("""
            \(OllamaClient.evidenceRule)
            Trả lời bằng tiếng Việt đúng 3 dòng ngắn, không có tiêu đề hay ghi chú.
            Dòng 1 nêu người phụ trách và việc đã nhận. Dòng 2 nêu hạn. Dòng 3 nêu điều chưa quyết định.
            Biên bản giả lập. Lan nhận gửi báo cáo vào thứ Sáu. Nhóm chưa chốt ngày phát hành.
            """)
            print("Tổng thời gian", start.duration(to: clock.now))
            func report(_ label: String, _ ns: Double?) {
                if let ns { print(label, String(format: "%.3f s", ns / 1e9)) }
            }
            report("Nạp model", reply.load_duration)
            report("Đọc prompt", reply.prompt_eval_duration)
            report("Sinh token", reply.eval_duration)
            if let count = reply.prompt_eval_count { print("Token đầu vào", count) }
            if let count = reply.eval_count { print("Token sinh (gồm cả phần bị lọc)", count) }
            if let speed = reply.tokensPerSecond { print(String(format: "%.2f token/s", speed)) }
            print(reply.message.content)
            if args.dropFirst(3).contains("--tools") { try await checkTools(client) }
        } catch {
            print("Ollama:", error)
            exit(1)
        }
    }
}
