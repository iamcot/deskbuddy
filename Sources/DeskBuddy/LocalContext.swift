import Foundation

enum LocalContext {
    /// Conservative byte budget for an 8K window. Leave space for reply and chat template.
    static func history(_ messages: [ChatMessage], prompt: String, budget: Int = 6000) -> [[String: String]] {
        var remaining = budget - prompt.utf8.count
        var result: [[String: String]] = []
        if let summary = messages.first, summary.role == .assistant, summary.text.hasPrefix("📋"),
           summary.text.utf8.count + 64 <= remaining / 3 {
            result.append(["role": "assistant", "content": summary.text])
            remaining -= summary.text.utf8.count + 64
        }
        var recent: [[String: String]] = []
        for (question, answer) in zip(messages, messages.dropFirst()).reversed() {
            guard question.role == .user, answer.role == .assistant,
                  !question.streaming, !answer.streaming, answer.failed != true,
                  question.imagePaths.isEmpty, !question.text.isEmpty, !answer.text.isEmpty else { continue }
            let size = question.text.utf8.count + answer.text.utf8.count + 128
            guard size <= remaining else { break }
            remaining -= size
            recent.append(["role":"assistant", "content":answer.text])
            recent.append(["role":"user", "content":question.text])
        }
        return result + Array(recent.reversed())
    }
}
