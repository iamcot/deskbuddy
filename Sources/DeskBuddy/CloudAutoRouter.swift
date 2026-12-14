import Foundation

/// Chọn model cho từng lượt của phiên Claude cố định (chế độ `ModelRouter.claudeAuto`).
/// Chỉ dùng luật chữ, không gọi model nào, nên không thêm thời gian chờ.
/// Chat thường dùng Haiku cho nhanh. Câu phân tích, tài chính, đầu tư dùng Opus. Câu hỏi tiếp ngắn ngay sau
/// một lượt Opus vẫn ở Opus. `@opus`, `@sonnet` hoặc `@haiku` ở đầu câu chọn tay cho lượt đó.
enum CloudAutoRouter {
    struct Pick: Equatable {
        let model: String
        let reason: String
        /// Câu gửi đi, đã bỏ thẻ chọn tay ở đầu nếu có.
        let text: String
    }

    static let haiku = "haiku"
    static let sonnet = "sonnet"
    static let opus = "opus"
    /// Model cho chat thường. Haiku nhanh và rẻ nhất.
    static let chat = haiku
    /// Thẻ chọn tay ở đầu câu.
    static let manualTags = ["@opus", "@sonnet", "@haiku"]
    /// Câu hỏi tiếp trong khoảng này sau lượt Opus vẫn dùng Opus.
    static let followUpWindow: TimeInterval = 600

    /// Cụm từ đã bỏ dấu, viết thường. So khớp nguyên từ.
    static let analysisPhrases = [
        "phan tich", "danh gia", "dinh gia", "so sanh", "du bao", "chien luoc", "tu van",
        "nen mua", "nen ban", "nam giu", "cat lo", "chot loi", "dau tu", "co phieu", "trai phieu",
        "chung chi quy", "danh muc", "bao cao tai chinh", "bctc", "loi nhuan", "doanh thu", "dong tien",
        "bien loi nhuan", "p/e", "p/b", "roe", "roa", "eps", "ebitda", "dcf", "co tuc", "gia muc tieu",
        "ke hoach tai chinh", "tai chinh ca nhan", "kien truc", "thiet ke he thong", "nghien cuu",
        "suy nghi ky", "phan tich sau",
        "analyze", "analyse", "analysis", "valuation", "invest", "investment", "portfolio", "stock",
        "stocks", "forecast", "compare", "comparison", "trade off", "tradeoff",
    ]
    static let tradeWords = ["mua", "ban", "gia", "gom", "chot", "muc tieu"]
    static let notTickers: Set<String> = ["SAP", "API", "USD", "VND", "CEO", "PDF", "SQL", "APP", "MCP", "LLM", "URL", "CSV"]
    static let chitChat = ["cam on", "thanks", "thank", "ok", "oke", "okay", "haha", "hihi", "chao", "bye", "tam biet", "tuyet"]
    static let followUpStarts = ["con ", "vay ", "the ", "neu ", "thi ", "sao ", "tai sao", "lieu ", "con ma", "what about", "and "]

    static func pick(_ text: String, lastOpus: Date?, now: Date = Date()) -> Pick {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = String(trimmed.prefix { !$0.isWhitespace }).lowercased()
        if manualTags.contains(first) {
            let rest = String(trimmed.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return Pick(model: String(first.dropFirst()), reason: "Chọn tay", text: rest)
        }
        let plain = normalize(trimmed)
        if let hit = analysisPhrases.first(where: { plain.contains(" " + $0 + " ") }) {
            return Pick(model: opus, reason: "Auto · phân tích (" + hit + ")", text: trimmed)
        }
        if let ticker = tickerTrade(trimmed, plain: plain) {
            return Pick(model: opus, reason: "Auto · cổ phiếu " + ticker, text: trimmed)
        }
        if let last = lastOpus, now.timeIntervalSince(last) < followUpWindow, followUp(trimmed, plain: plain) {
            return Pick(model: opus, reason: "Auto · hỏi tiếp phần phân tích", text: trimmed)
        }
        return Pick(model: chat, reason: "Auto · chat", text: trimmed)
    }

    /// Viết thường, bỏ dấu, đ thành d, chỉ giữ chữ, số và dấu `/`. Có khoảng trắng hai đầu để so nguyên từ.
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased().replacingOccurrences(of: "đ", with: "d")
        let folded = lowered.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
        let separators = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/")).inverted
        let words = folded.components(separatedBy: separators).filter { !$0.isEmpty }
        return " " + words.joined(separator: " ") + " "
    }

    /// Mã ba chữ in hoa đi cùng từ mua, bán, giá, ví dụ "HPG mua ở 25 được không".
    static func tickerTrade(_ text: String, plain: String) -> String? {
        guard tradeWords.contains(where: { plain.contains(" " + $0 + " ") }) else { return nil }
        let words = text.components(separatedBy: CharacterSet.letters.inverted)
        return words.first { word in
            word.count == 3 && word.allSatisfy({ $0.isASCII && $0.isUppercase }) && !notTickers.contains(word)
        }
    }

    static func followUp(_ text: String, plain: String) -> Bool {
        let words = plain.split(separator: " ")
        guard !words.isEmpty, words.count <= 25 else { return false }
        if words.count <= 4, chitChat.contains(where: { plain.contains(" " + $0 + " ") }) { return false }
        let head = String(plain.dropFirst())
        return text.contains("?") || followUpStarts.contains { head.hasPrefix($0) }
    }
}
