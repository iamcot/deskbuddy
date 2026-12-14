import Foundation
import SQLite3

// MARK: - MCP stdio server for DeskBuddy task tools

// MARK: - Shared models

struct Recurrence: Codable {
    var freq: String
    var at: String
    var days: [String]?
    var dayOfMonth: Int?
    var every: Int?
    var unit: String?
    var maxOccurrences: Int?

    func nextDate(after base: Date) -> Date? {
        if freq == "interval", let every = every, let unit = unit {
            let secs: TimeInterval
            switch unit {
            case "minutes": secs = Double(every) * 60
            case "hours":   secs = Double(every) * 3600
            default:        return nil
            }
            return base.addingTimeInterval(secs)
        }
        let cal = Calendar.current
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

struct ReminderRule: Codable {
    var offsets: [String]?
    var template: String?
    var needsBrain: Bool
}
enum TaskKind: String, Codable { case task, project, incident }
enum TaskStatus: String, Codable { case active, done, skipped }
enum TaskPriority: String, Codable { case low, medium, high }
struct ProgressEntry: Codable { var ts: Date; var note: String }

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
    var recurrence: Recurrence?
    var nextFireAt: Date?
    var occurrenceCount: Int = 0
}


let isoDecoder: JSONDecoder = {
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
}()
let isoEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    return e
}()

// Task nằm trong bảng `tasks` của inbox.db (app tạo bằng migration v2). Mỗi thao tác
// chỉ upsert / xoá đúng một dòng → không ghi đè thay đổi của app (DECISIONS §1).

func openTasksDB() throws -> OpaquePointer {
    let db = try openAppDB()
    guard tableExists(db, "tasks") else {
        sqlite3_close(db)
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey:
            "db_not_migrated: Database chưa có bảng tasks. Nhờ người dùng mở (hoặc mở lại) app DeskBuddy một lần."])
    }
    return db
}

func loadTasks() throws -> [TaskItem] {
    let db = try openTasksDB()
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT json FROM tasks ORDER BY rowid", -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    var out: [TaskItem] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        guard let c = sqlite3_column_text(stmt, 0) else { continue }
        if let t = try? isoDecoder.decode(TaskItem.self, from: Data(String(cString: c).utf8)) { out.append(t) }
    }
    return out
}

