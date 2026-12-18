import Foundation

/// Cửa cho thiết bị nói chuyện bên ngoài (một app cầu nghe/đọc tiếng, cài như extension)
/// dùng chung bộ não. Repo không nhắc tên extension cụ thể (DECISIONS §2).
///
/// Socket (DECISIONS: "Thiết bị nói qua socket voice.*"):
/// - `voice.ask {text, source?}` → `{turn}`: gửi một lượt vào đúng phiên chat đang chạy,
///   hiện trong khung chat với dấu 🎙. Bộ não đang bận → lỗi `brain_busy`.
/// - `voice.turn {turn}` → `{text, done, failed, waiting_permission}`: đọc câu trả lời
///   đang stream để bridge đọc dần từng câu.
///
/// Mọi trạng thái chỉ đụng trên main thread (handler socket gọi `DispatchQueue.main.sync`,
/// waitQueue không phải main nên không deadlock).
final class VoiceBridge: @unchecked Sendable {
    static let shared = VoiceBridge()

    /// Gắn thêm vào lượt nói để bộ não trả lời kiểu đọc được thành tiếng.
    static func spokenHint(_ source: String) -> String {
        "(Lượt này người dùng nói qua thiết bị \(source), câu trả lời sẽ được đọc thành tiếng: trả lời ngắn 1-3 câu, câu nói tự nhiên, không markdown, không emoji, không bảng.)"
    }

    private weak var brain: BrainSession?
    /// Có thẻ xin quyền đang chờ trong chat không (bridge báo người dùng nhìn máy).
    private var pendingPermission: @MainActor () -> Bool = { false }
    /// turn id → id tin assistant của lượt đó.
    private var turns: [String: UUID] = [:]
    private var order: [String] = []

    private init() {}

    /// Gọi trên main lúc khởi động app.
    func attach(brain: BrainSession, pendingPermission: @escaping @MainActor () -> Bool) {
        self.brain = brain
        self.pendingPermission = pendingPermission
    }

    enum VoiceError: LocalizedError {
        case emptyText, noBrain, local, busy, notQueued, unknownTurn
        var errorDescription: String? {
            switch self {
            case .emptyText: return "empty_text"
            case .noBrain: return "brain_not_ready"
            case .local: return "local_mode"
            case .busy: return "brain_busy"
            case .notQueued: return "not_queued"
            case .unknownTurn: return "unknown_turn"
            }
        }
    }

    func ask(_ params: [String: Any]) throws -> Any {
        let text = (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw VoiceError.emptyText }
        let source = String((params["source"] as? String ?? "").prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
        let device = source.isEmpty ? "giọng nói" : source

        // Bước 1: gửi. send() tự append tin user + assistant bằng main.async.
        let displayID: UUID = try DispatchQueue.main.sync {
            guard let brain else { throw VoiceError.noBrain }
            guard !BrainSession.isLocal else { throw VoiceError.local }
            guard !brain.busy else { throw VoiceError.busy }
            let display = ChatMessage(role: .user, text: "🎙 " + text)
            brain.send(text + "\n\n" + Self.spokenHint(device), display: display)
            DiagLog.write("voice", "ask from=\(device) chars=\(text.count)")
            return display.id
        }
        // Bước 2: block main.async của send() đã chạy xong (main queue FIFO) → tìm tin assistant.
        return try DispatchQueue.main.sync {
            guard let brain else { throw VoiceError.noBrain }
            let msgs = brain.messages
            guard let i = msgs.firstIndex(where: { $0.id == displayID }),
                  msgs.indices.contains(i + 1), msgs[i + 1].role == .assistant
            else { throw VoiceError.notQueued }
            let turn = UUID().uuidString
            turns[turn] = msgs[i + 1].id
            order.append(turn)
            if order.count > 20 { turns[order.removeFirst()] = nil }
            return ["turn": turn]
        }
    }

    func turn(_ params: [String: Any]) throws -> Any {
        let turn = params["turn"] as? String ?? ""
        return try DispatchQueue.main.sync {
            guard let brain else { throw VoiceError.noBrain }
            guard let id = turns[turn] else { throw VoiceError.unknownTurn }
            // Chat bị xoá giữa chừng → coi như lượt hỏng.
            guard let m = brain.messages.first(where: { $0.id == id }) else {
                return ["text": "", "done": true, "failed": true, "waiting_permission": false] as [String: Any]
            }
            let check = pendingPermission
            let waiting = MainActor.assumeIsolated { check() }
            return [
                "text": m.text,
                "done": !m.streaming,
                "failed": m.failed == true,
                "waiting_permission": waiting,
            ] as [String: Any]
        }
    }
}
