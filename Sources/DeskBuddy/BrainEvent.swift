import Foundation

/// Một event đọc từ stdout của `claude -p --output-format stream-json`.
/// Chỉ decode trường cần dùng — bỏ qua phần thừa (giống SessionFile ở Phase 1).
///
/// Các `type` quan sát được thật (claude 2.1.332):
/// - system/init     → session_id, tools, messaging_socket_path
/// - system/hook_*   → bỏ qua (chỉ log)
/// - assistant       → message.content[] gồm text và/hoặc tool_use
/// - user            → message.content[] gồm tool_result (kết quả tool quay về)
/// - stream_event    → content_block_delta.text_delta (khi --include-partial-messages)
/// - result          → result (text cuối), total_cost_usd, num_turns
/// - command_lifecycle → bỏ qua
struct BrainEvent: Decodable {
    let type: String
    let subtype: String?
    let sessionId: String?

    // system/init
    let tools: [String]?
    let messagingSocketPath: String?

    // assistant / user
    let message: BrainMessage?

    // stream_event (partial)
    let event: StreamDelta?

    // result
    let result: String?
    let totalCostUsd: Double?
    let numTurns: Int?
    /// result: các tool bị từ chối trong lượt (để log chẩn đoán).
    let permissionDenials: [PermissionDenial]?
    /// system/init: trạng thái từng MCP server.
    let mcpServers: [MCPServerStatus]?
    /// control_response: trả lời cho control_request (ví dụ set_model).
    let response: ControlReply?

    enum CodingKeys: String, CodingKey {
        case type, subtype, message, event, result
        case sessionId = "session_id"
        case tools
        case messagingSocketPath = "messaging_socket_path"
        case totalCostUsd = "total_cost_usd"
        case numTurns = "num_turns"
        case permissionDenials = "permission_denials"
        case mcpServers = "mcp_servers"
        case response
    }
}

struct ControlReply: Decodable {
    let subtype: String?
    let requestId: String?
    let error: String?
    enum CodingKeys: String, CodingKey {
        case subtype, error
        case requestId = "request_id"
    }
}

struct PermissionDenial: Decodable {
    let toolName: String?
    enum CodingKeys: String, CodingKey { case toolName = "tool_name" }
}

struct MCPServerStatus: Decodable {
    let name: String
    let status: String?
}

/// message của assistant/user — content là mảng block đa dạng.
struct BrainMessage: Decodable {
    let role: String?
    let content: [BrainBlock]
    /// Model thật đã trả lời, ví dụ "claude-opus-5-5" (chỉ có trên message của assistant).
    let model: String?

    enum CodingKeys: String, CodingKey { case role, content, model }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try? c.decode(String.self, forKey: .role)
        model = try? c.decode(String.self, forKey: .model)
        // content có thể là String (hiếm) hoặc mảng block.
        if let arr = try? c.decode([BrainBlock].self, forKey: .content) {
            content = arr
        } else if let s = try? c.decode(String.self, forKey: .content) {
            content = [BrainBlock(type: "text", text: s, name: nil, input: nil,
                                  toolUseId: nil, toolResultText: nil, isError: nil)]
        } else {
            content = []
        }
    }
}

/// Một block trong content[]: text | tool_use | tool_result.
struct BrainBlock: Decodable {
    let type: String
    let text: String?          // type == text
    let name: String?          // type == tool_use → tên tool
    let input: JSONValue?      // type == tool_use → input tool
    let toolUseId: String?     // type == tool_use / tool_result
    let toolResultText: String? // type == tool_result → nội dung gộp thành text
    let isError: Bool?         // type == tool_result

    enum CodingKeys: String, CodingKey {
        case type, text, name, input
        case toolUseId = "tool_use_id"
        case content
        case isError = "is_error"
    }

    init(type: String, text: String?, name: String?, input: JSONValue?,
         toolUseId: String?, toolResultText: String?, isError: Bool?) {
        self.type = type; self.text = text; self.name = name; self.input = input
        self.toolUseId = toolUseId; self.toolResultText = toolResultText; self.isError = isError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        text = try? c.decode(String.self, forKey: .text)
        name = try? c.decode(String.self, forKey: .name)
        input = try? c.decode(JSONValue.self, forKey: .input)
        toolUseId = try? c.decode(String.self, forKey: .toolUseId)
        isError = try? c.decode(Bool.self, forKey: .isError)
        // tool_result.content có thể là String hoặc mảng {type:text,text:...}
        if let s = try? c.decode(String.self, forKey: .content) {
            toolResultText = s
        } else if let blocks = try? c.decode([TextBlock].self, forKey: .content) {
            toolResultText = blocks.compactMap { $0.text }.joined(separator: "\n")
        } else {
            toolResultText = nil
        }
    }

    private struct TextBlock: Decodable { let text: String? }
}

/// stream_event → delta text khi bật --include-partial-messages.
struct StreamDelta: Decodable {
    let type: String?
    let delta: Delta?
    struct Delta: Decodable {
        let type: String?
        let text: String?
        enum CodingKeys: String, CodingKey { case type, text }
    }
    /// text_delta nếu có.
    var textDelta: String? {
        guard delta?.type == "text_delta" else { return nil }
        return delta?.text
    }
}

/// JSON tùy ý (cho input của tool_use) — để hiển thị lại gọn.
enum JSONValue: Decodable {
    case string(String), number(Double), bool(Bool), null
    case array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let n = try? c.decode(Double.self) { self = .number(n); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
        self = .null
    }

    /// Rút gọn thành chuỗi một dòng để hiện cạnh tool call.
    var inlineSummary: String {
        switch self {
        case .string(let s): return "\"\(s)\""
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array(let a): return "[" + a.map { $0.inlineSummary }.joined(separator: ", ") + "]"
        case .object(let o):
            return "{" + o.map { "\($0): \($1.inlineSummary)" }.joined(separator: ", ") + "}"
        }
    }

    /// Lấy giá trị string của một key (cho object) — vd input["to"].
    func string(_ key: String) -> String? {
        if case .object(let o) = self, case .string(let s)? = o[key] { return s }
        return nil
    }
}
