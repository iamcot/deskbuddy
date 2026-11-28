import Foundation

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
                task.occurrenceCount += 1
                task.progressLog.append(ProgressEntry(ts: Date(), note: "Completed occurrence \(task.occurrenceCount)"))
                // Kiểm tra maxOccurrences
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
