import Foundation

// MARK: - Models

struct ReminderRule: Codable, Sendable {
    /// Offsets trước deadline, vd ["-1h", "-15m"]. Nil = chỉ đúng deadline.
    var offsets: [String]?
    /// Template câu nhắc tầng app, vd "⏰ {title} còn {remain}". Nil = dùng default.
    var template: String?
    /// true → đánh thức brain để soạn câu; false → tầng app dựng câu (0 token).
    var needsBrain: Bool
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
    /// Lần cuối nhắc — dùng để throttle tránh spam.
    var lastNudgedAt: Date?
    var createdAt: Date

    static func new(title: String, note: String? = nil, deadline: Date? = nil,
                    priority: TaskPriority = .medium, kind: TaskKind = .task,
                    reminderRule: ReminderRule? = nil) -> TaskItem {
        TaskItem(id: UUID().uuidString, title: title, note: note, deadline: deadline,
                 priority: priority, kind: kind, status: .active, progressLog: [],
                 reminderRule: reminderRule, lastNudgedAt: nil, createdAt: Date())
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
        update(id: id) { $0.status = .skipped }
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