func upsertTask(_ t: TaskItem, insertOnly: Bool = false) throws {
    let db = try openTasksDB()
    defer { sqlite3_close(db) }
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys]
    guard let json = String(data: try enc.encode(t), encoding: .utf8) else { return }
    var stmt: OpaquePointer?
    let sql = insertOnly
        ? "INSERT INTO tasks(id,json,status,updated_at) VALUES(?,?,?,datetime('now')) ON CONFLICT(id) DO NOTHING"
        : """
    INSERT INTO tasks (id, json, status, updated_at) VALUES (?, ?, ?, datetime('now'))
    ON CONFLICT(id) DO UPDATE SET json=excluded.json, status=excluded.status, updated_at=excluded.updated_at
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "tasks upsert prepare failed"])
    }
    defer { sqlite3_finalize(stmt) }
    for (i, v) in [t.id, json, t.status.rawValue].enumerated() {
        sqlite3_bind_text(stmt, Int32(i + 1), (v as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    guard sqlite3_step(stmt) == SQLITE_DONE else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "tasks upsert failed: \(String(cString: sqlite3_errmsg(db)))"])
    }
}

func deleteTaskRow(_ id: String) throws {
    let db = try openTasksDB()
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "DELETE FROM tasks WHERE id=?", -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    sqlite3_step(stmt)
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
        let result: JSONValue
        do {
            result = try callTool(name: name, args: args)
        } catch {
            // Trả lỗi dạng nội dung tool (isError) để bộ não đọc được mã lỗi + gợi ý.
            mcpLog("tool \(name) ERROR: \(error.localizedDescription)")
            return .object([
                "content": .array([.object(["type": .string("text"),
                                            "text": .string("ERROR \(error.localizedDescription)")])]),
                "isError": .bool(true),
            ])
        }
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
    case "propose_memory_change":
        guard let file = args["file"]?.stringValue, let old = args["old"]?.stringValue,
              let new = args["new"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "file, old and new required"])
        }
        return try appSocketCall("memory.propose", params: ["file": file, "old": old, "new": new], timeout: 130)
    case "add_task":
        guard let title = args["title"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "title required"])
        }
        var item = TaskItem(
            id: UUID().uuidString,
            title: title,
            note: args["note"]?.stringValue,
            deadline: try deadlineArg(args["deadline"]?.stringValue),
            priority: TaskPriority(rawValue: args["priority"]?.stringValue ?? "medium") ?? .medium,
            kind: TaskKind(rawValue: args["kind"]?.stringValue ?? "task") ?? .task,
            status: .active,
            progressLog: [],
            reminderRule: parseRule(args["reminder_rule"]?.objectValue),
            lastNudgedAt: nil,
            createdAt: Date(),
            recurrence: parseRecurrence(args["recurrence"]?.objectValue),
            nextFireAt: nil
        )
        // Tính nextFireAt nếu có recurrence
        item.nextFireAt = item.recurrence?.nextDate(after: Date())
        if let action = ProcessInfo.processInfo.environment["DESKBUDDY_LOCAL_ACTION"] {
            guard action.range(of: #"^local-[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                  let deadline = item.deadline, deadline > Date() else {
                throw NSError(domain: "LocalReminder", code: -32602)
            }
            item.id = action
            item.reminderRule = ReminderRule(offsets: ["0"], template: nil, needsBrain: false)
            try upsertTask(item, insertOnly: true)
            guard let saved = try loadTasks().first(where: { $0.id == action }),
                  saved.status == .active, saved.deadline == deadline else {
                throw NSError(domain: "LocalReminder", code: -32603)
            }
        } else {
            try upsertTask(item)
        }
        let due = item.deadline.map { ", deadline \(localString($0))" } ?? ""
        let next = item.nextFireAt.map { ", next \(localString($0))" } ?? ""
        return .string("Added task \(item.id): \(item.title)\(due)\(item.recurrence != nil ? " (recurring \(item.recurrence!.freq) at \(item.recurrence!.at) local\(next))" : ""). Tell the user these local times as-is.")

    case "list_tasks":
        let tasks = try loadTasks()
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
            if let d = t.deadline { obj["deadline"] = .string(localISO(d)); obj["deadline_local"] = .string(localString(d)) }
            if let n = t.note { obj["note"] = .string(n) }
            if let l = t.lastNudgedAt { obj["lastNudgedAt"] = .string(localISO(l)) }
            if let r = t.recurrence { obj["recurrence"] = .string("\(r.freq) at \(r.at)") }
            if let f = t.nextFireAt { obj["nextFireAt"] = .string(localISO(f)); obj["nextFireAt_local"] = .string(localString(f)) }
            return .object(obj)
        }
        return .array(summaries)

    case "update_task":
        guard let id = args["id"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        var tasks = try loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        if let t = args["title"]?.stringValue    { tasks[idx].title    = t }
        if let n = args["note"]?.stringValue     { tasks[idx].note     = n }
        if let d = args["deadline"]?.stringValue { tasks[idx].deadline = try deadlineArg(d) }
        if let p = args["priority"]?.stringValue { tasks[idx].priority = TaskPriority(rawValue: p) ?? tasks[idx].priority }
        if let s = args["status"]?.stringValue   { tasks[idx].status   = TaskStatus(rawValue: s) ?? tasks[idx].status }
        if args["deadline"] != nil               { tasks[idx].lastNudgedAt = nil }
        // Cập nhật recurrence: "null" string = xoá; object = đặt mới
        if let recObj = args["recurrence"]?.objectValue {
            let rec = parseRecurrence(recObj)
            tasks[idx].recurrence = rec
            tasks[idx].nextFireAt = rec?.nextDate(after: Date())
            tasks[idx].lastNudgedAt = nil
        } else if case .string(let s) = args["recurrence"], s == "null" {
            tasks[idx].recurrence = nil
            tasks[idx].nextFireAt = nil
        }
        try upsertTask(tasks[idx])
        let due = tasks[idx].deadline.map { ", deadline \(localString($0))" } ?? ""
        return .string("Updated task \(id)\(due)")

    case "log_progress":
        guard let id = args["id"]?.stringValue,
              let note = args["note"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id and note required"])
        }
        var tasks = try loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        tasks[idx].progressLog.append(ProgressEntry(ts: Date(), note: note))
        try upsertTask(tasks[idx])
        return .string("Logged progress for \(id)")

    case "complete_task":
        guard let id = args["id"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        var tasks = try loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        tasks[idx].status = .done
        try upsertTask(tasks[idx])
        return .string("Completed task \(id): \(tasks[idx].title)")

    case "delete_task":
        guard let id = args["id"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        var tasks = try loadTasks()
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "task not found"])
        }
        let removed = tasks.remove(at: idx)
        try deleteTaskRow(removed.id)
        return .string("Deleted task \(id): \(removed.title)")

    case "read_ledger":
        let ledgerPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/ledger.jsonl")
        guard let content = try? String(contentsOf: ledgerPath) else {
            return .string("(ledger empty)")
        }
        let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        let limit = 50
        // ts lưu UTC; đổi sang giờ địa phương trước khi đưa bộ não.
        let tsRe = try? NSRegularExpression(pattern: #""ts":"([^"]+)""#)
        let recent = lines.suffix(limit).map { line -> String in
            let ns = line as NSString
            guard let m = tsRe?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  let d = parseLocalOrISO(ns.substring(with: m.range(at: 1))) else { return line }
            return ns.replacingCharacters(in: m.range, with: "\"ts\":\"\(localISO(d))\"")
        }.joined(separator: "\n")
        return .string(recent)

    case "add_inbox":
        guard let content = args["content"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "content required"])
        }
        let extracted = args["extracted"]?.objectValue ?? [:]
        let id = try addInbox(content: content, extracted: extracted)
        let topic = extracted["topic"]?.stringValue ?? "(no topic)"
        let category = extracted["category"]?.stringValue ?? "(uncategorized)"
        return .string("Saved to inbox: id=\(id), topic=\(topic), category=\(category)")

    case "get_saved_chat":
        // Tin Teams app đã lưu mỗi lần đọc một chat (bảng teams_messages, schema v4).
        let db = try openAppDB()
        defer { sqlite3_close(db) }
        guard tableExists(db, "teams_messages") else {
            throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey:
                "db_not_migrated: chưa có bảng teams_messages. Nhờ người dùng mở lại app DeskBuddy."])
        }
        func col(_ st: OpaquePointer?, _ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
        func bindText(_ st: OpaquePointer?, _ i: Int32, _ v: String) {
            sqlite3_bind_text(st, i, (v as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard let chat = args["chat"]?.stringValue, !chat.isEmpty else {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT chat, COUNT(*), MAX(seen_at) FROM teams_messages GROUP BY chat ORDER BY MAX(seen_at) DESC LIMIT 100", -1, &st, nil) == SQLITE_OK else {
                throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
            }
            defer { sqlite3_finalize(st) }
            var chats: [JSONValue] = []
            while sqlite3_step(st) == SQLITE_ROW {
                var o: [String: JSONValue] = ["chat": .string(col(st, 0) ?? ""), "messages": .int(Int(sqlite3_column_int(st, 1)))]
                if let s = col(st, 2), let d = parseLocalOrISO(s) { o["last_read"] = .string(localString(d)) }
                chats.append(.object(o))
            }
            return .object(["chats": .array(chats), "note": .string("Pass chat (substring of a name above) to get its messages.")])
        }
        let limit = args["limit"].flatMap { if case .int(let i) = $0 { return i }; return nil } ?? 50
        var st: OpaquePointer?
        let sql = """
        SELECT chat, day, time, sender, text, seen_at FROM teams_messages
        WHERE chat LIKE ? ORDER BY ord DESC LIMIT ?
        """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
            throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
        }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, "%\(chat)%")
        sqlite3_bind_int(st, 2, Int32(max(1, min(limit, 500))))
        var rows: [JSONValue] = []
        var names = Set<String>()
        var newest = ""
        while sqlite3_step(st) == SQLITE_ROW {
            names.insert(col(st, 0) ?? "")
            if let s = col(st, 5), s > newest { newest = s }
            rows.append(.object(["chat": .string(col(st, 0) ?? ""), "date": .string(col(st, 1) ?? ""),
                                 "time": .string(col(st, 2) ?? ""), "sender": .string(col(st, 3) ?? ""),
                                 "text": .string(col(st, 4) ?? "")]))
        }
        rows.reverse()   // cũ → mới
        var res: [String: JSONValue] = ["chats_matched": .array(names.sorted().map { .string($0) }),
                                        "count": .int(rows.count), "messages": .array(rows),
                                        "note": .string("Saved copy from the last time this chat was open in Teams; newer messages may be missing.")]
        if let d = parseLocalOrISO(newest) { res["last_read"] = .string(localString(d)) }
        if rows.isEmpty { res["note"] = .string("No saved messages for this chat. Call get_saved_chat without chat to list saved chats, or ask the user to open that chat once.") }
        return .object(res)

    case "get_saved_calendar":
        // Lịch app đã lưu mỗi khi đọc được Teams Calendar (bảng calendar_events, schema v3).
        let db = try openAppDB()
        defer { sqlite3_close(db) }
        guard tableExists(db, "calendar_events") else {
            throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey:
                "db_not_migrated: chưa có bảng calendar_events. Nhờ người dùng mở lại app DeskBuddy."])
        }
        let tz = TimeZone.current
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let dayF = DateFormatter(); dayF.locale = Locale(identifier: "en_US_POSIX"); dayF.timeZone = tz; dayF.dateFormat = "yyyy-MM-dd"
        let today = dayF.string(from: Date())
        let from = args["from"]?.stringValue ?? today
        let to = args["to"]?.stringValue ?? dayF.string(from: cal.date(byAdding: .day, value: 7, to: Date()) ?? Date())
        var stmt: OpaquePointer?
        let sql = """
        SELECT date_iso, weekday, start, end, title, organizer, status, flags, seen_at
        FROM calendar_events WHERE date_iso >= ? AND date_iso <= ? ORDER BY date_iso, start_at
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
        }
        defer { sqlite3_finalize(stmt) }
        for (i, v) in [from, to].enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), (v as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        func col(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
        var events: [JSONValue] = []
        var newest = ""
        while sqlite3_step(stmt) == SQLITE_ROW {
            var o: [String: JSONValue] = [
                "date_iso": .string(col(0) ?? ""), "weekday": .string(col(1) ?? ""),
                "start": .string(col(2) ?? ""), "end": .string(col(3) ?? ""), "title": .string(col(4) ?? ""),
            ]
            if let v = col(5) { o["organizer"] = .string(v) }
            if let v = col(6) { o["status"] = .string(v) }
            if let v = col(7) { o["flags"] = .string(v) }
            if let s = col(8), s > newest { newest = s }
            events.append(.object(o))
        }
        var res: [String: JSONValue] = ["from": .string(from), "to": .string(to), "count": .int(events.count), "events": .array(events)]
        if let d = parseLocalOrISO(newest) { res["saved_at"] = .string(localString(d)) }
        if events.isEmpty { res["note"] = .string("Chưa có lịch đã lưu cho khoảng này. Nhờ người dùng mở tab Calendar trong Teams một lần (app tự lưu), rồi gọi list_teams_calendar.") }
        return .object(res)

    case "delete_inbox":
        guard let id = args["id"]?.stringValue, !id.isEmpty else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "id required"])
        }
        let db = try openInboxDB()
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM inbox WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else {
            throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "delete failed"])
        }
        guard sqlite3_changes(db) > 0 else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "inbox item not found: \(id) (ids come from search_inbox)"])
        }
        return .string("Deleted inbox item \(id)")

    case "search_inbox":
        let query = args["query"]?.stringValue ?? ""
        let filters = args["filters"]?.objectValue
        let results = try searchInbox(query: query, filters: filters)
        return .array(results)

    case "teams_find":
        guard let query = args["query"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "query required"])
        }
        return try appSocketCall("teams.find", params: ["query": query])

    case "list_teams_chats":
        let params: [String: Any?] = ["filter": args["filter"]?.stringValue,
                                      "limit": { if case .int(let i) = args["limit"] { return i }; return nil }()]
        return try appSocketCall("teams.listChats", params: params.compactMapValues { $0 })

    case "list_teams_calendar":
        let params2: [String: Any?] = ["date": args["date"]?.stringValue,
                                       "from": args["from"]?.stringValue, "to": args["to"]?.stringValue]
        return try appSocketCall("teams.listCalendar", params: params2.compactMapValues { $0 }, timeout: 70)

    case "read_teams_today":
        let p: [String: Any?] = [
            "since": args["since"]?.stringValue,
            "skip": { if case .array(let a) = args["skip"] { return a.compactMap { $0.stringValue } }; return nil }(),
            "include_muted": { if case .bool(let b) = args["include_muted"] { return b }; return nil }(),
        ]
        return try appSocketCall("teams.readToday", params: p.compactMapValues { $0 }, timeout: 70)

    case "read_teams_chat":
        let params3: [String: Any?] = ["date": args["date"]?.stringValue,
                                       "chat": args["chat"]?.stringValue,
                                       "keep_unread": { if case .bool(let b) = args["keep_unread"] { return b }; return nil }(),
                                       "limit": { if case .int(let i) = args["limit"] { return i }; return nil }()]
        return try appSocketCall("teams.readChat", params: params3.compactMapValues { $0 })

    case "debug_teams":
        return try appSocketCall("teams.debug", params: [:])

    case "teams_snapshot":
        var inc = false
        if case .bool(let b) = args["include_text"] { inc = b }
        return try appSocketCall("teams.snapshot", params: ["include_text": inc], timeout: 30)

    case "diagnose":
        return try appSocketCall("diag.run", params: [:], timeout: 40)

    case "list_meetings":
        return try listMeetings(since: args["since"]?.stringValue,
                                limit: { if case .int(let i) = args["limit"] { return i }; return nil }())

    case "get_transcript":
        guard let mid = { if case .int(let i) = args["meeting_id"] { return i };
                           if let s = args["meeting_id"]?.stringValue { return Int(s) }; return nil }() else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "meeting_id required"])
        }
        return try getTranscript(meetingId: Int64(mid),
                                 from: args["from"]?.stringValue,
                                 to: args["to"]?.stringValue)

    case "search_meetings":
        guard let query = args["query"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "query required"])
        }
        return try searchMeetings(query: query, since: args["since"]?.stringValue)

    case "get_meeting_actions":
        let mid: Int64? = { if case .int(let i) = args["meeting_id"] { return Int64(i) };
                             if let s = args["meeting_id"]?.stringValue { return Int64(s) }; return nil }()
        let mineOnly: Bool = { if case .bool(let b) = args["mine_only"] { return b }; return false }()
        return try getMeetingActions(meetingId: mid, mineOnly: mineOnly,
                                     from: args["from"]?.stringValue, to: args["to"]?.stringValue)

    case "save_meeting_summary":
        guard let mid = { if case .int(let i) = args["meeting_id"] { return Int64(i) };
                           if let s = args["meeting_id"]?.stringValue { return Int64(s) }; return nil }(),
              let markdown = args["markdown"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "meeting_id and markdown required"])
        }
        let actions: [[String: JSONValue]] = { if case .array(let a) = args["actions"] { return a.compactMap { $0.objectValue } }; return [] }()
        return try saveMeetingSummary(meetingId: mid, markdown: markdown, actions: actions)

    case "permission_prompt":
        // Claude (--permission-prompt-tool) hỏi quyền → app hiện thẻ Allow trong chat.
        // Trả về chuỗi JSON {"behavior":"allow","updatedInput":…} | {"behavior":"deny","message":…}.
        let toolName = args["tool_name"]?.stringValue ?? "?"
        let input = args["input"].map(jsonValueToAny) ?? [String: Any]()
        var params: [String: Any] = ["tool_name": toolName, "input": input]
        if let tuid = args["tool_use_id"]?.stringValue { params["tool_use_id"] = tuid }
        do {
            let r = try appSocketCall("permission.ask", params: params, timeout: 130)
            let enc = JSONEncoder()
            return .string(String(data: try enc.encode(r), encoding: .utf8) ?? "{}")
        } catch {
            mcpLog("permission_prompt failed: \(error.localizedDescription)")
            let deny: [String: String] = [
                "behavior": "deny",
                "message": "Không hỏi được quyền vì app DeskBuddy không phản hồi (\(error.localizedDescription)). Báo người dùng mở lại app.",
            ]
            let data = (try? JSONSerialization.data(withJSONObject: deny)) ?? Data()
            return .string(String(data: data, encoding: .utf8) ?? "{}")
        }

    case "get_version":
        let binPath = CommandLine.arguments[0]
        var buildTime = "unknown"
        if let attrs = try? FileManager.default.attributesOfItem(atPath: binPath),
           let mtime = attrs[.modificationDate] as? Date {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
            buildTime = f.string(from: mtime)
        }
        return .string("DeskBuddyMCP | path: \(binPath) | built: \(buildTime) | pid: \(ProcessInfo.processInfo.processIdentifier)")

    default:
        throw NSError(domain: "", code: -32601, userInfo: [NSLocalizedDescriptionKey: "Unknown tool \(name)"])
    }
}

