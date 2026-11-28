import Foundation

// MARK: - MCP stdio server for DeskBuddy task tools
// Protocol: JSON-RPC 2.0 over stdin/stdout (newline-delimited).
// Tools: add_task, list_tasks, update_task, log_progress, complete_task, read_ledger

// MARK: - Shared TaskStore (copy của model, không import DeskBuddy target)

struct ReminderRule: Codable {
    var offsets: [String]?
    var template: String?
    var needsBrain: Bool
}

enum TaskKind: String, Codable { case task, project, incident }
enum TaskStatus: String, Codable { case active, done, skipped }
enum TaskPriority: String, Codable { case low, medium, high }

struct ProgressEntry: Codable {
    var ts: Date
    var note: String
}

struct TaskItem: Codable, Identifiable {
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
}

let tasksPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".deskbuddy/tasks.json")

let isoDecoder: JSONDecoder = {
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
}()
let isoEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    return e
}()

func loadTasks() -> [TaskItem] {
    guard let data = try? Data(contentsOf: tasksPath) else { return [] }
    return (try? isoDecoder.decode([TaskItem].self, from: data)) ?? []
}

func saveTasks(_ tasks: [TaskItem]) {
    guard let data = try? isoEncoder.encode(tasks) else { return }
    try? data.write(to: tasksPath, options: .atomic)
}

// MARK: - JSON-RPC types

struct Request: Codable {
    var jsonrpc: String
    var id: JSONValue?
    var method: String
    var params: JSONObject?
}

struct Response: Codable {
    var jsonrpc: String = "2.0"
    var id: JSONValue?
    var result: JSONValue?
    var error: RPCError?
}

struct RPCError: Codable {
    var code: Int
    var message: String
}

// JSONValue: minimal dynamic JSON type
enum JSONValue: Codable {
    case string(String), int(Int), double(Double), bool(Bool), null
    case array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(String.self)  { self = .string(v); return }
        if let v = try? c.decode(Bool.self)    { self = .bool(v);   return }
        if let v = try? c.decode(Int.self)     { self = .int(v);    return }
        if let v = try? c.decode(Double.self)  { self = .double(v); return }
        if c.decodeNil()                       { self = .null;      return }
        if let v = try? c.decode([JSONValue].self)         { self = .array(v);  return }
        if let v = try? c.decode([String: JSONValue].self) { self = .object(v); return }
        throw DecodingError.typeMismatch(JSONValue.self, .init(codingPath: [], debugDescription: ""))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .int(let v):    try c.encode(v)
        case .double(let v): try c.encode(v)
        case .bool(let v):   try c.encode(v)
        case .null:          try c.encodeNil()
        case .array(let v):  try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}

typealias JSONObject = [String: JSONValue]

// MARK: - Tool dispatch

func handle(method: String, params: JSONObject?) throws -> JSONValue {
    switch method {
    case "initialize":
        return .object([
            "protocolVersion": .string("2024-11-05"),
            "capabilities": .object(["tools": .object([:])]),
            "serverInfo": .object(["name": .string("deskbuddy"), "version": .string("1.0")])
        ])

    case "tools/list":
        return .object(["tools": .array(toolDefinitions())])

    case "tools/call":
        guard let name = params?["name"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "missing name"])
        }
        let args = params?["arguments"]?.objectValue ?? [:]
        let result = try callTool(name: name, args: args)
        // MCP spec: tools/call result phải là {content:[{type,text}], isError?}
        let text: String
        switch result {
        case .string(let s): text = s
        case .array(let a):
            let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
            text = (try? String(data: enc.encode(a), encoding: .utf8)) ?? "\(a)"
        default:
            let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
            text = (try? String(data: enc.encode(result), encoding: .utf8)) ?? "\(result)"
        }
        return .object([
            "content": .array([.object(["type": .string("text"), "text": .string(text)])])
        ])

    default:
        throw NSError(domain: "", code: -32601, userInfo: [NSLocalizedDescriptionKey: "Method not found"])
    }
}

