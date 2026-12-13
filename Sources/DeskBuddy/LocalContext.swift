import Foundation

enum LocalContext {
    struct Reference: Sendable {
        let question: String
        let topic: String
        var balance: Bool { topic == "balance" }
    }

    // Only adjacent, completed local turns. Classifier never receives assistant output.
    static func reference(_ messages: [ChatMessage]) -> Reference? {
        guard let answer = messages.last, let question = messages.dropLast().last,
              eligible(question, answer), let route = question.route else { return nil }
        let topic: String
        if answer.sessionBalances != nil || route.skill == BalanceLookup.skill || route.skill == "myfin-balances" {
            topic = "balance"
        } else if let skill = LocalSkill(rawValue: route.skill) {
            switch skill {
            case .tasks: topic = "tasks"
            case .calendar: topic = "calendar"
            case .reminder: topic = "reminder"
            }
        } else {
            topic = route.skill.contains("/") ? route.skill : (AutoClassifier.Intent(rawValue: route.skill)?.rawValue ?? "otherTool")
        }
        var text = String(question.text.prefix(240))
        if route.contextScope == .followUp, messages.count >= 4 {
            let older = messages[messages.count - 4]
            let reply = messages[messages.count - 3]
            if eligible(older, reply), text.count < 180 {
                text = String(older.text.prefix(239 - text.count)) + "\n" + text
            }
        }
        return Reference(question: text, topic: topic)
    }

    private static func eligible(_ question: ChatMessage, _ answer: ChatMessage) -> Bool {
        guard let route = question.route, !route.isCloud, !route.isInvestment,
              route.contextScope != .isolated, answer.route?.isCloud != true else { return false }
        return question.role == .user && answer.role == .assistant &&
            !question.streaming && !answer.streaming && answer.failed != true &&
            question.imagePaths.isEmpty && !question.text.isEmpty && !answer.text.isEmpty
    }

    /// Conservative byte budget for an 8K window. Leave space for reply and chat template.
    static func history(_ messages: [ChatMessage], prompt: String, budget: Int = 6000,
                        scope: ModelRoute.ContextScope? = nil) -> [[String: String]] {
        guard scope != .isolated, scope != .fresh else { return [] }
        var remaining = budget - prompt.utf8.count
        var result: [[String: String]] = []
        if scope == nil, let summary = messages.first, summary.role == .assistant, summary.text.hasPrefix("📋"),
           summary.text.utf8.count + 64 <= remaining / 3 {
            result.append(["role": "assistant", "content": summary.text])
            remaining -= summary.text.utf8.count + 64
        }
        var recent: [[String: String]] = []
        for (question, answer) in zip(messages, messages.dropFirst()).reversed() {
            if scope == .followUp {
                if question.role == .assistant && answer.role == .user { continue }
                guard eligible(question, answer), recent.count < 6 else { break }
            }
            guard question.role == .user, answer.role == .assistant,
                  !question.streaming, !answer.streaming, answer.failed != true,
                  question.imagePaths.isEmpty, !question.text.isEmpty, !answer.text.isEmpty else { continue }
            let available = remaining - question.text.utf8.count - 128
            var reply = answer.text
            if reply.utf8.count > available {
                guard scope == .followUp, recent.isEmpty, available >= 256 else { break }
                let note = "\n[Trích đoạn câu trả lời trước]"
                var bytes = reply.utf8.prefix(available - note.utf8.count)
                while String(bytes: bytes, encoding: .utf8) == nil { bytes = bytes.dropLast() }
                reply = String(decoding: bytes, as: UTF8.self) + note
            }
            remaining = available - reply.utf8.count
            recent.append(["role":"assistant", "content":reply])
            recent.append(["role":"user", "content":question.text])
            if scope == .followUp && question.route?.contextScope != .followUp { break }
        }
        return result + Array(recent.reversed())
    }
}