// MARK: - Helpers

func parseRecurrence(_ obj: JSONObject?) -> Recurrence? {
    guard let obj, let freq = obj["freq"]?.stringValue else { return nil }
    let at = obj["at"]?.stringValue ?? "00:00"
    let days = obj["days"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue } }; return nil }
    let dom = obj["day_of_month"].flatMap { if case .int(let i) = $0 { return i }; return nil }
    let every = obj["every"].flatMap { if case .int(let i) = $0 { return i }; return nil }
    let unit = obj["unit"]?.stringValue
    let maxOcc = obj["max_occurrences"].flatMap { if case .int(let i) = $0 { return i }; return nil }
    return Recurrence(freq: freq, at: at, days: days, dayOfMonth: dom, every: every, unit: unit, maxOccurrences: maxOcc)
}

func parseDate(_ s: String?) -> Date? {
    guard let s else { return nil }
    let f = ISO8601DateFormatter()
    return f.date(from: s)
}

/// Deadline từ bộ não. Nhận ISO có offset/Z (có thể có phần lẻ giây); không có offset
/// thì hiểu là giờ ĐỊA PHƯƠNG (trước đây trả nil → mất deadline âm thầm); chỉ có ngày → 23:59
/// địa phương. Chuỗi rỗng = xoá deadline. Sai định dạng → lỗi để bộ não sửa.
func deadlineArg(_ s: String?) throws -> Date? {
    guard let raw = s?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
    if let d = parseLocalOrISO(raw) { return d }
    throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey:
        "invalid deadline \"\(raw)\": use local time with offset, e.g. \(localISO(Date()))"])
}

