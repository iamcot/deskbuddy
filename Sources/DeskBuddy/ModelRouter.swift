import Foundation

struct ModelRoute: Codable, Equatable, Sendable {
    let model: String
    let provider: String
    let skill: String
    let reason: String
    var allowedSkills: [String]? = nil
    var isCloud: Bool { provider == "Claude CLI" }
    var label: String { provider + " · " + model }
}

enum ModelRouter {
    static let auto = "auto"
    static let only = "local-only"
    static let choices = [BrainSession.localAlias, "opus", "sonnet"]
    enum Category: String, CaseIterable {
        case investment = "Đầu tư"
        case research = "Nghiên cứu"
        case general = "Chat mặc định"
        var key: String { "deskbuddy.route." + String(describing: self) }
        var standard: String {
            switch self {
            case .investment: return "opus"
            case .research: return "sonnet"
            case .general: return BrainSession.localAlias
            }
        }
        func selection(_ defaults: UserDefaults = .standard) -> String {
            guard let value = defaults.string(forKey: key), ModelRouter.choices.contains(value) else { return standard }
            return value
        }
    }

    enum Decision: Equatable {
        case fixed
        case block(String)
        case turn(ModelRoute, String)
    }

    static func localRuntime(_ mode: String) -> Bool {
        [auto, only, BrainSession.localAlias].contains(mode)
    }

    /// Only typed text can request an override. Pasted chips never participate in classification.
    static func decide(typed: String, pasted: [String], mode: String,
                       defaults: UserDefaults = .standard) -> Decision {
        let first = typed.prefix { !$0.isWhitespace }
        let tag = String(first).lowercased()
        let explicit = ["@opus","@sonnet","@local","@codex"].contains(tag)
        if !explicit && !localRuntime(mode) { return .fixed }
        if tag == "@codex" { return .block("Codex chưa có adapter trong DeskBuddy.") }
        let question = explicit ? String(typed.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines) : typed
        if explicit && question.isEmpty { return .block("Nhập câu hỏi sau tên model.") }
        let prompt = (pasted + [question]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let t = question.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        let sensitive = ["teams", "biên bản", "transcript", "phụ đề", "cuộc họp", "meeting notes", "meeting transcript"]
            .contains { prompt.localizedCaseInsensitiveContains($0) }
        let skills = LocalSkill.select(question)
        let category: Category
        if has(["đầu tư", "cổ phiếu", "định giá", "phân tích tài chính", "investment", "stock analysis"]) ||
            (has(["phân tích", "đánh giá"]) && question.range(of: #"\b[A-Z]{3,5}\b"#, options: .regularExpression) != nil) {
            category = .investment
        } else if has(["nghiên cứu chuyên sâu", "deep research", "nghiên cứu chi tiết"]) {
            category = .research
        } else {
            category = .general
        }
        let local = BrainSession.localAlias
        var model = local
        var reason = "Model cố định"
        if explicit {
            model = tag == "@local" ? local : String(tag.dropFirst())
            reason = "Chỉ định \(tag) cho lượt này"
        } else if mode == auto {
            if sensitive || !skills.isEmpty || question.isEmpty || t.hasPrefix(">") || t.hasPrefix("\"") || t.hasPrefix("`") {
                reason = "Dữ liệu hoặc công cụ nội bộ"
            } else {
                model = category.selection(defaults)
                reason = "Auto · " + category.rawValue
            }
        }
        if model != local && (mode == only || sensitive) {
            return .block("Chính sách chỉ local. Hãy dùng @local hoặc bỏ yêu cầu cloud.")
        }
        var route = ModelRoute(model: model, provider: model == local ? "Ollama" : "Claude CLI",
            skill: model == local ? (skills.first?.rawValue ?? category.rawValue) : category.rawValue,
            reason: reason)
        route.allowedSkills = route.isCloud ? [] : skills.map { $0.rawValue }
        return .turn(route, prompt)
    }
}
