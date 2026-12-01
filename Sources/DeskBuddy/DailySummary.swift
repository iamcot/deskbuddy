import Foundation

// MARK: - DailySummary
//
// Tóm tắt khi xoá chat / sang ngày mới. App tự ghi file (trước đây nhờ bộ não dùng tool Write,
// hay bị chặn quyền nên file không có) và tự nạp lại vào phiên mới bằng tin [handoff],
// để cả bot lẫn người dùng thấy lại ngữ cảnh.

enum DailySummary {
    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/daily")
    }

    static func day(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }

    static func url(_ day: String) -> URL { dir.appendingPathComponent("\(day).md") }

    /// Lấy phần tóm tắt từ câu trả lời của bot (bỏ marker [SUMMARY_DONE]).
    static func extract(from reply: String) -> String {
        reply.replacingOccurrences(of: "[SUMMARY_DONE]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ghi (nối thêm nếu trong ngày đã có tóm tắt trước).
    static func save(_ text: String, day: String = DailySummary.day()) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let block = "## \(f.string(from: Date()))\n\n\(t)\n"
        let u = url(day)
        if let old = try? String(contentsOf: u, encoding: .utf8), !old.isEmpty {
            try? (old + "\n" + block).write(to: u, atomically: true, encoding: .utf8)
        } else {
            try? ("# \(day)\n\n" + block).write(to: u, atomically: true, encoding: .utf8)
        }
        DiagLog.write("brain", "daily summary saved day=\(day) chars=\(t.count)")
    }

    static func load(_ day: String) -> String? {
        guard let s = try? String(contentsOf: url(day), encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