func parseLocalOrISO(_ s: String, tz: TimeZone = .current) -> Date? {
    let iso = ISO8601DateFormatter()
    if let d = iso.date(from: s) { return d }
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = iso.date(from: s) { return d }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = tz
    for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
        f.dateFormat = fmt
        if let d = f.date(from: s) { return d }
    }
    f.dateFormat = "yyyy-MM-dd"
    if let day = f.date(from: s) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.date(bySettingHour: 23, minute: 59, second: 0, of: day)
    }
    return nil
}

/// ISO8601 theo múi giờ máy, ví dụ 2026-12-02T17:00:00+07:00 (không đưa UTC cho bộ não).
func localISO(_ d: Date, tz: TimeZone = .current) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = tz
    return f.string(from: d)
}

func isoString(_ d: Date) -> String {
    ISO8601DateFormatter().string(from: d)
}

func localString(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm (Z)"
    f.timeZone = TimeZone.current
    return f.string(from: d)
}

func parseRule(_ obj: JSONObject?) -> ReminderRule? {
    guard let obj else { return nil }
    let offsets = obj["offsets"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue } }; return nil }
    let template = obj["template"]?.stringValue
    let needsBrain = { if case .bool(let b) = obj["needs_brain"] { return b }; return false }()
    return ReminderRule(offsets: offsets, template: template, needsBrain: needsBrain)
}

// read_teams_chat: gửi URL scheme cho DeskBuddy app (có AX permission) xử lý
// MARK: - App Socket Client

func appSocketCall(_ method: String, params: [String: Any], timeout: Int = 30) throws -> JSONValue {
    let runDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/run")
    let sockPath = runDir.appendingPathComponent("app.sock").path
    let tokenPath = runDir.appendingPathComponent("token").path

    guard FileManager.default.fileExists(atPath: sockPath) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "app_not_running: DeskBuddy app không chạy (không thấy socket). Nhờ người dùng mở lại app DeskBuddy."])
    }
    guard let token = try? String(contentsOfFile: tokenPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "DeskBuddy token not found"])
    }

    let reqId = UUID().uuidString
    var req: [String: Any] = ["id": reqId, "token": token, "method": method]
    if !params.isEmpty { req["params"] = params }
    guard let reqData = try? JSONSerialization.data(withJSONObject: req),
          var reqStr = String(data: reqData, encoding: .utf8)
    else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Failed to encode request"])
    }
    reqStr += "\n"

    // Connect BSD unix socket
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Failed to create socket"])
    }
    defer { close(fd) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = sockPath.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        pathBytes.withUnsafeBytes { src in
            buf.copyMemory(from: UnsafeRawBufferPointer(start: src.baseAddress,
                                                        count: min(src.count, maxLen - 1)))
        }
    }
    let connectResult = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectResult == 0 else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "app_not_running: Không kết nối được socket của app DeskBuddy. Nhờ người dùng mở lại app."])
    }

    var tv = timeval(tv_sec: timeout, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    // Send request
    reqStr.withCString { _ = write(fd, $0, strlen($0)) }

    // Read response — loop until newline or EOF
    var buf = Data()
    var tmp = [UInt8](repeating: 0, count: 8192)
    while true {
        let n = read(fd, &tmp, tmp.count)
        if n <= 0 { break }
        buf.append(contentsOf: tmp[..<n])
        if buf.contains(UInt8(ascii: "\n")) { break }
    }

    // Debug: include raw bytes in error if parse fails
    guard !buf.isEmpty else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Empty response from app (timeout or app didn't respond)"])
    }
    let lineData = buf.split(separator: UInt8(ascii: "\n"), maxSplits: 1).first.map { Data($0) } ?? buf
    guard let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
        let preview = String(data: lineData.prefix(200), encoding: .utf8) ?? "<binary>"
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON from app: \(preview)"])
    }

    if let err = json["error"] as? String {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: err])
    }

    guard let result = json["result"] else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "No result in response"])
    }

    // Convert Any → JSONValue
    return anyToJSONValue(result)
}

