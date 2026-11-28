import Foundation

/// Ghi sự kiện đáng nhớ vào ~/.deskbuddy/ledger.jsonl (append-only).
/// Mỗi dòng là một JSON object: { ts, kind, payload }.
/// Ghi NGAY khi sự kiện xảy ra — compact chỉ là dọn rác, không mất trí nhớ.
final class Ledger: @unchecked Sendable {
    static let shared = Ledger()

    private let path: URL
    private let queue = DispatchQueue(label: "deskbuddy.ledger")

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("ledger.jsonl")
    }

    func log(kind: String, payload: [String: String]) {
        var obj = payload
        obj["ts"] = ISO8601DateFormatter().string(from: Date())
        obj["kind"] = kind
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let line = String(data: data, encoding: .utf8) else { return }
        queue.async {
            guard let handle = try? FileHandle(forWritingTo: self.path) else {
                try? (line + "\n").write(to: self.path, atomically: false, encoding: .utf8)
                return
            }
            handle.seekToEndOfFile()
            handle.write((line + "\n").data(using: .utf8)!)
            handle.closeFile()
        }
    }

    // Convenience methods
    func taskDone(id: String, title: String) {
        log(kind: "task_done", payload: ["id": id, "title": title])
    }
    func taskSkipped(id: String, title: String) {
        log(kind: "task_skipped", payload: ["id": id, "title": title])
    }
    func nudgeSent(taskId: String, message: String, needsBrain: Bool) {
        log(kind: "nudge_sent", payload: ["taskId": taskId, "message": message, "needsBrain": needsBrain ? "true" : "false"])
    }
    func briefSent(scenario: String) {
        log(kind: "brief_sent", payload: ["scenario": scenario])
    }
}

/// Log token usage cho tầng brain proactive.
/// Ghi vào ~/.deskbuddy/usage.jsonl: { ts, scenario, model, inputTokens, outputTokens }.
final class UsageLog: @unchecked Sendable {
    static let shared = UsageLog()

    private let path: URL
    private let queue = DispatchQueue(label: "deskbuddy.usagelog")

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("usage.jsonl")
    }

    func log(scenario: String, model: String, inputTokens: Int, outputTokens: Int) {
        let obj: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "scenario": scenario,
            "model": model,
            "inputTokens": inputTokens,
            "outputTokens": outputTokens,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let line = String(data: data, encoding: .utf8) else { return }
        queue.async {
            guard let handle = try? FileHandle(forWritingTo: self.path) else {
                try? (line + "\n").write(to: self.path, atomically: false, encoding: .utf8)
                return
            }
            handle.seekToEndOfFile()
            handle.write((line + "\n").data(using: .utf8)!)
            handle.closeFile()
        }
    }

    /// Tổng token proactive hôm nay.
    func todaySummary() -> (nudgeCount: Int, totalTokens: Int) {
        guard let content = try? String(contentsOf: path) else { return (0, 0) }
        let today = { () -> String in
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
        }()
        var count = 0; var tokens = 0
        for line in content.components(separatedBy: "\n") where !line.isEmpty {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ts = obj["ts"] as? String, ts.hasPrefix(today) else { continue }
            count += 1
            tokens += (obj["inputTokens"] as? Int ?? 0) + (obj["outputTokens"] as? Int ?? 0)
        }
        return (count, tokens)
    }
}
