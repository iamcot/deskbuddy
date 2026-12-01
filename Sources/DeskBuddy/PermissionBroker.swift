import Foundation

/// Một yêu cầu quyền đang chờ user trả lời (hiện thành thẻ trong chat).
struct PermissionAsk: Identifiable, Equatable, Sendable {
    let id: String
    let toolName: String
    /// Mô tả ngắn: lệnh Bash, đường dẫn file… (không chứa nội dung file).
    let summary: String
    /// Quy tắc sẽ lưu nếu user bấm "Luôn cho phép".
    let rule: PermissionRule
    let askedAt: Date
}

/// Nhận `permission.ask` từ MCP (qua socket), hỏi user trong chat, trả quyết định.
/// Chạy trên queue riêng của socket (không phải AX queue), chặn tối đa `timeout`.
final class PermissionBroker: @unchecked Sendable {
    static let shared = PermissionBroker()

    enum Decision: Sendable { case allowOnce, allowAlways, deny }

    /// Gọi trên main khi có yêu cầu mới / khi yêu cầu kết thúc. AppDelegate nối vào AppModel.
    var onAsk: (@MainActor @Sendable (PermissionAsk) -> Void)?
    var onResolved: (@MainActor @Sendable (String) -> Void)?

    let timeout: TimeInterval = 120

    private let lock = NSLock()
    private var semaphores: [String: DispatchSemaphore] = [:]
    private var decisions: [String: Decision] = [:]

    /// Handler của method `permission.ask`. params: tool_name, input, tool_use_id.
    func ask(params: [String: Any]) -> [String: Any] {
        let toolName = params["tool_name"] as? String ?? "?"
        let input = params["input"] as? [String: Any] ?? [:]

        if PermissionRuleStore.shared.isAllowed(toolName: toolName, input: input) {
            DiagLog.write("permission", "auto-allow by rule: \(toolName)")
            return allow(input)
        }

        let id = UUID().uuidString
        let ask = PermissionAsk(
            id: id, toolName: toolName,
            summary: Self.summarize(toolName: toolName, input: input),
            rule: PermissionRule.from(toolName: toolName, input: input),
            askedAt: Date())
        let sem = DispatchSemaphore(value: 0)
        lock.lock(); semaphores[id] = sem; lock.unlock()
        DiagLog.write("permission", "ask \(id.prefix(8)) tool=\(toolName)")

        let onAsk = self.onAsk
        Task { @MainActor in onAsk?(ask) }

        let timedOut = sem.wait(timeout: .now() + timeout) == .timedOut
        lock.lock()
        let decision = decisions.removeValue(forKey: id)
        semaphores.removeValue(forKey: id)
        lock.unlock()

        let onResolved = self.onResolved
        Task { @MainActor in onResolved?(id) }

        switch (timedOut, decision) {
        case (_, .allowOnce?):
            DiagLog.write("permission", "allow once \(id.prefix(8))")
            return allow(input)
        case (_, .allowAlways?):
            PermissionRuleStore.shared.add(ask.rule)
            DiagLog.write("permission", "allow always \(id.prefix(8)) rule=\(ask.rule.label)")
            return allow(input)
        case (true, nil):
            DiagLog.write("permission", "timeout \(id.prefix(8)) tool=\(toolName)")
            return deny("Người dùng chưa trả lời yêu cầu quyền trong \(Int(timeout))s. Hãy nói ngắn gọn bạn cần làm gì và để họ thử lại.")
        default:
            DiagLog.write("permission", "deny \(id.prefix(8)) tool=\(toolName)")
            return deny("Người dùng đã từ chối quyền dùng \(toolName). Đừng thử cách khác để vượt qua; hỏi họ muốn làm thế nào.")
        }
    }

    /// Gọi từ UI (thẻ trong chat hoặc bubble).
    func decide(_ id: String, _ decision: Decision) {
        lock.lock()
        let sem = semaphores[id]
        if sem != nil { decisions[id] = decision }
        lock.unlock()
        sem?.signal()
    }

    private func allow(_ input: [String: Any]) -> [String: Any] {
        ["behavior": "allow", "updatedInput": input]
    }

    private func deny(_ message: String) -> [String: Any] {
        ["behavior": "deny", "message": message]
    }

    static func summarize(toolName: String, input: [String: Any]) -> String {
        for key in ["command", "file_path", "path", "url", "pattern", "to"] {
            if let v = input[key] as? String, !v.isEmpty {
                return v.count > 200 ? String(v.prefix(200)) + "…" : v
            }
        }
        return ""
    }
}