func jsonValueToAny(_ v: JSONValue) -> Any {
    switch v {
    case .string(let s): return s
    case .int(let i): return i
    case .double(let d): return d
    case .bool(let b): return b
    case .null: return NSNull()
    case .array(let a): return a.map(jsonValueToAny)
    case .object(let o): return o.mapValues(jsonValueToAny)
    }
}

/// Log chẩn đoán của MCP: ~/.deskbuddy/logs/mcp.log (cùng thư mục với DiagLog của app).
/// Chỉ ghi tên tool, thời gian, mã lỗi; không ghi nội dung.
func mcpLog(_ msg: String) {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/logs")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("mcp.log")
    if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
       size > 2 * 1024 * 1024 {
        let old = url.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: url, to: old)
    }
    let line = "\(ISO8601DateFormatter().string(from: Date())) [pid \(ProcessInfo.processInfo.processIdentifier)] \(msg)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let fh = FileHandle(forWritingAtPath: url.path) {
        fh.seekToEndOfFile(); fh.write(data); fh.closeFile()
    } else {
        FileManager.default.createFile(atPath: url.path, contents: data)
    }
}

func anyToJSONValue(_ val: Any) -> JSONValue {
    switch val {
    case let s as String:  return .string(s)
    case let i as Int:     return .int(i)
    case let d as Double:  return .double(d)
    case let b as Bool:    return .bool(b)
    case let a as [Any]:   return .array(a.map { anyToJSONValue($0) })
    case let o as [String: Any]: return .object(o.mapValues { anyToJSONValue($0) })
    default: return .null
    }
}

// MARK: - Meetings SQLite

func openMeetingDB() throws -> OpaquePointer {
    var db: OpaquePointer?
    guard sqlite3_open(inboxDBPath, &db) == SQLITE_OK, let db else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Cannot open inbox.db"])
    }
    sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil)
    sqlite3_exec(db, "PRAGMA foreign_keys=ON", nil, nil, nil)
    return db
}

func listMeetings(since: String?, limit: Int?) throws -> JSONValue {
    let db = try openMeetingDB()
    defer { sqlite3_close(db) }
    var sql = "SELECT id, title, started_at, ended_at, status, source FROM meetings"
    var conds: [String] = []
    if let s = since.flatMap(dbTimeFilter) { conds.append("started_at >= '\(s)'") }
    if !conds.isEmpty { sql += " WHERE " + conds.joined(separator: " AND ") }
    sql += " ORDER BY started_at DESC"
    if let l = limit { sql += " LIMIT \(l)" }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return .array([]) }
    defer { sqlite3_finalize(stmt) }
    var rows: [JSONValue] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        // Cột NULL (vd. ended_at lúc đang ghi) → sqlite3_column_text trả nil; String(cString:) với nil làm MCP crash.
        func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        let startedAt = col(2)
        let endedAt = col(3)
        var dur = ""
        if !endedAt.isEmpty, let s = parseISO(startedAt), let e = parseISO(endedAt) {
            let mins = Int(e.timeIntervalSince(s) / 60)
            dur = "\(mins) min"
        }
        rows.append(.object([
            "id": .int(Int(sqlite3_column_int64(stmt, 0))),
            "title": .string(col(1)),
            "started_at": .string(startedAt),
            "started_at_local": .string(localString(parseISO(startedAt) ?? Date())),
            "ended_at": .string(endedAt),
            "duration": .string(dur),
            "status": .string(col(4)),
            "source": .string(col(5)),
        ]))
    }
    return .array(rows)
}

func getTranscript(meetingId: Int64, from: String?, to: String?) throws -> JSONValue {
    let db = try openMeetingDB()
    defer { sqlite3_close(db) }
    var sql = "SELECT speaker, text, start_ts, end_ts FROM meeting_lines WHERE meeting_id=?"
    if let f = from.flatMap(dbTimeFilter) { sql += " AND start_ts >= '\(f)'" }
    if let t = to.flatMap(dbTimeFilter)   { sql += " AND start_ts <= '\(t)'" }
    sql += " ORDER BY start_ts ASC"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
    }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int64(stmt, 1, meetingId)
    // Group consecutive lines by same speaker into markdown
    var lines: [(speaker: String, text: String, ts: String)] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        // Cột NULL (vd. ended_at lúc đang ghi) → sqlite3_column_text trả nil; String(cString:) với nil làm MCP crash.
        func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        lines.append((speaker: col(0), text: col(1), ts: col(2)))
    }
    var md = ""
    var prevSpeaker = ""
    for line in lines {
        let ts = formatTranscriptTS(line.ts)
        if line.speaker != prevSpeaker {
            md += "\n**\(line.speaker.isEmpty ? "Unknown" : line.speaker)** `[\(ts)]`\n"
            prevSpeaker = line.speaker
        }
        md += "\(line.text) "
    }
    return .string(md.trimmingCharacters(in: .whitespacesAndNewlines))
}

func searchMeetings(query: String, since: String?) throws -> JSONValue {
    let db = try openMeetingDB()
    defer { sqlite3_close(db) }
    var conds = ["meeting_lines_fts MATCH ?"]
    if let s = since.flatMap(dbTimeFilter) { conds.append("ml.start_ts >= '\(s)'") }
    let sql = """
    SELECT m.id, m.title, m.started_at, snippet(meeting_lines_fts, 0, '**', '**', '…', 20) as snippet,
           ml.start_ts, ml.speaker
    FROM meeting_lines_fts
    JOIN meeting_lines ml ON ml.id = meeting_lines_fts.rowid
    JOIN meetings m ON m.id = ml.meeting_id
    WHERE \(conds.joined(separator: " AND "))
    ORDER BY ml.start_ts DESC LIMIT 20
    """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return .array([]) }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, (query as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    var rows: [JSONValue] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        // Cột NULL (vd. ended_at lúc đang ghi) → sqlite3_column_text trả nil; String(cString:) với nil làm MCP crash.
        func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        rows.append(.object([
            "meeting_id": .int(Int(sqlite3_column_int64(stmt, 0))),
            "meeting_title": .string(col(1)),
            "meeting_started_at_local": .string(localString(parseISO(col(2)) ?? Date())),
            "snippet": .string(col(3)),
            "timestamp_local": .string(localString(parseISO(col(4)) ?? Date())),
            "speaker": .string(col(5)),
        ]))
    }
    return .array(rows)
}

