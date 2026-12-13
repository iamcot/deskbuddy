import Foundation

/// Một lượt trong khung chat (hiển thị).
struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: Equatable, Codable { case user, assistant }
    private(set) var id = UUID()
    let role: Role
    var text: String
    /// Các tool call trong lượt assistant này (hiện khối gập được).
    var toolCalls: [ToolCall]
    let time: Date
    /// true khi assistant còn đang stream (chưa xong result).
    var streaming: Bool
    /// Đường dẫn ảnh đính kèm (lượt user). Rỗng nếu không có.
    var imagePaths: [String]
    var route: ModelRoute?
    var localModel: String?
    var failed: Bool?
    // UI only. Never put this in text, tool details or Codable history.
    var sessionBalances: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, role, text, toolCalls, time, streaming, imagePaths, route, localModel, failed
    }

    var investmentSourceLabel: String? {
        guard role == .assistant, let route, route.isInvestment else { return nil }
        guard route.marketAccess == true else {
            return "Phân tích theo dữ liệu cung cấp · Không có giá trực tiếp"
        }
        // CloudTurn returns the audit only after the CLI exits.
        guard !streaming, failed != true else { return nil }
        if toolCalls.contains(where: { $0.status == .done }) {
            return "MyFin · Kiểm tra ngày dữ liệu"
        }
        if toolCalls.contains(where: { $0.status == .error }) {
            return "Không lấy được dữ liệu từ MyFin"
        }
        return "Chưa xác minh dữ liệu qua MyFin"
    }

    var localSourceLabel: String? {
        guard role == .assistant, !streaming, toolCalls.isEmpty, let route else { return nil }
        if route.skill == "mcp-inventory" { return "Đọc cấu hình trên máy" }
        return nil
    }

    mutating func finishRunningTools(_ status: ToolCall.Status) {
        for index in toolCalls.indices where toolCalls[index].status == .running {
            toolCalls[index].status = status
        }
    }

    init(role: Role, text: String = "", toolCalls: [ToolCall] = [],
         time: Date = Date(), streaming: Bool = false, imagePaths: [String] = []) {
        self.role = role; self.text = text; self.toolCalls = toolCalls
        self.time = time; self.streaming = streaming; self.imagePaths = imagePaths
    }
}

/// Một tool call hiện trong khối "N tool calls".
struct ToolCall: Identifiable, Equatable, Codable {
    private(set) var id = UUID()
    let name: String          // ListAgents, SendMessage, Read...
    var argSummary: String    // tóm tắt input: "to: web-app", "pattern: ..."
    var status: Status
    /// Nội dung chi tiết để hiện khối code/diff (Write: nội dung file; Edit: diff). nil nếu không có.
    var detail: Detail?

    enum Status: Equatable, Codable { case running, done, error }

    /// Chi tiết hiển thị dạng khối code dưới dòng tool.
    enum Detail: Equatable, Codable {
        case code(String)   // nội dung file (Write) hoặc đoạn code
        case diff(String)   // diff dạng +/- (Edit)
    }

    /// Nhãn gọn: SendMessage("web-app")
    var label: String {
        argSummary.isEmpty ? name : "\(name)(\(argSummary))"
    }
}