func callTool(name: String, args: JSONObject) throws -> JSONValue {
    switch name {
    case "add_task":
        guard let title = args["title"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "title required"])
        }
        var tasks = loadTasks()
        var item = TaskItem(
            id: UUID().uuidString,
            title: title,
            note: args["note"]?.stringValue,
            deadline: parseDate(args["deadline"]?.stringValue),
            priority: TaskPriority(rawValue: args["priority"]?.stringValue ?? "medium") ?? .medium,
            kind: TaskKind(rawValue: args["kind"]?.stringValue ?? "task") ?? .task,
            status: .active,
            progressLog: [],
            reminderRule: parseRule(args["reminder_rule"]?.objectValue),
            lastNudgedAt: nil,
            createdAt: Date()
        )
        tasks.append(item)
        saveTasks(tasks)
        return .string("Added task \(item.id): \(item.title)")

    case "list_tasks":
        let tasks = loadTasks()
        let statusFilter = args["status"]?.stringValue
        let filtered = statusFilter == nil ? tasks : tasks.filter { $0.status.rawValue == statusFilter }
        let summaries = filtered.map { t -> JSONValue in
            var obj: [String: JSONValue] = [
                "id": .string(t.id),
                "title": .string(t.title),
                "status": .string(t.status.rawValue),
                "priority": .string(t.priority.rawValue),
                "kind": .string(t.kind.rawValue),
            ]
            if let d = t.deadline { obj["deadline"] = .string(isoString(d)) }
            if let n = t.note { obj["note"] = .string(n) }
            if let l = t.lastNudgedAt { obj["lastNudgedAt"] = .string(isoString(l)) }
            return .object(obj)
        }
        return .array(summaries)

    case "update_task":
        guard let id = args["id"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        var tasks = loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        if let t = args["title"]?.stringValue      { tasks[idx].title    = t }
        if let n = args["note"]?.stringValue       { tasks[idx].note     = n }
        if let d = args["deadline"]?.stringValue   { tasks[idx].deadline = parseDate(d) }
        if let p = args["priority"]?.stringValue   { tasks[idx].priority = TaskPriority(rawValue: p) ?? tasks[idx].priority }
        if let s = args["status"]?.stringValue     { tasks[idx].status   = TaskStatus(rawValue: s) ?? tasks[idx].status }
        // Reset lastNudgedAt khi đổi deadline để không bị throttle block nhắc mới.
        if args["deadline"] != nil { tasks[idx].lastNudgedAt = nil }
        saveTasks(tasks)
        return .string("Updated task \(id)")

    case "log_progress":
        guard let id = args["id"]?.stringValue,
              let note = args["note"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id and note required"])
        }
        var tasks = loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        tasks[idx].progressLog.append(ProgressEntry(ts: Date(), note: note))
        saveTasks(tasks)
        return .string("Logged progress for \(id)")

    case "complete_task":
        guard let id = args["id"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        var tasks = loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        tasks[idx].status = .done
        saveTasks(tasks)
        return .string("Completed task \(id): \(tasks[idx].title)")

    case "delete_task":
        guard let id = args["id"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        var tasks = loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        let removed = tasks.remove(at: idx)
        saveTasks(tasks)
        return .string("Deleted task \(id): \(removed.title)")

    case "read_ledger":
        let ledgerPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/ledger.jsonl")
        guard let content = try? String(contentsOf: ledgerPath) else {
            return .string("(ledger empty)")
        }
        let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        let limit = 50
        let recent = lines.suffix(limit).joined(separator: "\n")
        return .string(recent)

    default:
        throw NSError(domain: "", code: -32601, userInfo: [NSLocalizedDescriptionKey: "Unknown tool \(name)"])
    }
}

// MARK: - Helpers

func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    let f = ISO8601DateFormatter()
    return f.date(from: s)
}

func isoString(_ d: Date) -> String {
    ISO8601DateFormatter().string(from: d)
}

func parseRule(_ obj: JSONObject?) -> ReminderRule? {
    guard let obj else { return nil }
    let offsets = obj["offsets"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue } }; return nil }
    let template = obj["template"]?.stringValue
    let needsBrain = { if case .bool(let b) = obj["needs_brain"] { return b }; return false }()
    return ReminderRule(offsets: offsets, template: template, needsBrain: needsBrain)
}

func toolDefinitions() -> [JSONValue] {
    [
        toolDef("add_task", "Add a task to DeskBuddy task store", [
            "title": ("string", "Task title", true),
            "note": ("string", "Optional detail", false),
            "deadline": ("string", "ISO8601 deadline, e.g. 2026-11-29T17:00:00Z", false),
            "priority": ("string", "low|medium|high", false),
            "kind": ("string", "task|project|incident", false),
        ]),
        toolDef("list_tasks", "List tasks", [
            "status": ("string", "Filter by status: active|done|skipped (omit for all)", false),
        ]),
        toolDef("update_task", "Update a task", [
            "id": ("string", "Task ID", true),
            "title": ("string", "New title", false),
            "note": ("string", "New note", false),
            "deadline": ("string", "New ISO8601 deadline", false),
            "priority": ("string", "low|medium|high", false),
            "status": ("string", "active|done|skipped", false),
        ]),
        toolDef("log_progress", "Log a progress note on a task", [
            "id": ("string", "Task ID", true),
            "note": ("string", "Progress note", true),
        ]),
        toolDef("complete_task", "Mark a task as done", [
            "id": ("string", "Task ID", true),
        ]),
        toolDef("delete_task", "Permanently remove a task from tasks.json", [
            "id": ("string", "Task ID", true),
        ]),
        toolDef("read_ledger", "Read recent ledger entries (last 50 lines)", [:]),
    ]
}

func toolDef(_ name: String, _ desc: String, _ props: [String: (String, String, Bool)]) -> JSONValue {
    var properties: [String: JSONValue] = [:]
    var required: [JSONValue] = []
    for (k, (type_, desc_, req)) in props {
        properties[k] = .object(["type": .string(type_), "description": .string(desc_)])
        if req { required.append(.string(k)) }
    }
    return .object([
        "name": .string(name),
        "description": .string(desc),
        "inputSchema": .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required),
        ])
    ])
}

// MARK: - Main loop

let enc = JSONEncoder()
let dec = JSONDecoder()

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    guard let data = line.data(using: .utf8),
          let req = try? dec.decode(Request.self, from: data) else { continue }

    var resp = Response(id: req.id)
    do {
        resp.result = try handle(method: req.method, params: req.params)
    } catch let e as NSError {
        resp.error = RPCError(code: e.code == 0 ? -32603 : e.code,
                              message: e.localizedDescription)
    }

    if let out = try? enc.encode(resp), let str = String(data: out, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
}
