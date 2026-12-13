import Foundation

enum BalanceLookup {
    static let skill = "myfin-lookup"
    static let unavailable = "Chưa xác minh được số dư. Kiểm tra cấu hình MyFin hoặc thử @myfin."
}

extension BalanceLookup {
    /// Only the preceding short local question can disambiguate a correction.
    static func context(_ messages: [ChatMessage]) -> (question: String, balance: Bool)? {
        guard let answer = messages.last, answer.role == .assistant,
              !answer.streaming, answer.failed != true,
              let question = messages.dropLast().last, question.role == .user,
              question.imagePaths.isEmpty, question.text.count <= 240,
              let route = question.route, !route.isCloud else { return nil }
        let balance = answer.sessionBalances != nil || route.skill == skill
        guard balance || ["market", "historicalMarket", "otherTool"].contains(route.skill) else { return nil }
        return (question.text, balance)
    }

    static func matches(_ name: String, account: String) -> Bool {
        func normalized(_ value: String) -> String {
            value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
                .filter { $0.isLetter || $0.isNumber }
        }
        let target = normalized(account)
        return target.count >= 2 && normalized(name).contains(target)
    }
}
