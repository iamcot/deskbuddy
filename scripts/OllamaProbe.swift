import Foundation

@main
struct OllamaProbe {
    static func main() async {
        let args = CommandLine.arguments
        let model = args.count > 1 ? args[1] : "qwen3:14b"
        let context = args.count > 2 ? Int(args[2]) ?? 0 : 8192
        do {
            let client = try OllamaClient(model: model, context: context)
            print("Model \(model), context \(context)")
            let clock = ContinuousClock()
            let start = clock.now
            let reply = try await client.chat("""
            Biên bản giả lập. Lan nhận gửi báo cáo vào thứ Sáu. Nhóm chưa chốt ngày phát hành.
            Tóm tắt bằng tiếng Việt, nêu người phụ trách, hạn và điều chưa quyết định.
            """)
            print("Tổng thời gian", start.duration(to: clock.now))
            if let speed = reply.tokensPerSecond { print("Token/s", speed) }
            print(reply.message.content)
        } catch {
            print("Ollama:", error)
            exit(1)
        }
    }
}
