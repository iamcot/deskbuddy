import Foundation

/// Đọc transcript JSONL của phiên bộ não để vẽ lại lịch sử chat khi mở app.
/// Transcript nằm ở ~/.claude/projects/<cwd-mã-hoá>/<session-id>.jsonl
/// (cwd mã hoá: thay "/" và "." ở đầu bằng "-" — dùng cùng quy ước Claude Code).
enum TranscriptLoader {

    /// Đường dẫn transcript cho một session-id trong workspace đã cho.
    static func transcriptURL(sessionId: String, workspace: URL) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let encoded = encodePath(workspace.path)
        return home
            .appendingPathComponent(".claude/projects")
            .appendingPathComponent(encoded)
            .appendingPathComponent("\(sessionId).jsonl")
    }

    /// Mã hoá đường dẫn cwd theo cách Claude Code đặt tên thư mục project:
    /// mỗi "/" → "-". (vd /Users/me/.deskbuddy/workspace → -Users-me--deskbuddy-workspace)
    static func encodePath(_ path: String) -> String {
        var s = path.replacingOccurrences(of: "/", with: "-")
        s = s.replacingOccurrences(of: ".", with: "-")
        return s
    }

    /// Đọc transcript, trả về danh sách ChatMessage để hiển thị.
    /// Bỏ qua các dòng nội bộ (queue-operation, api-request, attachment, system...),
    /// tool_result, và tin hệ thống bơm vào (cross-session / idle notice).
    static func load(sessionId: String, workspace: URL) -> [ChatMessage] {
        let url = transcriptURL(sessionId: sessionId, workspace: workspace)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        var messages: [ChatMessage] = []
        // Gom tool_use theo lượt assistant để đính vào message assistant đang dựng.
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let data = line.data(using: .utf8),
                  let ev = try? JSONDecoder().decode(TranscriptLine.self, from: data)
            else { continue }

            switch ev.type {
            case "user":
                guard let msg = ev.message else { continue }
                guard let rawText = msg.plainUserText, !rawText.isEmpty else { continue }
                let userText = BrainSession.stripNowStamp(rawText)
                if userText == CloudAutoRouter.continuation || isSystemInjected(userText) { continue }
                if let h = BrainSession.handoffDisplay(userText) {
                    messages.append(ChatMessage(role: .assistant, text: h))
                    continue
                }
                // Tách path ảnh từ marker "[Image: source: /path]" mà Claude chèn vào,
                // để render lại thành ảnh thật thay vì text thô.
                let (cleanText, imgs) = Self.extractImages(userText)
                if cleanText.isEmpty && imgs.isEmpty { continue }
                messages.append(ChatMessage(role: .user, text: cleanText, imagePaths: imgs))

            case "assistant":
                guard let msg = ev.message else { continue }
                // Mỗi dòng assistant là một block (text hoặc tool_use) — gộp vào
                // message assistant cuối nếu liền kề, nếu không thì tạo mới.
                let assistantIdx = lastAssistantIndex(&messages)
                for b in msg.content {
                    if b.type == "text", let t = b.text, !t.isEmpty {
                        if t.trimmingCharacters(in: .whitespacesAndNewlines) == CloudAutoRouter.marker { continue }
                        if let i = assistantIdx {
                            messages[i].text += (messages[i].text.isEmpty ? "" : "\n") + t
                        } else {
                            messages.append(ChatMessage(role: .assistant, text: t))
                        }
                    } else if b.type == "tool_use" {
                        let tc = ToolCall(
                            name: b.name ?? "tool",
                            argSummary: BrainSession.argSummary(name: b.name, input: b.input),
                            status: .done
                        )
                        if let i = assistantIdx {
                            messages[i].toolCalls.append(tc)
                        } else {
                            var m = ChatMessage(role: .assistant)
                            m.toolCalls.append(tc)
                            messages.append(m)
                        }
                    }
                }
            default:
                continue  // mọi type nội bộ khác → bỏ
            }
        }
        return messages
    }

    /// Index của message assistant ở cuối, nếu message cuối là assistant.
    private static func lastAssistantIndex(_ messages: inout [ChatMessage]) -> Int? {
        guard let last = messages.indices.last, messages[last].role == .assistant else { return nil }
        return last
    }

    /// Tách các marker "[Image: source: /path]" (Claude chèn khi user gửi ảnh) khỏi text,
    /// trả về (text sạch, danh sách path ảnh).
    static func extractImages(_ text: String) -> (String, [String]) {
        let pattern = #"\[Image:\s*source:\s*([^\]]+?)\s*\]"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return (text, []) }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, []) }
        var paths: [String] = []
        for m in matches where m.numberOfRanges > 1 {
            paths.append(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces))
        }
        let cleaned = re.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: ns.length), withTemplate: ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned, paths)
    }

    /// Tin hệ thống bơm vào (không phải người dùng gõ).
    private static func isSystemInjected(_ s: String) -> Bool {
        let prefixes = [
            "Another Claude session sent a message",
            "[Cross-session",
            "<cross-session-message",
        ]
        return prefixes.contains { s.hasPrefix($0) }
    }
}

/// Một dòng transcript — chỉ decode phần cần.
private struct TranscriptLine: Decodable {
    let type: String
    let message: BrainMessage?
}

extension BrainMessage {
    /// Nếu content là một string user thuần (không phải mảng tool_result) → trả text đó.
    var plainUserText: String? {
        // content đã được BrainMessage chuẩn hoá thành [BrainBlock].
        // Trường hợp string: BrainMessage.init bọc thành 1 block type "text".
        let texts = content.filter { $0.type == "text" }.compactMap { $0.text }
        guard !texts.isEmpty else { return nil }
        // Nếu có block tool_result lẫn vào thì đây không phải tin user thuần → bỏ.
        if content.contains(where: { $0.type == "tool_result" }) { return nil }
        return texts.joined(separator: "\n")
    }
}
