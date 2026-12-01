import Foundation

/// Log chẩn đoán theo category: ~/.deskbuddy/logs/<category>.log
/// Dùng để người dùng (và đồng nghiệp) gửi lại khi có lỗi, không cần mở Xcode.
/// Ghi tuần tự trên một queue riêng, không bao giờ chặn caller.
enum DiagLog {
    private static let queue = DispatchQueue(label: "vn.deskbuddy.diaglog", qos: .utility)
    private static let maxBytes: UInt64 = 2 * 1024 * 1024

    static var logsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/logs", isDirectory: true)
    }

    /// Xoá log cũ hơn `days` ngày (gọi một lần khi app mở). Không bao giờ ghi
    /// nội dung chat/phụ đề vào log, chỉ sự kiện + mã lỗi.
    static func pruneOld(days: Int = 7) {
        queue.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: logsDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
            for f in files {
                let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let mod, mod < cutoff { try? fm.removeItem(at: f) }
            }
        }
    }

    /// Đọc N dòng cuối của một category (cho tự kiểm tra / gói chẩn đoán).
    static func tail(_ category: String, lines: Int = 50) -> [String] {
        let url = logsDir.appendingPathComponent("\(category).log")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n", omittingEmptySubsequences: true).suffix(lines).map(String.init))
    }

    static func write(_ category: String, _ msg: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "\(ts) \(msg)\n"
        let safeCategory = category.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
            let url = logsDir.appendingPathComponent("\(safeCategory.isEmpty ? "misc" : safeCategory).log")
            // Xoay vòng đơn giản: quá 2MB thì đổi tên thành .1 rồi ghi file mới
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > maxBytes {
                let old = url.appendingPathExtension("1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            guard let data = line.data(using: .utf8) else { return }
            if let fh = FileHandle(forWritingAtPath: url.path) {
                fh.seekToEndOfFile()
                fh.write(data)
                fh.closeFile()
            } else {
                fm.createFile(atPath: url.path, contents: data)
            }
        }
    }
}
