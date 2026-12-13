import Foundation

struct ModelRoute: Codable, Equatable, Sendable {
    let model: String
    let provider: String
    let skill: String
    let reason: String
    var allowedSkills: [String]? = nil
    var isInvestment: Bool { skill == SkillDefinition.investment }
    var isCloud: Bool { provider == "Claude CLI" }
    var label: String { provider + " · " + model }
}

enum ModelRouter {
    static let auto = "auto"
    static let only = "local-only"
    static let choices = [BrainSession.localAlias, BrainSession.thinkingAlias, "opus", "sonnet"]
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
            if self == .investment, let definition = try? SkillDefinition.load(SkillDefinition.investment) {
                return definition.selected(defaults)
            }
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
        [auto, only, BrainSession.localAlias, BrainSession.thinkingAlias].contains(mode)
    }

    static func sensitive(_ text: String) -> Bool {
        ["teams", "biên bản", "transcript", "phụ đề", "cuộc họp", "meeting notes", "meeting transcript"]
            .contains { text.localizedCaseInsensitiveContains($0) }
    }

    /// Only typed text can request an override. Pasted chips never participate in classification.
    static func decide(typed: String, pasted: [String], mode: String,
                       defaults: UserDefaults = .standard) -> Decision {
        let first = typed.prefix { !$0.isWhitespace }
        let tag = String(first).lowercased()
        if tag == "@myfin" {
            guard pasted.isEmpty, typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == tag else {
                return .block("Gõ riêng @myfin để xem số dư theo sổ.")
            }
            return .turn(ModelRoute(model: "MCP", provider: "DeskBuddy", skill: "myfin-balances",
                                    reason: "Số dư theo sổ MyFin"), tag)
        }
        if tag == "@brief" {
            guard pasted.isEmpty, typed.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .block("Dùng riêng @brief để xem lịch hôm nay và việc đang mở.")
            }
            guard let brief = try? SkillDefinition.load(SkillDefinition.brief),
                  (try? brief.authorizedTools(defaults)) != nil else {
                return .block("Cần bật Tổng hợp hôm nay, Danh sách công việc và Lịch đã lưu trong Cài đặt → Skills.")
            }
            let model = mode == auto ? brief.selected(defaults) :
                (mode == BrainSession.thinkingAlias ? mode : BrainSession.localAlias)
            return .turn(ModelRoute(model: model, provider: "Ollama", skill: brief.id,
                                    reason: "Tổng hợp hôm nay · chỉ đọc", allowedSkills: brief.tools), "@brief")
        }
        let explicit = ["@opus","@sonnet","@local","@codex"].contains(tag)
        if !explicit && !localRuntime(mode) { return .fixed }
        if tag == "@codex" { return .block("Codex chưa có adapter trong DeskBuddy.") }
        let question = explicit ? String(typed.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines) : typed
        if explicit && question.isEmpty { return .block("Nhập câu hỏi sau tên model.") }
        let prompt = (pasted + [question]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let t = question.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        let sensitive = Self.sensitive(prompt)
        let quoted = t.hasPrefix(">") || t.hasPrefix("\"") || t.hasPrefix("`")
        if !quoted && pasted.isEmpty && (!explicit || tag == "@local") &&
            has(["mcp"]) && has(["danh sách", "liệt kê", "mcp nào", "mcp gì", "list mcp", "mcp đang có"]) {
            return .turn(ModelRoute(model: "MCP", provider: "DeskBuddy", skill: "mcp-inventory",
                                    reason: "Cấu hình trên máy", allowedSkills: []), question)
        }
        let noPersonalTools = quoted || question.isEmpty || !pasted.isEmpty ||
            has(["tóm tắt", "summarize", "transcript", "biên bản", "dịch đoạn", "phụ đề"])
        if !noPersonalTools, !sensitive, BalanceLookup.matches(question),
           !has(["phân tích", "đầu tư", "định giá", "cổ phiếu"]) {
            guard !explicit || tag == "@local" else { return .block("Dùng @local để tra số dư MyFin.") }
            let model = !explicit && mode == BrainSession.thinkingAlias ? mode : BrainSession.localAlias
            return .turn(ModelRoute(model: model, provider: "Ollama", skill: BalanceLookup.skill,
                                    reason: "Tra số dư theo sổ MyFin", allowedSkills: []), question)
        }
        let candidates = quoted ? [] : LocalSkill.select(question)
        let category: Category
        if has(["báo cáo tài chính", "bctc", "phân tích mã cổ phiếu", "đầu tư", "cổ phiếu", "định giá", "phân tích tài chính", "investment", "stock analysis"]) ||
            (has(["phân tích", "đánh giá"]) && question.range(of: #"\b[A-Z]{3,5}\b"#, options: .regularExpression) != nil) {
            category = .investment
        } else if has(["nghiên cứu chuyên sâu", "deep research", "nghiên cứu chi tiết"]) {
            category = .research
        } else {
            category = .general
        }
        let finance = category == .investment && !quoted && candidates.isEmpty
        let ids = finance ? [SkillDefinition.investment] : candidates.map { $0.rawValue }
        var definitions: [SkillDefinition] = []
        for id in ids {
            guard let definition = try? SkillDefinition.load(id) else {
                return .block("Skill không hợp lệ: " + id)
            }
            guard definition.enabled(defaults) else {
                return .block("Skill đang tắt: " + definition.label + ". Mở Cài đặt → Skills để bật.")
            }
            definitions.append(definition)
        }
        let local = BrainSession.localAlias
        var model = mode == BrainSession.thinkingAlias ? mode : local
        var reason = "Model cố định"
        if explicit {
            model = tag == "@local" ? local : String(tag.dropFirst())
            reason = "Chỉ định \(tag) cho lượt này"
        } else if mode == auto {
            if sensitive || question.isEmpty || quoted {
                reason = "Dữ liệu nội bộ"
            } else if let first = definitions.first {
                model = first.selected(defaults)
                reason = "Auto · " + first.label
            } else {
                model = category.selection(defaults)
                reason = "Auto · " + category.rawValue
            }
        }
        let isCloud = !SkillDefinition.localModels.contains(model)
        if isCloud && !candidates.isEmpty {
            return .block("Skill task, lịch và nhắc việc chỉ dùng local. Hãy chọn @local.")
        }
        if isCloud && (mode == only || sensitive) {
            return .block("Chính sách chỉ local. Hãy dùng @local hoặc bỏ yêu cầu cloud.")
        }
        var route = ModelRoute(model: model, provider: isCloud ? "Claude CLI" : "Ollama",
            skill: definitions.first?.id ?? category.rawValue,
            reason: reason)
        // Hints above choose provider preferences only. The model gets all enabled
        // local capabilities for ordinary typed chat, never documents or cloud turns.
        let noTools = route.isCloud || finance || noPersonalTools
        route.allowedSkills = noTools ? [] : LocalSkill.allCases.compactMap { skill in
            guard let definition = try? SkillDefinition.load(skill.rawValue),
                  (try? definition.authorizedTools(defaults)) == [skill] else { return nil }
            return skill.rawValue
        }
        return .turn(route, prompt)
    }
}
