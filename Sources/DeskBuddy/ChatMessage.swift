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

    init(role: Role, text: String = "", toolCalls: [ToolCall] = [],
         time: Date = Date(), streaming: Bool = false) {
        self.role = role; self.text = text; self.toolCalls = toolCalls
        self.time = time; self.streaming = streaming
    }
}

/// Một tool call hiện trong khối "N tool calls".
struct ToolCall: Identifiable, Equatable {
    let id = UUID()
    let name: String          // ListAgents, SendMessage, Read...
    let argSummary: String    // tóm tắt input: "to: web-app", "pattern: ..."
    var status: Status

    enum Status: Equatable { case running, done, error }

    /// Nhãn gọn: SendMessage("web-app")
    var label: String {
        argSummary.isEmpty ? name : "\(name)(\(argSummary))"
    }
}
