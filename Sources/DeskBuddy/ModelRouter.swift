import Foundation

struct ModelRoute: Codable, Equatable, Sendable {
    let model: String
    let provider: String
    var skill: String
    let reason: String
    var allowedSkills: [String]? = nil
    var fullLocalMCP: Bool? = nil
    var marketAccess: Bool? = nil
    enum ContextScope: String, Codable, Sendable { case fresh, followUp, isolated }
    var contextScope: ContextScope? = nil
    var isInvestment: Bool { skill == SkillDefinition.investment }
    var isCloud: Bool { provider == "Claude CLI" }
    var label: String { provider + " · " + model }
}

enum ModelRouter {
    static let auto = "auto"
    static let only = "local-only"
    /// Phiên Claude cố định, tự chọn Sonnet hay Opus theo từng lượt (CloudAutoRouter). Không cần Ollama.
    static let claudeAuto = "claude-auto"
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
                       defaults: UserDefaults = .standard, intent: AutoClassifier.Intent? = nil, files: Bool = false, selectedSkill: String? = nil) -> Decision {
        let first = typed.prefix { !$0.isWhitespace }
        let tag = String(first).lowercased()
        if tag == "@myfin" {
            guard pasted.isEmpty, typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == tag else {
                return .block("Gõ riêng @myfin để xem số dư theo sổ.")
            }
            return .turn(ModelRoute(model: "MCP", provider: "DeskBuddy", skill: "myfin-balances",
                                    reason: "Số dư theo sổ MyFin"), tag)
        }
        if mode == claudeAuto {
            // Không có model local. @opus, @sonnet và @haiku do BrainSession tách khi gửi.
            if ["@local", "@codex", "@brief"].contains(tag) {
                return .block("Chế độ Tự động Haiku/Opus không dùng model local. Hỏi thẳng bằng lời là được.")
            }
            if CloudAutoRouter.manualTags.contains(tag), typed.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .block("Nhập câu hỏi sau tên model.")
            }
            return .fixed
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
        guard let intent else { return .block("Chưa phân loại được yêu cầu.") }
        let override = explicit ? String(tag.dropFirst()) : nil
        let decision = AutoClassifier.decision(intent, typed: question, pasted: pasted, files: files,
                                       mode: mode, override: override, defaults: defaults)
        guard intent == .otherTool, let id = selectedSkill, id.contains("/"),
              case .turn(var route, let prompt) = decision, !route.isCloud, route.fullLocalMCP == true
        else { return decision }
        route.skill = id
        return .turn(route, prompt)
    }
}
