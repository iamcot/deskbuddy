import Foundation

/// Ephemeral diagnostics. Only closed sets of names, statuses, timings and counts.
@MainActor
final class LocalTurnTrace {
    enum Stage: String {
        case routing = "Định tuyến", chat = "Chờ chữ đầu tiên", inventory = "Đọc cấu hình"
        case ranking = "Chọn nhóm tool"
        case retrySelection = "Chọn lại nguồn đọc bằng JSON"
        case streaming = "Hiển thị phần còn lại"
        case balanceFallback = "Model trả chữ · app đề nghị finance_overview"
        case balanceProposal = "Model đề nghị finance_overview"
        case workflow = "Skill chọn nguồn đọc"
        case selection = "Model chọn tool", validation = "Kiểm tra tham số"
        case clarification = "Hỏi lại thời gian, chưa gọi MCP"
        case approval = "Chờ duyệt", execution = "Thực thi MCP", verification = "Xác minh ghi"
        case filtering = "Lọc dữ liệu", synthesis = "Model tổng hợp"
    }
    enum Outcome: String {
        case success = "Hoàn tất", failed = "Lỗi", cancelled = "Đã hủy", declined = "Không duyệt"
        case oversized = "Kết quả quá dài"
    }
    private let start: TimeInterval
    private var since: TimeInterval
    private var stage = Stage.routing
    private var rows: [String]
    private var finished = false

    init(model: String, skills: [LocalSkill], historyCount: Int, balanceOnly: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        start = now
        since = now
        let label = SkillDefinition.localModels.contains(model) ? model : "nội bộ"
        let tools = balanceOnly ? "finance_overview (cần duyệt)" : skills.map { $0.rawValue }.joined(separator: ", ")
        rows = ["Model · " + label, "Tin lịch sử · " + String(historyCount),
                "Tool được phép · " + (tools.isEmpty ? "không có" : tools)]
    }

    private func elapsed(_ from: TimeInterval) -> String {
        String(format: "%.0f ms", (ProcessInfo.processInfo.systemUptime - from) * 1000)
    }

    func advance(_ next: Stage) {
        guard !finished else { return }
        rows.append(stage.rawValue + " · " + elapsed(since))
        stage = next
        since = ProcessInfo.processInfo.systemUptime
    }

    func call(_ call: LocalCall, effective: Bool) {
        guard !finished else { return }
        let name = LocalSkill(rawValue: call.name)?.rawValue ?? "ngoài danh mục"
        var detail = ""
        if name == LocalSkill.tasks.rawValue {
            let status = call.arguments["status"] ?? "all"
            detail = " · " + (call.arguments.isEmpty && !effective ? "mặc định" : ["active", "done", "skipped", "all"].contains(status) ? status : "không hợp lệ")
        }
        rows.append((effective ? "Sau kiểm tra · " : "Đề xuất · ") + name + detail)
    }

    func selectionFailure(_ issue: LocalAgent.SelectionFailure) {
        guard !finished else { return }
        rows.append("Chọn tool · " + String(describing: issue))
    }

    func firstDelta() {
        guard stage == .chat, !finished else { return }
        DiagLog.write("brain", "Chat first delta · " + elapsed(start))
        advance(.streaming)
    }

    func request(count: Int, total: Int, bytes: Int, start: TimeInterval) {
        let line = "Ollama · \(count)/\(total) tool · \(bytes) B · " + elapsed(start)
        rows.append(line)
        DiagLog.write("brain", line)
    }

    func route(_ skill: String) {
        guard !finished else { return }
        if AutoClassifier.Intent(rawValue: skill) != nil || LocalSkill(rawValue: skill) != nil {
            rows.append("Nhóm yêu cầu · " + skill)
        }
    }

    func expanded(requested: Bool) {
        guard !finished else { return }
        rows.append(requested ? "Mở rộng · model yêu cầu thêm tool" : "Mở rộng · tool ngoài nhóm")
    }

    func catalog(_ count: Int) {
        if rows.indices.contains(2) { rows[2] = "Danh sách MCP · " + String(count) + " tool" }
    }

    func taskRows(_ data: String) {
        guard !finished, let list = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [[String: Any]] else { return }
        let counts = ["active", "skipped", "done"].map { status in
            status + "=" + String(list.filter { $0["status"] as? String == status }.count)
        }
        rows.append("MCP · " + counts.joined(separator: ", "))
    }

    func finish(_ outcome: Outcome) {
        guard !finished else { return }
        rows.append(stage.rawValue + " · " + elapsed(since))
        rows.append(outcome.rawValue + " · Tổng " + elapsed(start))
        finished = true
    }

    var report: String {
        (rows + (finished ? [] : ["Đang chạy · " + stage.rawValue])).joined(separator: "\n")
    }
}
