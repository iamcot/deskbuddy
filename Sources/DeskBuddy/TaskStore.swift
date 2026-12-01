import Foundation
import SQLite3

// MARK: - Models

struct ReminderRule: Codable, Sendable {
    var offsets: [String]?
    var template: String?
    var needsBrain: Bool
}

/// Lịch lặp của task. Giờ theo local timezone (không UTC).
struct Recurrence: Codable, Sendable {
    /// "daily" | "weekly" | "monthly" | "weekdays" | "interval"
    var freq: String
    /// Giờ theo local, format "HH:mm" (không dùng cho interval)
    var at: String
    /// weekly: ["mon","tue",...]; interval: không dùng
    var days: [String]?
    /// monthly: 1–31
    var dayOfMonth: Int?
    /// interval: số đơn vị giữa 2 lần
    var every: Int?
    /// interval: "minutes" | "hours"
    var unit: String?
    /// interval: tối đa bao nhiêu lần, nil = vô hạn
    var maxOccurrences: Int?

    func nextDate(after base: Date) -> Date? {
        let cal = Calendar.current
        // Interval-based
        if freq == "interval", let every = every, let unit = unit {
            let secs: TimeInterval
            switch unit {
            case "minutes": secs = Double(every) * 60
            case "hours":   secs = Double(every) * 3600
            default:        return nil
            }
            return base.addingTimeInterval(secs)
        }

        let comps = at.split(separator: ":").compactMap { Int($0) }
        guard comps.count == 2 else { return nil }
        let h = comps[0], m = comps[1]

        switch freq {
        case "daily":
            var c = cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            if c <= base { c = cal.date(byAdding: .day, value: 1, to: c)! }
            return c
        case "weekdays":
            var c = cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            if c <= base { c = cal.date(byAdding: .day, value: 1, to: c)! }
            while [7, 1].contains(cal.component(.weekday, from: c)) {
                c = cal.date(byAdding: .day, value: 1, to: c)!
            }
            return c
        case "weekly":
            let map = ["sun":1,"mon":2,"tue":3,"wed":4,"thu":5,"fri":6,"sat":7]
            let targets = (days ?? ["mon"]).compactMap { map[$0.lowercased()] }
            guard !targets.isEmpty else { return nil }
            var c = cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            if c <= base { c = cal.date(byAdding: .day, value: 1, to: c)! }
            for _ in 0..<14 {
                if targets.contains(cal.component(.weekday, from: c)) { return c }
                c = cal.date(byAdding: .day, value: 1, to: c)!
            }
            return nil
        case "monthly":
            let dom = dayOfMonth ?? 1
            var dc = cal.dateComponents([.year, .month], from: base)
            dc.day = dom; dc.hour = h; dc.minute = m; dc.second = 0
            var c = cal.date(from: dc)!
            if c <= base { c = cal.date(byAdding: .month, value: 1, to: c)! }
            return c
        default: return nil
        }
    }
}

enum TaskKind: String, Codable, Sendable {
    case task, project, incident
}

enum TaskStatus: String, Codable, Sendable {
    case active, done, skipped
}

enum TaskPriority: String, Codable, Sendable {
    case low, medium, high
}

struct ProgressEntry: Codable, Sendable {
    var ts: Date
    var note: String
}

struct TaskItem: Codable, Identifiable, Sendable {
    var id: String
    var title: String
    var note: String?
    var deadline: Date?
    var priority: TaskPriority
    var kind: TaskKind
    var status: TaskStatus
    var progressLog: [ProgressEntry]
    var reminderRule: ReminderRule?
    var lastNudgedAt: Date?
    var createdAt: Date
    var recurrence: Recurrence?
    var nextFireAt: Date?
    var occurrenceCount: Int = 0

    static func new(title: String, note: String? = nil, deadline: Date? = nil,
                    priority: TaskPriority = .medium, kind: TaskKind = .task,
                    reminderRule: ReminderRule? = nil,
                    recurrence: Recurrence? = nil) -> TaskItem {
        var item = TaskItem(id: UUID().uuidString, title: title, note: note, deadline: deadline,
                 priority: priority, kind: kind, status: .active, progressLog: [],
                 reminderRule: reminderRule, lastNudgedAt: nil, createdAt: Date(),
                 recurrence: recurrence, nextFireAt: nil)
        // Tính nextFireAt ngay khi tạo
        item.nextFireAt = recurrence?.nextDate(after: Date())
        return item
    }
}

// MARK: - Store

/// Task lưu trong bảng `tasks` của database duy nhất (DECISIONS §1), mỗi task một dòng (json).
/// App và MCP cùng ghi → mỗi thao tác đọc lại từ DB rồi chỉ upsert/xoá đúng dòng đó,
/// nên app không còn ghi đè task mà MCP vừa thêm (lỗi cũ của tasks.json).
final class TaskStore: @unchecked Sendable {
    static let shared = TaskStore()

