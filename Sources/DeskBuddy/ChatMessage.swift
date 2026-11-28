import Foundation

/// Một lượt trong khung chat (hiển thị).
struct ChatMessage: Identifiable, Equatable {
    enum Role: Equatable { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    /// Các tool call trong lượt assistant này (hiện khối gập được).
    var toolCalls: [ToolCall]
    let time: Date
    /// true khi assistant còn đang stream (chưa xong result).
    var streaming: Bool
    /// Đường dẫn ảnh đính kèm (lượt user). Rỗng nếu không có.
    var imagePaths: [String]

    init(role: Role, text: String = "", toolCalls: [ToolCall] = [],
         time: Date = Date(), streaming: Bool = false, imagePaths: [String] = []) {
        self.role = role; self.text = text; self.toolCalls = toolCalls
        self.time = time; self.streaming = streaming; self.imagePaths = imagePaths
    }
}

/// Một tool call hiện trong khối "N tool calls".
struct ToolCall: Identifiable, Equatable {
    let id = UUID()
    let name: String          // ListAgents, SendMessage, Read...
    let argSummary: String    // tóm tắt input: "to: web-app", "pattern: ..."
    var status: Status
    /// Nội dung chi tiết để hiện khối code/diff (Write: nội dung file; Edit: diff). nil nếu không có.
    var detail: Detail?

    enum Status: Equatable { case running, done, error }

    /// Chi tiết hiển thị dạng khối code dưới dòng tool.
    enum Detail: Equatable {
        case code(String)   // nội dung file (Write) hoặc đoạn code
        case diff(String)   // diff dạng +/- (Edit)
    }

    /// Nhãn gọn: SendMessage("web-app")
    var label: String {
        argSummary.isEmpty ? name : "\(name)(\(argSummary))"
    }
}
