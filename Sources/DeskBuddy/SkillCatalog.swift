import Foundation

/// Bundled definitions only. Metadata can narrow permissions but cannot register a tool.
struct SkillDefinition: Sendable {
    static let investment = "investment-analysis"
    static let brief = "daily-brief"
    static let ids = [investment, brief] + LocalSkill.allCases.map { $0.rawValue }
    static let localModels = [BrainSession.localAlias, BrainSession.thinkingAlias, "qwen3:14b"]
    let id: String
    let instructions: String
    let suggested: String
    let tools: [String]

    enum Invalid: Error { case header, permission, model, missing }

    var label: String {
        switch id {
        case Self.brief: return "Tổng hợp hôm nay · @brief"
        case Self.investment: return "Phân tích đầu tư"
        case "list_tasks": return "Danh sách công việc"
        case "get_saved_calendar": return "Lịch đã lưu"
        case "add_task": return "Tạo nhắc việc"
        default: return id
        }
    }

    var choices: [String] { id == Self.investment ? ModelRouter.choices : Self.localModels }
    var modelKey: String {
        id == Self.investment ? ModelRouter.Category.investment.key : "deskbuddy.skill.model." + id
    }
    var disabledKey: String { "deskbuddy.skill.disabled." + id }

    func enabled(_ defaults: UserDefaults = .standard) -> Bool { !defaults.bool(forKey: disabledKey) }
    func selected(_ defaults: UserDefaults = .standard) -> String {
        guard let value = defaults.string(forKey: modelKey), choices.contains(value) else { return suggested }
        return value
    }

    static func load(_ id: String) throws -> Self {
        guard ids.contains(id),
              let file = Bundle.module.url(forResource: "SKILL", withExtension: "md", subdirectory: "LocalSkills/" + id)
        else { throw Invalid.missing }
        return try parse(id, text: String(contentsOf: file, encoding: .utf8))
    }

    /// Supported front matter is deliberately limited to plain scalars and inline lists.
    static func parse(_ id: String, text: String) throws -> Self {
        guard ids.contains(id) else { throw Invalid.permission }
        let financial = id == investment
        let permitted = financial ? [] : (id == brief ? [LocalSkill.tasks.rawValue, LocalSkill.calendar.rawValue] : [id])
        var body = text.replacingOccurrences(of: "\r\n", with: "\n")
        var fields: [String:String] = [:]
        if body.hasPrefix("---\n") {
            let lines = body.components(separatedBy: "\n")
            guard let end = lines.dropFirst().firstIndex(of: "---") else { throw Invalid.header }
            for line in lines[1..<end] where !line.isEmpty {
                let pair = line.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                guard pair.count == 2, ["name","provider","model","allowed_tools"].contains(pair[0]),
                      fields[pair[0]] == nil, !pair[1].isEmpty else { throw Invalid.header }
                fields[pair[0]] = pair[1]
            }
            guard fields["name"] == id else { throw Invalid.header }
            body = lines.dropFirst(end + 1).joined(separator: "\n")
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.missing }
        let model = fields["model"] ?? (financial ? "opus" : BrainSession.localAlias)
        let provider = fields["provider"] ?? (financial ? "claude" : "ollama")
        guard (provider == "ollama" && localModels.contains(model) && (!financial || ModelRouter.choices.contains(model)))
                || (financial && provider == "claude" && ["opus", "sonnet"].contains(model))
        else { throw Invalid.model }
        if id == brief && fields["allowed_tools"] == nil { throw Invalid.permission }
        if let list = fields["allowed_tools"] {
            guard list.first == "[", list.last == "]" else { throw Invalid.header }
            let tools = list.dropFirst().dropLast().split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            guard tools == permitted else { throw Invalid.permission }
        }
        return Self(id: id, instructions: body, suggested: model, tools: permitted)
    }
}

extension SkillDefinition {
    /// A workflow cannot restore permissions removed from an individual tool.
    func authorizedTools(_ defaults: UserDefaults = .standard) throws -> [LocalSkill] {
        guard enabled(defaults) else { throw LocalCall.Problem.denied }
        return try tools.map { name in
            guard let skill = LocalSkill(rawValue: name),
                  let child = try? Self.load(name), child.enabled(defaults), child.tools == [name],
                  BrainPermissions.allowedTools.contains("mcp__deskbuddy"),
                  !BrainPermissions.disallowedTools.contains("mcp__deskbuddy__" + name)
            else { throw LocalCall.Problem.denied }
            return skill
        }
    }

    func briefCalls(now: Date, zone: TimeZone = .current, defaults: UserDefaults = .standard) throws -> [LocalCall] {
        guard id == Self.brief, try authorizedTools(defaults) == [.tasks, .calendar] else {
            throw LocalCall.Problem.denied
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: now)
        return [LocalCall(name: LocalSkill.tasks.rawValue, arguments: ["status":"active"]),
                LocalCall(name: LocalSkill.calendar.rawValue, arguments: ["from":day, "to":day])]
    }
}