    private let queue = DispatchQueue(label: "deskbuddy.taskstore")
    private var db: OpaquePointer?
    private(set) var tasks: [TaskItem] = []

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    private init() {
        _ = MeetingStore.shared   // đảm bảo migration (bảng tasks) đã chạy
        queue.sync {
            if sqlite3_open(MeetingStore.dbPath, &self.db) != SQLITE_OK {
                DiagLog.write("db", "TaskStore cannot open DB")
            }
            sqlite3_exec(self.db, "PRAGMA journal_mode=WAL", nil, nil, nil)
            sqlite3_busy_timeout(self.db, 2000)
            self.importLegacyJSONIfNeeded()
            self.reload()
        }
    }

    // MARK: Read

    func activeTasks() -> [TaskItem] {
        queue.sync { reload(); return tasks.filter { $0.status == .active } }
    }

    func all() -> [TaskItem] {
        queue.sync { reload(); return tasks }
    }

    // MARK: Write

    @discardableResult
    func add(_ item: TaskItem) -> TaskItem {
        queue.sync {
            upsert(item)
            reload()
            return item
        }
    }

    func update(id: String, _ mutate: (inout TaskItem) -> Void) {
        queue.sync {
            reload()
            guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
            mutate(&tasks[idx])
            upsert(tasks[idx])
        }
    }

    func complete(id: String) {
        update(id: id) { $0.status = .done }
    }

    func skip(id: String) {
        update(id: id) { task in
            if task.recurrence != nil {
                // Skip một occurrence → advance nextFireAt, task vẫn active
                task.nextFireAt = task.recurrence?.nextDate(after: task.nextFireAt ?? Date())
                task.lastNudgedAt = Date()
            } else {
                task.status = .skipped
            }
        }
    }

    /// Hoàn thành một occurrence của recurring task (task vẫn active, advance nextFireAt).
    /// Với task một lần: set done.
    func completeOccurrence(id: String) {
        update(id: id) { task in
            if task.recurrence != nil {
                task.occurrenceCount += 1
                task.progressLog.append(ProgressEntry(ts: Date(), note: "Completed occurrence \(task.occurrenceCount)"))
                if let max = task.recurrence?.maxOccurrences, task.occurrenceCount >= max {
                    task.status = .done
                    task.nextFireAt = nil
                } else {
                    task.nextFireAt = task.recurrence?.nextDate(after: task.nextFireAt ?? Date())
                    task.lastNudgedAt = Date()
                }
            } else {
                task.status = .done
            }
        }
    }

    @discardableResult
    func delete(id: String) -> TaskItem? {
        queue.sync {
            reload()
            guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return nil }
            let removed = tasks.remove(at: idx)
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM tasks WHERE id=?", -1, &stmt, nil) == SQLITE_OK {
                Self.bind(stmt, 1, id)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
            return removed
        }
    }

    func logProgress(id: String, note: String) {
        update(id: id) { task in
            task.progressLog.append(ProgressEntry(ts: Date(), note: note))
        }
    }

    func markNudged(id: String) {
        update(id: id) { $0.lastNudgedAt = Date() }
    }

    // MARK: Persistence (trên queue)

    private func reload() {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT json FROM tasks ORDER BY rowid", -1, &stmt, nil) == SQLITE_OK else {
            DiagLog.write("db", "tasks select failed: \(String(cString: sqlite3_errmsg(db)))")
            return
        }
        defer { sqlite3_finalize(stmt) }
        var out: [TaskItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let c = sqlite3_column_text(stmt, 0) else { continue }
            let json = String(cString: c)
            if let t = try? Self.decoder.decode(TaskItem.self, from: Data(json.utf8)) { out.append(t) }
        }
        tasks = out
    }

    private func upsert(_ t: TaskItem) {
        guard let data = try? Self.encoder.encode(t), let json = String(data: data, encoding: .utf8) else { return }
        let sql = """
        INSERT INTO tasks (id, json, status, updated_at) VALUES (?, ?, ?, datetime('now'))
        ON CONFLICT(id) DO UPDATE SET json=excluded.json, status=excluded.status, updated_at=excluded.updated_at
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            DiagLog.write("db", "tasks upsert prepare failed: \(String(cString: sqlite3_errmsg(db)))")
            return
        }
        defer { sqlite3_finalize(stmt) }
        Self.bind(stmt, 1, t.id)
        Self.bind(stmt, 2, json)
        Self.bind(stmt, 3, t.status.rawValue)
        if sqlite3_step(stmt) != SQLITE_DONE {
            DiagLog.write("db", "tasks upsert failed: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    /// Một lần: nhập ~/.deskbuddy/tasks.json cũ vào bảng tasks rồi đổi tên file.
    private func importLegacyJSONIfNeeded() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/tasks.json")
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let legacy = try? Self.decoder.decode([TaskItem].self, from: data) else { return }
        for t in legacy { upsert(t) }
        let done = url.appendingPathExtension("imported")
        try? FileManager.default.removeItem(at: done)
        try? FileManager.default.moveItem(at: url, to: done)
        DiagLog.write("db", "imported \(legacy.count) tasks from tasks.json")
    }

    private static func bind(_ stmt: OpaquePointer?, _ idx: Int32, _ val: String) {
        sqlite3_bind_text(stmt, idx, (val as NSString).utf8String, -1,
                          unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}
