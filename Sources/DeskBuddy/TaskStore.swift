import Foundation

// MARK: - Models

struct ReminderRule: Codable, Sendable {
    var offsets: [String]?
    var template: String?
    var needsBrain: Bool
}

/// Lịch lặp của task. Giờ theo local timezone (không UTC).
struct Recurrence: Codable, Sendable {
    /// "daily" | "weekly" | "monthly" | "weekdays"
    var freq: String
    /// Giờ theo local, format "HH:mm", vd "12:00"
    var at: String
    /// Ngày trong tuần (weekly): ["mon","tue","wed","thu","fri","sat","sun"]
    var days: [String]?
    /// Ngày trong tháng (monthly): 1–31
    var dayOfMonth: Int?

    /// Tính mốc kế tiếp từ một thời điểm cơ sở (thường là now hoặc nextFireAt vừa bắn).
    func nextDate(after base: Date) -> Date? {
        let cal = Calendar.current
        let comps = at.split(separator: ":").compactMap { Int($0) }
        guard comps.count == 2 else { return nil }
        let h = comps[0], m = comps[1]

        switch freq {
        case "daily":
            // Ngày mai cùng giờ (hoặc hôm nay nếu giờ chưa đến)
            var candidate = cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            if candidate <= base { candidate = cal.date(byAdding: .day, value: 1, to: candidate)! }
            return candidate

        case "weekdays":
            var candidate = cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            if candidate <= base { candidate = cal.date(byAdding: .day, value: 1, to: candidate)! }
            // Bỏ qua thứ 7, chủ nhật
            while [7, 1].contains(cal.component(.weekday, from: candidate)) {
                candidate = cal.date(byAdding: .day, value: 1, to: candidate)!
            }
            return candidate

        case "weekly":
            let targetDays = (days ?? ["mon"]).compactMap { weekdayNum($0) }
            guard !targetDays.isEmpty else { return nil }
            var candidate = cal.date(bySettingHour: h, minute: m, second: 0, of: base)!
            if candidate <= base { candidate = cal.date(byAdding: .day, value: 1, to: candidate)! }
            for _ in 0..<14 {
                if targetDays.contains(cal.component(.weekday, from: candidate)) { return candidate }
                candidate = cal.date(byAdding: .day, value: 1, to: candidate)!
            }
            return nil

        case "monthly":
            let dom = dayOfMonth ?? 1
            var compsM = cal.dateComponents([.year, .month], from: base)
            compsM.day = dom; compsM.hour = h; compsM.minute = m; compsM.second = 0
            var candidate = cal.date(from: compsM)!
            if candidate <= base { candidate = cal.date(byAdding: .month, value: 1, to: candidate)! }
            return candidate

        default: return nil
        }
    }

    private func weekdayNum(_ s: String) -> Int? {
        ["sun":1,"mon":2,"tue":3,"wed":4,"thu":5,"fri":6,"sat":7][s.lowercased()]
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
    /// Lịch lặp — nil = task một lần.
    var recurrence: Recurrence?
    /// Mốc kế tiếp cần bắn nhắc (recurring tasks).
    var nextFireAt: Date?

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

/// Đọc/ghi tasks.json. Thread-safe qua serial queue.
final class TaskStore: @unchecked Sendable {
    static let shared = TaskStore()

    private let path: URL
    private let queue = DispatchQueue(label: "deskbuddy.taskstore")
    private(set) var tasks: [TaskItem] = []

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("tasks.json")
        queue.sync { self.tasks = Self.load(from: self.path) }
    }

    // MARK: Read

    func activeTasks() -> [TaskItem] {
        queue.sync { tasks.filter { $0.status == .active } }
    }

    func all() -> [TaskItem] {
        queue.sync { tasks }
    }

    // MARK: Write

    @discardableResult
    func add(_ item: TaskItem) -> TaskItem {
        queue.sync {
            tasks.append(item)
            save()
            return item
        }
    }

    func update(id: String, _ mutate: (inout TaskItem) -> Void) {
        queue.sync {
            guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
            mutate(&tasks[idx])
            save()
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
                task.nextFireAt = task.recurrence?.nextDate(after: task.nextFireAt ?? Date())
                task.lastNudgedAt = Date()
                task.progressLog.append(ProgressEntry(ts: Date(), note: "Completed occurrence"))
            } else {
                task.status = .done
            }
        }
    }

    @discardableResult
    func delete(id: String) -> TaskItem? {
        queue.sync {
            guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return nil }
            let removed = tasks.remove(at: idx)
            save()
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

    // MARK: Persistence

    private static func load(from url: URL) -> [TaskItem] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([TaskItem].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(tasks) else { return }
        try? data.write(to: path, options: .atomic)
    }
}
