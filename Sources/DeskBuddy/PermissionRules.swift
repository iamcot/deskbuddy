import Foundation

// MARK: - Quyền cho bộ não
//
// Bộ não chạy `claude -p` nên không có ai bấm Allow trong terminal. Thay vào đó:
//  - Tool của chính app (`mcp__deskbuddy`) và vài tool cơ bản được cho phép sẵn
//    (`BrainPermissions.allowedTools`).
//  - Tool khác → claude gọi `mcp__deskbuddy__permission_prompt` → MCP hỏi app qua
//    socket (`permission.ask`) → chat hiện thẻ Cho phép / Luôn cho phép / Từ chối.
//  - "Luôn cho phép" lưu vào ~/.deskbuddy/permissions.json và có hiệu lực ngay
//    (app tự trả lời lần sau), KHÔNG cần restart phiên.

enum BrainPermissions {
    /// Tool cho phép sẵn. `mcp__deskbuddy` = mọi tool của server deskbuddy
    /// (tool của chính app, chỉ đọc/ghi dữ liệu của app), nên thêm tool MCP mới
    /// không bao giờ bị chặn nữa.
    static let allowedTools = [
        "Read", "Glob", "Grep", "Write", "Edit", "Bash",
        "ListAgents", "SendMessage",
        "mcp__deskbuddy",
    ]
    /// Bộ não không dùng tool web có sẵn của claude; dữ liệu ngoài đi qua tool MCP (của app hoặc extension).
    /// Cron của claude chỉ sống trong process hiện tại, mất khi app khởi động lại bộ não, nên cũng chặn.
    /// Nhắc việc và lịch định kỳ đi qua add_task của app.
    static let disallowedTools = ["WebFetch", "WebSearch", "CronCreate", "CronDelete", "CronList",
                                  "Edit(~/.deskbuddy/brain/**)", "Write(~/.deskbuddy/brain/**)"]
    /// Tool cho phép sẵn của bộ não, gồm tool đọc an toàn do extension khai báo (`allowedTools`
    /// trong `extensions/*/mcp.json`). Tool khác của extension vẫn phải hỏi.
    static func allowedToolsWithExtensions(root: URL = Extensions.rootURL) -> [String] {
        allowedTools + Extensions.mcp(root: root).allowedTools
    }
    /// Tool MCP mà claude gọi để hỏi quyền (xem DeskBuddyMCP `permission_prompt`).
    static let promptTool = "mcp__deskbuddy__permission_prompt"
}

/// Một quy tắc "luôn cho phép". Bash có thêm tiền tố lệnh (từ đầu tiên),
/// các tool khác chỉ theo tên.
struct PermissionRule: Codable, Equatable, Hashable {
    var tool: String
    var commandPrefix: String?

    var label: String {
        if let p = commandPrefix { return "\(tool)(\(p) …)" }
        return tool
    }

    /// Quy tắc sinh ra khi user bấm "Luôn cho phép" cho một lần gọi.
    static func from(toolName: String, input: [String: Any]) -> PermissionRule {
        if toolName == "Bash", let cmd = input["command"] as? String,
           let first = firstWord(cmd) {
            return PermissionRule(tool: toolName, commandPrefix: first)
        }
        return PermissionRule(tool: toolName, commandPrefix: nil)
    }

    func matches(toolName: String, input: [String: Any]) -> Bool {
        guard toolName == tool else { return false }
        guard let prefix = commandPrefix else { return true }
        guard let cmd = input["command"] as? String else { return false }
        // Lệnh ghép (;, &&, |, $( …) không bao giờ khớp tự động: phải hỏi lại.
        let risky = [";", "&&", "||", "|", "`", "$(", ">", "<", "\n"]
        if risky.contains(where: { cmd.contains($0) }) { return false }
        return Self.firstWord(cmd) == prefix
    }

    static func firstWord(_ cmd: String) -> String? {
        let w = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" }).first
        return w.map(String.init)
    }
}

/// Lưu các quy tắc "luôn cho phép" ở ~/.deskbuddy/permissions.json.
final class PermissionRuleStore: @unchecked Sendable {
    static let shared = PermissionRuleStore()

    private let url: URL
    private let lock = NSLock()
    private var rules: [PermissionRule] = []

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/permissions.json")
        load()
    }

    var all: [PermissionRule] {
        lock.lock(); defer { lock.unlock() }
        return rules
    }

    func isAllowed(toolName: String, input: [String: Any]) -> Bool {
        all.contains { $0.matches(toolName: toolName, input: input) }
    }

    func add(_ rule: PermissionRule) {
        lock.lock()
        if !rules.contains(rule) { rules.append(rule) }
        lock.unlock()
        save()
        DiagLog.write("permission", "rule added: \(rule.label)")
    }

    func remove(_ rule: PermissionRule) {
        lock.lock(); rules.removeAll { $0 == rule }; lock.unlock()
        save()
        DiagLog.write("permission", "rule removed: \(rule.label)")
    }

    func removeAll() {
        lock.lock(); rules.removeAll(); lock.unlock()
        save()
        DiagLog.write("permission", "all rules removed")
    }

    private func load() {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([PermissionRule].self, from: data) else { return }
        lock.lock(); rules = decoded; lock.unlock()
    }

    private func save() {
        let snapshot = all
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
