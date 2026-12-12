import Foundation
import CryptoKit

/// Only the current user turn selects capabilities. Never route on transcripts or tool output.
enum LocalSkill: String, Sendable, CaseIterable {
    case tasks = "list_tasks"
    case calendar = "get_saved_calendar"
    case reminder = "add_task"

    static func select(_ text: String) -> [LocalSkill] {
        let t = text.lowercased()
        func has(_ terms: [String]) -> Bool { terms.contains { t.contains($0) } }
        if has(["tóm tắt", "summarize", "transcript", "biên bản", "dịch đoạn"]) { return [] }
        var skills: [LocalSkill] = []
        if has(["nhắc", "remind", "tạo task", "thêm task", "add task", "đặt báo thức"]) { skills.append(.reminder) }
        if has(["task", "tác vụ", "nhiệm vụ", "việc tồn", "việc dang dở", "việc cần", "công việc", "việc phải", "đầu việc", "todo", "việc gì", "việc nào", "việc chưa", "việc đang", "việc còn", "deadline"]) {
            skills.append(.tasks)
        }
        if BrainSession.toolHint(for: text)?.contains("list_teams_calendar") == true || has(["lịch", "calendar"]) {
            skills.append(.calendar)
        }
        return skills
    }

    func instructions() throws -> String {
        let definition = try SkillDefinition.load(rawValue)
        guard definition.enabled(), definition.tools == [rawValue] else { throw LocalCall.Problem.denied }
        return definition.instructions
    }

    var schema: [String: Any] {
        let detail: String
        let fields: [String: String]
        let requiredKeys: [String]
        switch self {
        case .tasks:
            detail = "Read existing DeskBuddy tasks. Default to active. Use all only for an explicit request for every status."
            fields = ["status": "active, done, skipped, or all"]
            requiredKeys = []
        case .calendar:
            detail = "Read saved Teams calendar only. Inclusive dates, at most 31 days."
            fields = ["from":"yyyy-MM-dd", "to":"yyyy-MM-dd"]
            requiredKeys = ["from", "to"]
        case .reminder:
            detail = "Propose one reminder only if requested explicitly with an unambiguous future time. Never guess missing times."
            fields = ["title":"Short task title", "deadline":"ISO8601 including seconds and local UTC offset"]
            requiredKeys = ["title", "deadline"]
        }
        var properties = fields.mapValues { ["type":"string", "description":$0] as [String: Any] }
        if self == .tasks { properties["status"]?["enum"] = ["active","done","skipped","all"] }
        let parameters: [String: Any] = ["type":"object", "properties":properties, "required":requiredKeys, "additionalProperties":false]
        let function: [String: Any] = ["name":rawValue, "description":detail, "parameters":parameters]
        return ["type":"function", "function":function]
    }
}

struct LocalCall: Codable, Sendable, Equatable {
    /// The bundled MCP uses omission for all. The model-facing schema defaults to active.
    func normalized() -> LocalCall {
        guard name == LocalSkill.tasks.rawValue else { return self }
        if arguments.isEmpty { return LocalCall(name: name, arguments: ["status":"active"]) }
        if arguments == ["status":"all"] { return LocalCall(name: name, arguments: [:]) }
        return self
    }

    let name: String
    let arguments: [String: String]
    enum Problem: Error { case denied, invalid, unavailable, ambiguous, unverified }

    func validated(for skills: [LocalSkill], now: Date = Date(), zone: TimeZone = .current) throws -> LocalSkill {
        guard let skill = LocalSkill(rawValue: name), skills.contains(skill),
              BrainPermissions.allowedTools.contains("mcp__deskbuddy"),
              !BrainPermissions.disallowedTools.contains("mcp__deskbuddy__" + name) else { throw Problem.denied }
        switch skill {
        case .tasks:
            guard arguments.isEmpty || (arguments.count == 1 && ["active","done","skipped"].contains(arguments["status"] ?? ""))
            else { throw Problem.invalid }
        case .calendar:
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = zone
            f.dateFormat = "yyyy-MM-dd"
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            guard arguments.count == 2, let a = arguments["from"], let b = arguments["to"],
                  let start = f.date(from: a), let end = f.date(from: b),
                  f.string(from: start) == a, f.string(from: end) == b,
                  start <= end, let distance = calendar.dateComponents([.day], from: start, to: end).day, distance <= 30 else { throw Problem.invalid }
        case .reminder:
            let f = ISO8601DateFormatter()
            f.timeZone = zone
            guard arguments.count == 2, let title = arguments["title"], (1...160).contains(title.count),
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.rangeOfCharacter(from: .controlCharacters) == nil,
                  let raw = arguments["deadline"], let date = f.date(from: raw), date > now,
                  f.string(from: date) == raw else { throw Problem.ambiguous }
        }
        return skill
    }

    /// Stable across retries, including a lost response after SQLite committed.
    var actionID: String {
        let title = (arguments["title"] ?? "").lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let value = (arguments["deadline"] ?? "") + "|" + title
        return "local-" + SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