func getMeetingActions(meetingId: Int64?, mineOnly: Bool, from: String?, to: String?) throws -> JSONValue {
    let db = try openMeetingDB()
    defer { sqlite3_close(db) }
    var conds: [String] = []
    if let mid = meetingId { conds.append("meeting_id = \(mid)") }
    if mineOnly { conds.append("is_mine = 1") }
    conds.append("a.status = 'open'")
    let bounds = [from, to].compactMap { $0 }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    guard bounds.allSatisfy({ day in formatter.date(from: day).map { formatter.string(from: $0) == day } == true }),
          from == nil || to == nil || (from ?? "") <= (to ?? "") else {
        throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "Invalid meeting date range"])
    }
    let day = "date(m.started_at, 'localtime')"
    if from != nil { conds.append(day + " >= ?") }
    if to != nil { conds.append(day + " <= ?") }
    let sql = """
    SELECT a.id, a.meeting_id, a.owner, a.task, a.due_text, a.is_mine, \(day), m.title
    FROM meeting_actions a JOIN meetings m ON m.id = a.meeting_id
    WHERE \(conds.joined(separator: " AND ")) ORDER BY a.id
    """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Meeting actions query failed"])
    }
    defer { sqlite3_finalize(stmt) }
    for (i, value) in bounds.enumerated() {
        sqlite3_bind_text(stmt, Int32(i + 1), (value as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    var rows: [JSONValue] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        // Cột NULL (vd. ended_at lúc đang ghi) → sqlite3_column_text trả nil; String(cString:) với nil làm MCP crash.
        func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        rows.append(.object([
            "id": .int(Int(sqlite3_column_int64(stmt, 0))),
            "meeting_id": .int(Int(sqlite3_column_int64(stmt, 1))),
            "meeting_date": .string(col(6)),
            "meeting_title": .string(col(7)),
            "owner": .string(col(2)),
            "task": .string(col(3)),
            "due_text": .string(col(4)),
            "is_mine": .bool(sqlite3_column_int(stmt, 5) != 0),
        ]))
    }
    return .array(rows)
}

func saveMeetingSummary(meetingId: Int64, markdown: String, actions: [[String: JSONValue]]) throws -> JSONValue {
    let db = try openMeetingDB()
    defer { sqlite3_close(db) }
    // Update meeting status
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "UPDATE meetings SET status='summarized' WHERE id=?", -1, &stmt, nil) == SQLITE_OK else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
    }
    sqlite3_bind_int64(stmt, 1, meetingId)
    sqlite3_step(stmt)
    sqlite3_finalize(stmt)
    // Insert actions
    var inserted = 0
    for action in actions {
        guard let task = action["task"]?.stringValue else { continue }
        let owner = action["owner"]?.stringValue ?? ""
        let dueText = action["due_text"]?.stringValue ?? ""
        let isMine: Int32 = { if case .bool(let b) = action["is_mine"] { return b ? 1 : 0 }; return 0 }()
        var s2: OpaquePointer?
        guard sqlite3_prepare_v2(db,
            "INSERT INTO meeting_actions (meeting_id, owner, task, due_text, is_mine) SELECT ?1,?2,?3,?4,?5 WHERE NOT EXISTS (SELECT 1 FROM meeting_actions WHERE meeting_id=?1 AND trim(task)=trim(?3) COLLATE NOCASE AND is_mine=?5)",
            -1, &s2, nil) == SQLITE_OK else { continue }
        sqlite3_bind_int64(s2, 1, meetingId)
        func bindStr(_ i: Int32, _ v: String) {
            sqlite3_bind_text(s2, i, (v as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        bindStr(2, owner); bindStr(3, task); bindStr(4, dueText)
        sqlite3_bind_int(s2, 5, isMine)
        if sqlite3_step(s2) == SQLITE_DONE { inserted += Int(sqlite3_changes(db)) }
        sqlite3_finalize(s2)
    }
    // Write summary to ~/.deskbuddy/meetings/<id>_summary.md for now
    // (Phase D full flow: write to notes table when it exists)
    let summaryDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/meetings")
    try? FileManager.default.createDirectory(at: summaryDir, withIntermediateDirectories: true)
    let summaryFile = summaryDir.appendingPathComponent("\(meetingId)_summary.md")
    try markdown.write(to: summaryFile, atomically: true, encoding: .utf8)
    _ = try? appSocketCall("meeting.saved", params: ["id": meetingId], timeout: 5)
    return .string("Saved summary for meeting \(meetingId), \(inserted) action(s) inserted. Summary at \(summaryFile.path)")
}

private func parseISO(_ s: String) -> Date? {
    guard !s.isEmpty else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

/// Đổi mốc thời gian bộ não gửi (ISO có offset như +07:00, hoặc chỉ ngày yyyy-MM-dd theo giờ máy)
/// sang đúng dạng app lưu trong DB (UTC, "…Z" có phần lẻ giây) để so sánh chuỗi cho đúng.
/// Chuỗi không đọc được → nil (bỏ bộ lọc, không nhét chuỗi lạ vào SQL).
func dbTimeFilter(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespaces)
    var date = parseISO(t)
    if date == nil {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: t) { date = d; break }
        }
    }
    guard let d = date else { return nil }
    let out = ISO8601DateFormatter()
    out.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return out.string(from: d)
}

private func formatTranscriptTS(_ iso: String) -> String {
    guard let d = parseISO(iso) else { return iso }
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: d)
}

// MARK: - Inbox SQLite

let inboxDBPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".deskbuddy/inbox.db").path

/// Mở database duy nhất của app. Bảng do app tạo bằng migration (MeetingStore), MCP không CREATE.
func openAppDB() throws -> OpaquePointer {
    var db: OpaquePointer?
    guard sqlite3_open(inboxDBPath, &db) == SQLITE_OK, let db else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "db_open_failed: Không mở được ~/.deskbuddy/inbox.db"])
    }
    sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil)
    sqlite3_exec(db, "PRAGMA foreign_keys=ON", nil, nil, nil)
    sqlite3_busy_timeout(db, 2000)
    return db
}

func tableExists(_ db: OpaquePointer, _ name: String) -> Bool {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE name=?", -1, &stmt, nil) == SQLITE_OK else { return false }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_text(stmt, 1, (name as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    return sqlite3_step(stmt) == SQLITE_ROW
}

func openInboxDB() throws -> OpaquePointer {
    let db = try openAppDB()
    guard tableExists(db, "inbox") else {
        sqlite3_close(db)
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey:
            "db_not_migrated: Database chưa có bảng inbox. Nhờ người dùng mở (hoặc mở lại) app DeskBuddy một lần."])
    }
    return db
}

func addInbox(content: String, extracted: JSONObject) throws -> String {
    let db = try openInboxDB()
    defer { sqlite3_close(db) }

    let id = UUID().uuidString
    let date = extracted["date"]?.stringValue ?? isoString(Date())
    let category = extracted["category"]?.stringValue ?? ""
    let topic = extracted["topic"]?.stringValue ?? ""
    let people = extracted["people"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue }.joined(separator: ", ") }; return nil } ?? ""
    let tags = extracted["tags"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue }.joined(separator: ", ") }; return nil } ?? ""
    let actionItems = extracted["action_items"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue }.joined(separator: "\n") }; return nil } ?? ""
    let links = extracted["links"].flatMap { if case .array(let a) = $0 { return a.compactMap { $0.stringValue }.joined(separator: " ") }; return nil } ?? ""

    let sql = "INSERT INTO inbox(id, date, category, topic, people, tags, action_items, links, content) VALUES (?,?,?,?,?,?,?,?,?)"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare failed"])
    }
    defer { sqlite3_finalize(stmt) }

    func bind(_ idx: Int32, _ val: String) {
        sqlite3_bind_text(stmt, idx, (val as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    bind(1, id); bind(2, date); bind(3, category); bind(4, topic)
    bind(5, people); bind(6, tags); bind(7, actionItems); bind(8, links); bind(9, content)

    guard sqlite3_step(stmt) == SQLITE_DONE else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "insert failed"])
    }
    return id
}

