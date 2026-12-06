import Foundation

// MARK: - Extensions
//
// Điểm mở rộng chung: mỗi thư mục con của `~/.deskbuddy/extensions/` là một extension, gồm
// các file tuỳ chọn (thiếu file nào thì bỏ qua phần đó):
//  - `mcp.json`       : `{"mcpServers": {...}, "allowedTools": ["tool_doc_an_toan", ...]}`.
//                       Server được gộp vào `--mcp-config` của bộ não. Tool của extension mặc
//                       định phải hỏi quyền; chỉ tool nêu trong `allowedTools` được cho phép sẵn
//                       (tên đầy đủ `mcp__<server>__<tool>`, hoặc tên ngắn = áp cho mọi server
//                       của file đó).
//  - `prompt.md`      : nối vào system prompt của bộ não.
//  - `schedules.json` : `[{"time": "08:30", "days": ["mon","tue"], "prompt": "..."}]`;
//                       `days` bỏ trống = mọi ngày. Mỗi mục chạy tối đa một lần/ngày.
//  - `notify.jsonl`   : extension ghi thêm dòng `{"level","title","body"}`; app hiện bong bóng
//                       (0 token). Dòng có sẵn lúc app khởi động không được phát lại.
// Không có thư mục extensions thì mọi thứ chạy như cũ.

struct ExtensionSchedule: Codable, Equatable {
    var time: String
    var days: [String]?
    var prompt: String
}

struct ExtensionNotice: Codable, Equatable {
    var level: String?
    var title: String?
    var body: String?

    var text: String {
        [title, body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
    }
}

enum Extensions {
    static var rootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/extensions")
    }

    /// Server tên này thuộc về app, extension không được ghi đè.
    static let reservedServer = "deskbuddy"

    /// Các thư mục extension, sắp theo tên để kết quả ổn định.
    static func directories(root: URL = rootURL) -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return items
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: MCP

    /// Server MCP của mọi extension + danh sách tool được cho phép sẵn.
    static func mcp(root: URL = rootURL) -> (servers: [String: Any], allowedTools: [String]) {
        var servers: [String: Any] = [:]
        var allowed: [String] = []
        for dir in directories(root: root) {
            let url = dir.appendingPathComponent("mcp.json")
            guard let data = try? Data(contentsOf: url) else { continue }
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                DiagLog.write("extensions", "\(dir.lastPathComponent)/mcp.json: JSON không hợp lệ")
                continue
            }
            var names: [String] = []
            for (name, cfg) in (obj["mcpServers"] as? [String: Any]) ?? [:] {
                guard name != reservedServer, servers[name] == nil else {
                    DiagLog.write("extensions", "\(dir.lastPathComponent): bỏ server trùng tên '\(name)'")
                    continue
                }
                servers[name] = cfg
                names.append(name)
            }
            for t in (obj["allowedTools"] as? [String]) ?? [] {
                if t.hasPrefix("mcp__") {
                    // Chỉ cho phép tool thuộc server của chính extension này.
                    if names.contains(where: { t == "mcp__\($0)" || t.hasPrefix("mcp__\($0)__") }) { allowed.append(t) }
                } else {
                    allowed += names.sorted().map { "mcp__\($0)__\(t)" }
                }
            }
        }
        return (servers, allowed)
    }

    // MARK: Prompt

    static func prompts(root: URL = rootURL) -> String {
        directories(root: root).compactMap { dir -> String? in
            let text = (try? String(contentsOf: dir.appendingPathComponent("prompt.md"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let text, !text.isEmpty else { return nil }
            return text
        }.joined(separator: "\n\n")
    }

    // MARK: Schedules

    private static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// Parse "HH:mm" → phút trong ngày.
    static func minutes(of time: String) -> Int? {
        let p = time.split(separator: ":")
        guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    /// Các mục lịch đến hạn (đã qua giờ trong vòng `window` giây, đúng thứ, chưa chạy hôm nay).
    /// `fired` ghi lại khoá → ngày đã chạy; hàm tự cập nhật.
    static func dueSchedules(root: URL = rootURL, now: Date = Date(), calendar: Calendar = .current,
                             window: TimeInterval = 2 * 3600,
                             fired: inout [String: String]) -> [(key: String, prompt: String)] {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: now)
        let day = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
        let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let today = dayNames[((comps.weekday ?? 1) - 1) % 7]
        var due: [(key: String, prompt: String)] = []
        for dir in directories(root: root) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("schedules.json")),
                  let items = try? JSONDecoder().decode([ExtensionSchedule].self, from: data) else { continue }
            for (i, s) in items.enumerated() {
                guard let at = minutes(of: s.time), !s.prompt.isEmpty else { continue }
                if let days = s.days, !days.isEmpty, !days.map({ $0.lowercased().prefix(3) }).contains(Substring(today)) { continue }
                let delta = Double(nowMin - at) * 60
                guard delta >= 0, delta <= window else { continue }
                let key = "\(dir.lastPathComponent)#\(i)"
                guard fired[key] != day else { continue }
                fired[key] = day
                due.append((key: key, prompt: "[ext:\(dir.lastPathComponent)] \(s.prompt)"))
            }
        }
        return due
    }

    // MARK: Notify

    /// Đọc dòng mới của mọi `notify.jsonl` kể từ lần trước. `offsets` lưu vị trí đã đọc theo file;
    /// file lần đầu gặp chỉ ghi vị trí cuối (không phát lại nội dung cũ).
    static func pollNotices(root: URL = rootURL, offsets: inout [String: UInt64]) -> [ExtensionNotice] {
        var out: [ExtensionNotice] = []
        for dir in directories(root: root) {
            let url = dir.appendingPathComponent("notify.jsonl")
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.uint64Value else { continue }
            let key = url.path
            guard let start = offsets[key] else { offsets[key] = size; continue }
            if size < start { offsets[key] = 0 }          // file bị cắt/xoay
            let from = offsets[key] ?? 0
            guard size > from, let h = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? h.close() }
            try? h.seek(toOffset: from)
            let data = h.readDataToEndOfFile()
            // Chỉ nhận đến dòng hoàn chỉnh cuối cùng; phần dở dang đợi lần sau.
            guard let lastNL = data.lastIndex(of: 0x0A) else { continue }
            let complete = data.prefix(lastNL + 1)
            offsets[key] = from + UInt64(complete.count)
            for line in complete.split(separator: 0x0A) {
                if let n = try? JSONDecoder().decode(ExtensionNotice.self, from: Data(line)), !n.text.isEmpty {
                    out.append(n)
                }
            }
        }
        return out
    }
}

/// Theo dõi `notify.jsonl` của các extension và hiện bong bóng.
@MainActor
final class ExtensionNotifier {
    private weak var appModel: AppModel?
    private var timer: DispatchSourceTimer?
    private var offsets: [String: UInt64] = [:]

    init(appModel: AppModel) { self.appModel = appModel }

    func start() {
        _ = Extensions.pollNotices(offsets: &offsets)   // ghi vị trí cuối, bỏ nội dung cũ
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 5, repeating: 5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil }

    private func tick() {
        for n in Extensions.pollNotices(offsets: &offsets) {
            let sticky = n.level?.lowercased() == "alert"
            appModel?.showBubble(n.text, sticky: sticky)
            DiagLog.write("extensions", "notify: \(n.level ?? "info") \(n.title ?? "")")
        }
    }
}