func searchInbox(query: String, filters: JSONObject?) throws -> [JSONValue] {
    let db = try openInboxDB()
    defer { sqlite3_close(db) }

    var conditions: [String] = []
    var bindings: [String] = []

    if !query.isEmpty {
        conditions.append("inbox MATCH ?")
        bindings.append(query)
    }

    // Filters via rowid subquery workaround (FTS5 doesn't support WHERE on unindexed cols directly in MATCH)
    // Use auxiliary function approach: filter post-fetch
    let sql: String
    if conditions.isEmpty {
        sql = "SELECT id, date, category, topic, people, tags, action_items, links, content FROM inbox ORDER BY date DESC LIMIT 50"
    } else {
        sql = "SELECT id, date, category, topic, people, tags, action_items, links, content FROM inbox WHERE \(conditions.joined(separator: " AND ")) ORDER BY date DESC LIMIT 50"
    }

    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "prepare search failed"])
    }
    defer { sqlite3_finalize(stmt) }

    for (i, val) in bindings.enumerated() {
        sqlite3_bind_text(stmt, Int32(i + 1), (val as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    var results: [JSONValue] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        // Cột NULL (vd. ended_at lúc đang ghi) → sqlite3_column_text trả nil; String(cString:) với nil làm MCP crash.
        func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        let entry: JSONObject = [
            "id": .string(col(0)),
            "date": .string(col(1)),
            "category": .string(col(2)),
            "topic": .string(col(3)),
            "people": .string(col(4)),
            "tags": .string(col(5)),
            "action_items": .string(col(6)),
            "links": .string(col(7)),
            "content": .string(col(8)),
        ]

        // Apply post-fetch filters (unindexed cols)
        if let f = filters {
            if let cat = f["category"]?.stringValue, !cat.isEmpty, col(2) != cat { continue }
            if let topic = f["topic"]?.stringValue, !topic.isEmpty, !col(3).lowercased().contains(topic.lowercased()) { continue }
            if let people = f["people"]?.stringValue, !people.isEmpty, !col(4).contains(people) { continue }
            if let from = f["date_from"]?.stringValue, !from.isEmpty, col(1) < from { continue }
            if let to = f["date_to"]?.stringValue, !to.isEmpty, col(1) > to { continue }
        }

        results.append(.object(entry))
    }
    return results
}

func toolDefinitions() -> [JSONValue] {
    [
        toolDef("propose_memory_change", "Ask in chat before changing one personal preference. Only saved means success. Do not retry cancellation.", [
            "file": ("string", "memory or personality", true),
            "old": ("string", "Exact existing bullet including - prefix, empty to append", true),
            "new": ("string", "New bullet starting with - and space, empty to forget", true),
        ]),
        toolDef("add_task", "Add a task to DeskBuddy task store", [
            "title": ("string", "Task title", true),
            "note": ("string", "Optional detail", false),
            "deadline": ("string", "ISO8601 deadline with local offset, e.g. 2026-11-29T17:00:00+07:00", false),
            "priority": ("string", "low|medium|high", false),
            "kind": ("string", "task|project|incident", false),
            "recurrence": ("object", "{freq:daily|weekly|monthly|weekdays|interval, at?:HH:mm, days?:[mon..sun], day_of_month?:1-31, every?:N, unit?:minutes|hours, max_occurrences?:N}", false),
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
        toolDef("delete_task", "Permanently remove a task", [
            "id": ("string", "Task ID", true),
        ]),
        toolDef("read_ledger", "Read recent ledger entries (last 50 lines)", [:]),
        toolDef("get_saved_chat", "Teams messages DeskBuddy saved the last times each chat was open (saved automatically by read_teams_chat). Use for questions about a chat that is not open right now. Without chat: lists saved chats. Always say when it was last read (last_read).", [
            "chat": ("string", "Substring of the chat name, e.g. 'La, Vy' or 'Backlog'", false),
            "limit": ("integer", "Max messages, newest kept (default 50)", false),
        ]),
        toolDef("get_saved_calendar", "Calendar events DeskBuddy saved the last time the Teams Calendar tab was visible (the app saves automatically every time it reads the calendar). Use when list_teams_calendar returns wrong_tab, or for days outside the visible week. Each event has date_iso and weekday: use as-is. Mention saved_at if it is not from today.", [
            "from": ("string", "yyyy-MM-dd, default today", false),
            "to": ("string", "yyyy-MM-dd inclusive, default today+7", false),
        ]),
        toolDef("delete_inbox", "Delete an inbox item by id (from search_inbox). Use it to remove a wrong or duplicate item before saving a corrected one. This is NOT delete_task.", [
            "id": ("string", "Inbox item id", true),
        ]),
        toolDef("add_inbox", "Save an item to the inbox (notes, links, decisions, images, etc.) with extracted metadata. Do not save calendar events here (read the calendar live instead). To fix a saved item: delete_inbox then add_inbox.", [
            "content": ("string", "Raw text or description of the item", true),
            "extracted": ("object", "Extracted fields: {topic, people:[], tags:[], action_items:[], links:[], date (ISO8601), category}", true),
        ]),
        toolDef("search_inbox", "Search inbox by keyword and optional filters", [
            "query": ("string", "FTS5 keyword query (empty string returns all)", true),
            "filters": ("object", "Optional: {category?, topic? (substring match), date_from? (ISO8601), date_to? (ISO8601), people?}", false),
        ]),
        toolDef("list_teams_chats", "List Teams chats from the sidebar. CALL IT RIGHT AWAY, do not ask the user first whether Teams is open. Only if it returns an error, tell the user the one-line fix in the error (code: teams_not_running | ax_permission_missing | window_not_found | wrong_tab | ax_timeout). Result is partial (only what Teams shows on screen). Afterwards you may use add_inbox to save important unread chats.", [
            "filter": ("string", "Optional: 'Meeting chat' | 'Chat' | 'Group chat'", false),
            "limit": ("integer", "Max results", false),
        ]),
        toolDef("list_teams_calendar", "Teams calendar events for a date range. CALL IT RIGHT AWAY for any schedule question (do not answer from inbox or memory, they go stale). If the Calendar tab is not open, the app opens it by itself, pages week by week (from/to up to 8 weeks: 'this month' = first..last day of the month), then goes back to the user's tab (~1-2 s per week). Results are saved automatically. Only if it errors, use get_saved_calendar. Each event has date_iso and weekday (Thứ 2…Chủ nhật): use them as-is, NEVER work out weekdays yourself.", [
            "date": ("string", "One day: 'today', 'tomorrow', '2026-12-03', or a substring like 'December 3'. Omit with from/to omitted = this week", false),
            "from": ("string", "Range start yyyy-MM-dd (e.g. next week, this month)", false),
            "to": ("string", "Range end yyyy-MM-dd", false),
        ]),
        toolDef("read_teams_today", "Digest of Teams chats in a time range: the app opens EVERY chat whose last message is since `since` (scrolls the sidebar if needed, skips muted by default), reads the messages, keeps unread chats unread, and switches back to the user's chat at the end. ~2-3 s per chat, ~30 s per call. If done=false, call again with the same since and skip = all chat names read so far, until done=true. Then summarise: what needs the user's reply/action first (questions to them, @mentions, deadlines), then FYI. Mention now_marked_read and list_may_be_incomplete if present.", [
            "since": ("string", "'today' (default), 'yesterday', 'week' (last 7 days) or yyyy-MM-dd", false),
            "skip": ("array", "Chat names already read in previous calls of this digest", false),
            "include_muted": ("boolean", "Also read muted chats (default false)", false),
        ]),
        toolDef("read_teams_chat", "Read the messages of the chat that is currently open in Teams. CALL IT RIGHT AWAY, never ask 'is the chat open?' first. Only if it returns an error code (no_chat_open, wrong_tab, teams_not_running, ax_permission_missing, ...) relay the one-line fix from the error and offer to retry. Result is partial (only visible messages) and is saved automatically (see get_saved_chat), so do not copy chats into the inbox. To read ANOTHER chat, pass chat=<name>: the app opens it in the Teams sidebar (works with Teams in the background), reads it, marks it unread again if it was unread, and switches back to the user's chat. Use chat= when the user asks for fresh messages; for older context get_saved_chat is enough. Never claim you sent or replied to anything: this only reads.", [
            "chat": ("string", "Optional: name (or unique part) of a chat in the Teams sidebar to open and read", false),
            "keep_unread": ("boolean", "Default true: if the chat was unread, mark it unread again after reading", false),
            "date": ("string", "Filter: 'today' = all of today's messages (the app scrolls the chat up by itself until it reaches older messages); omit = only the messages currently visible", false),
            "limit": ("integer", "Max messages to return, newest kept (default: all visible)", false),
        ]),
        toolDef("teams_find", "Debug: search the Teams AX tree for text (bounded). Returns role/identifier/DOM class of matches. Use only when diagnosing why another Teams tool fails.", [
            "query": ("string", "Text to search for", true),
        ]),
        toolDef("debug_teams", "Debug: AX permission, Teams running/version, windows (main / meeting candidates / has WebArea).", [:]),
        toolDef("teams_snapshot", "Debug: save the Teams AX tree structure to ~/.deskbuddy/debug/ (text replaced by its length unless include_text=true; only set include_text when the user explicitly agrees). Returns the file path.", [
            "include_text": ("boolean", "Include real text (contains chat/meeting content)", false),
        ]),
        toolDef("diagnose", "Run DeskBuddy self-checks (claude CLI, MCP socket, Accessibility, Teams, meeting window, caption pane, database, cloud-sync folder). Call this when the user says something does not work, then summarise the failing items and their fixes.", [:]),
        toolDef("list_meetings", "List recent meetings", [
            "since": ("string", "ISO8601 date filter (e.g. 2026-11-01)", false),
            "limit": ("integer", "Max results (default 20)", false),
        ]),
        toolDef("get_transcript", "Get transcript of a meeting as markdown. Use from/to to paginate long meetings (15-min chunks).", [
            "meeting_id": ("integer", "Meeting ID from list_meetings", true),
            "from": ("string", "ISO8601 start time filter", false),
            "to": ("string", "ISO8601 end time filter", false),
        ]),
        toolDef("search_meetings", "Search meeting transcripts using full-text search", [
            "query": ("string", "Search query", true),
            "since": ("string", "ISO8601 date filter", false),
        ]),
        toolDef("get_meeting_actions", "Get open action items by meeting date, independent of due date", [
            "from": ("string", "First local meeting day yyyy-MM-dd inclusive", false),
            "to": ("string", "Last local meeting day yyyy-MM-dd inclusive", false),
            "meeting_id": ("integer", "Filter by specific meeting (omit for all)", false),
            "mine_only": ("boolean", "Only return actions assigned to me", false),
        ]),
        toolDef("save_meeting_summary", "Save AI-generated summary and action items for a meeting", [
            "meeting_id": ("integer", "Meeting ID", true),
            "markdown": ("string", "Summary in markdown format", true),
            "actions": ("array", "[{owner?, task, due_text?, is_mine?}]", false),
        ]),
        toolDef("permission_prompt", "Internal: asks the DeskBuddy user to approve a tool call (used by --permission-prompt-tool). Do not call directly.", [
            "tool_name": ("string", "Tool that needs permission", true),
            "input": ("object", "The tool input", true),
            "tool_use_id": ("string", "Tool use id", false),
        ]),
        toolDef("get_version", "Get MCP binary version info (build time, path). Use to verify which binary is running.", [:]),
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
mcpLog("start \(CommandLine.arguments[0])")

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    guard let data = line.data(using: .utf8),
          let req = try? dec.decode(Request.self, from: data) else { continue }

    // JSON-RPC: notification (không có id, ví dụ notifications/initialized) thì KHÔNG trả lời.
    // Trước đây trả lỗi "Method not found" cho cả notification.
    let isNotification: Bool = {
        guard let id = req.id else { return true }
        if case .null = id { return true }
        return false
    }()
    if isNotification {
        _ = try? handle(method: req.method, params: req.params)
        continue
    }
    let reqId = req.id
    var resp = Response(id: reqId)
    let started = Date()
    let toolName = req.method == "tools/call" ? (req.params?["name"]?.stringValue ?? "?") : nil
    do {
        resp.result = try handle(method: req.method, params: req.params)
        if let t = toolName { mcpLog("tool \(t) ok \(Int(Date().timeIntervalSince(started) * 1000))ms") }
        else if req.method == "initialize" || req.method == "tools/list" { mcpLog("\(req.method) ok") }
    } catch let e as NSError {
        resp.error = RPCError(code: e.code == 0 ? -32603 : e.code,
                              message: e.localizedDescription)
        mcpLog("\(toolName.map { "tool \($0)" } ?? req.method) ERROR \(Int(Date().timeIntervalSince(started) * 1000))ms: \(e.localizedDescription)")
    }

    if let out = try? enc.encode(resp), let str = String(data: out, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
}
