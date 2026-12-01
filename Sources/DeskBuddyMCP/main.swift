import Foundation
import SQLite3
import AppKit
import ApplicationServices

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
            createdAt: Date(),
            recurrence: parseRecurrence(args["recurrence"]?.objectValue),
            nextFireAt: nil
        )
        // Tính nextFireAt nếu có recurrence
        item.nextFireAt = item.recurrence?.nextDate(after: Date())
        tasks.append(item)
        saveTasks(tasks)
        return .string("Added task \(item.id): \(item.title)\(item.recurrence != nil ? " (recurring \(item.recurrence!.freq) at \(item.recurrence!.at))" : "")")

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
            if let d = t.deadline { obj["deadline"] = .string(isoString(d)); obj["deadline_local"] = .string(localString(d)) }
            if let n = t.note { obj["note"] = .string(n) }
            if let l = t.lastNudgedAt { obj["lastNudgedAt"] = .string(isoString(l)) }
            if let r = t.recurrence { obj["recurrence"] = .string("\(r.freq) at \(r.at)") }
            if let f = t.nextFireAt { obj["nextFireAt"] = .string(isoString(f)); obj["nextFireAt_local"] = .string(localString(f)) }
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
        if let t = args["title"]?.stringValue    { tasks[idx].title    = t }
        if let n = args["note"]?.stringValue     { tasks[idx].note     = n }
        if let d = args["deadline"]?.stringValue { tasks[idx].deadline = parseDate(d) }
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

    case "add_inbox":
        guard let content = args["content"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "content required"])
        }
        let extracted = args["extracted"]?.objectValue ?? [:]
        let id = try addInbox(content: content, extracted: extracted)
        let topic = extracted["topic"]?.stringValue ?? "(no topic)"
        let category = extracted["category"]?.stringValue ?? "(uncategorized)"
        return .string("Saved to inbox: id=\(id), topic=\(topic), category=\(category)")

    case "search_inbox":
        let query = args["query"]?.stringValue ?? ""
        let filters = args["filters"]?.objectValue
        let results = try searchInbox(query: query, filters: filters)
        return .array(results)

    case "debug_teams_nav":
        let app = try teamsAppElement()
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(app, 1.0)
        Thread.sleep(forTimeInterval: 0.5)

        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement], !wins.isEmpty else {
            return .string("No windows")
        }
        let win = wins[0]

        // Print all direct children of window with their roles and child counts
        var winChildRef: CFTypeRef?
        AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &winChildRef)
        let winChildren = winChildRef as? [AXUIElement] ?? []
        var result: [JSONValue] = []
        for (i, child) in winChildren.enumerated() {
            let role = { var r: CFTypeRef?; AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &r); return r as? String ?? "?" }()
            var cRef: CFTypeRef?; AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &cRef)
            let count = (cRef as? [AXUIElement])?.count ?? 0
            // For AXGroup children, also show their children counts
            var grandchildren: [JSONValue] = []
            if let gc = cRef as? [AXUIElement] {
                for (j, g) in gc.prefix(5).enumerated() {
                    let gr = { var r: CFTypeRef?; AXUIElementCopyAttributeValue(g, kAXRoleAttribute as CFString, &r); return r as? String ?? "?" }()
                    var gcRef: CFTypeRef?; AXUIElementCopyAttributeValue(g, kAXChildrenAttribute as CFString, &gcRef)
                    let gc2 = (gcRef as? [AXUIElement])?.count ?? 0
                    grandchildren.append(.object(["idx": .int(j), "role": .string(gr), "children": .int(gc2)]))
                }
            }
            result.append(.object(["idx": .int(i), "role": .string(role), "children_count": .int(count), "grandchildren": .array(grandchildren)]))
        }
        return .array(result)

    case "teams_find":
        guard let query = args["query"]?.stringValue else {
            throw NSError(domain: "", code: -32602, userInfo: [NSLocalizedDescriptionKey: "query required"])
        }
        return try appSocketCall("teams.find", params: ["query": query])

    case "debug_teams":
        let trusted = AXIsProcessTrustedWithOptions(nil)
        let apps = NSWorkspace.shared.runningApplications
        guard let teamsApp = apps.first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
                          ?? apps.first(where: { $0.localizedName?.lowercased().contains("teams") == true })
        else {
            return .object(["ax_trusted": .bool(trusted), "error": .string("Teams not found in running apps")])
        }
        let pid = teamsApp.processIdentifier
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(appEl, 1.0)

        var windowsRef: CFTypeRef?
        let winResult = AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef)
        let winCount = (windowsRef as? [AXUIElement])?.count ?? 0

        // Also try children
        var childrenRef: CFTypeRef?
        let childResult = AXUIElementCopyAttributeValue(appEl, kAXChildrenAttribute as CFString, &childrenRef)
        let childCount = (childrenRef as? [AXUIElement])?.count ?? 0

        // Try focused window
        var focusedRef: CFTypeRef?
        let focusResult = AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRef)

        return .object([
            "ax_trusted": .bool(trusted),
            "teams_pid": .int(Int(pid)),
            "teams_name": .string(teamsApp.localizedName ?? "?"),
            "teams_bundle": .string(teamsApp.bundleIdentifier ?? "?"),
            "kAXWindowsAttribute_result": .int(Int(winResult.rawValue)),
            "window_count": .int(winCount),
            "kAXChildrenAttribute_result": .int(Int(childResult.rawValue)),
            "children_count": .int(childCount),
            "kAXFocusedWindowAttribute_result": .int(Int(focusResult.rawValue)),
            "focused_window_found": .bool(focusedRef != nil),
        ])

    case "list_teams_chats":
        let params: [String: Any?] = ["filter": args["filter"]?.stringValue,
                                      "limit": { if case .int(let i) = args["limit"] { return i }; return nil }()]
        return try appSocketCall("teams.listChats", params: params.compactMapValues { $0 })

    case "list_teams_calendar":
        let params2: [String: Any?] = ["date": args["date"]?.stringValue]
        return try appSocketCall("teams.listCalendar", params: params2.compactMapValues { $0 })

    case "read_teams_chat":
        let params3: [String: Any?] = ["date": args["date"]?.stringValue]
        return try appSocketCall("teams.readChat", params: params3.compactMapValues { $0 })

    case "debug_teams":
        return try appSocketCall("teams.debug", params: [:])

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
        return try getMeetingActions(meetingId: mid, mineOnly: mineOnly)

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
func teamsReadChatViaApp(date: String?) throws -> JSONValue {
    let d = (date ?? "today").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "today"
    let cacheURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/teams-chat-cache.json")
    let outputEncoded = cacheURL.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

    try? FileManager.default.removeItem(at: cacheURL)

    let urlStr = "deskbuddy://read-teams-chat?date=\(d)&output=\(outputEncoded)"
    guard let url = URL(string: urlStr) else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Invalid URL"])
    }
    NSWorkspace.shared.open(url)

    for _ in 0..<80 {
        Thread.sleep(forTimeInterval: 0.1)
        guard FileManager.default.fileExists(atPath: cacheURL.path),
              let data = try? Data(contentsOf: cacheURL), !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { continue }

        if let err = json["error"] as? String {
            throw NSError(domain: "", code: -32603,
                          userInfo: [NSLocalizedDescriptionKey: err])
        }
        var result: JSONObject = [:]
        if let chat = json["chat"] as? String { result["chat"] = .string(chat) }
        if let count = json["message_count"] as? Int { result["message_count"] = .int(count) }
        if let msgs = json["messages"] as? [[String: String]] {
            result["messages"] = .array(msgs.map { .object($0.mapValues { .string($0) }) })
        }
        return .object(result)
    }
    throw NSError(domain: "", code: -32603,
                  userInfo: [NSLocalizedDescriptionKey: "Timeout — DeskBuddy app không phản hồi"])
}

// MARK: - App Socket Client

func appSocketCall(_ method: String, params: [String: Any], timeout: Int = 30) throws -> JSONValue {
    let runDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/run")
    let sockPath = runDir.appendingPathComponent("app.sock").path
    let tokenPath = runDir.appendingPathComponent("token").path

    guard FileManager.default.fileExists(atPath: sockPath) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "DeskBuddy app is not running (socket not found)"])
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
    _ = withUnsafeMutableBytes(of: &addr.sun_path) { buf in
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
                      userInfo: [NSLocalizedDescriptionKey: "Cannot connect to DeskBuddy app socket"])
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

// MARK: - Teams AX Reader (legacy CLI mode — kept for ax-dump)

func teamsAppElement() throws -> AXUIElement {
    let apps = NSWorkspace.shared.runningApplications
    guard let app = apps.first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
                 ?? apps.first(where: { $0.localizedName?.lowercased().contains("teams") == true })
    else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Microsoft Teams is not running"])
    }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(el, 0.5)
    return el
}

func teamsWindow0() throws -> AXUIElement {
    let app = try teamsAppElement()
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(app, 1.0)

    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
          let wins = ref as? [AXUIElement], !wins.isEmpty else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Teams window not found"])
    }
    // Try each window with fixed paths first
    for win in wins {
        if findWebAreaMCP(win) != nil { return win }
    }
    return wins[0]
}

func findWebAreaMCP(_ win: AXUIElement) -> AXUIElement? {
    // Try fixed paths from ax-dump (fast, no BFS)
    let paths: [[Int]] = [[0,0,0,0,0,0],[0,0,0,0,0],[0,0,0,0],[0,0,0],[0,0]]
    for path in paths {
        if let node = axNav(win, path), axStr(node, kAXRoleAttribute as String) == "AXWebArea" {
            return node
        }
    }
    // Shallow search: follow AXGroup chain, check for ScrollArea→WebArea
    var cur = win
    for _ in 0..<8 {
        let children = axChildren(cur)
        if let wa = children.first(where: { axStr($0, kAXRoleAttribute as String) == "AXWebArea" }) { return wa }
        if let sa = children.first(where: { axStr($0, kAXRoleAttribute as String) == "AXScrollArea" }) {
            if let wa = axChildren(sa).first(where: { axStr($0, kAXRoleAttribute as String) == "AXWebArea" }) { return wa }
        }
        guard let next = children.first(where: { axStr($0, kAXRoleAttribute as String) == "AXGroup" }) else { break }
        cur = next
    }
    return nil
}

func axNav(_ el: AXUIElement, _ path: [Int]) -> AXUIElement? {
    var cur = el
    for (step, idx) in path.enumerated() {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(cur, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement] else {
            fputs("[axNav] step \(step) idx=\(idx): cannot get children\n", stderr)
            return nil
        }
        guard idx < children.count else {
            fputs("[axNav] step \(step) idx=\(idx): out of bounds (count=\(children.count))\n", stderr)
            return nil
        }
        cur = children[idx]
    }
    return cur
}

func axStr(_ el: AXUIElement, _ attr: String) -> String? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
          let v = ref, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
    return v as? String
}

func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
          let ch = ref as? [AXUIElement] else { return [] }
    return ch
}

func teamsListChats(filter: String?, limit: Int?) throws -> JSONValue {
    let win = try teamsWindow0()
    guard let webArea = findWebAreaMCP(win) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Teams WebArea not found"])
    }
    // Find AXOutline with AXOutlineRow children
    func findOutline(_ el: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth > 0 else { return nil }
        if axStr(el, kAXRoleAttribute as String) == "AXOutline",
           axChildren(el).contains(where: { axStr($0, kAXSubroleAttribute as String) == "AXOutlineRow" }) { return el }
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let ch = ref as? [AXUIElement] else { return nil }
        for child in ch { if let f = findOutline(child, depth: depth - 1) { return f } }
        return nil
    }
    guard let outline = findOutline(webArea, depth: 15) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Teams chat list not found — is Teams open?"])
    }

    let rows = axChildren(outline).filter {
        axStr($0, kAXSubroleAttribute as String) == "AXOutlineRow"
    }

    let knownFlags = ["Muted", "Has pinned messages", "Unread message", "Everyone at mention",
                      "In a meeting", "Meeting in progress"]
    let presenceWords = ["Away", "Available", "Offline", "In a meeting", "Busy", "Do not disturb"]
    let typePrefix = ["Meeting chat", "Group chat", "Chat"]

    var results: [JSONValue] = []
    for row in rows {
        guard let desc = axStr(row, kAXDescriptionAttribute as String), !desc.isEmpty,
              desc != "See more" else { continue }

        // Detect type
        var chatType = "unknown"
        var rest = desc
        for t in typePrefix {
            if rest.hasPrefix(t + " ") {
                chatType = t
                rest = String(rest.dropFirst(t.count + 1))
                break
            }
        }
        if chatType == "unknown" { continue }

        // Apply filter
        if let f = filter, chatType != f { continue }

        // Strip time from end (HH:mm or dd/mm)
        var time = ""
        let timeRegex = try? NSRegularExpression(pattern: " (\\d{1,2}[:/]\\d{2})$")
        if let m = timeRegex?.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let r = Range(m.range(at: 1), in: rest) {
            time = String(rest[r])
            rest = String(rest[..<rest.index(rest.startIndex, offsetBy: m.range.location)])
        }

        // Extract flags and presence
        var flags: [String] = []
        var presence: String? = nil
        for flag in knownFlags {
            if rest.contains(" " + flag) {
                flags.append(flag)
                rest = rest.replacingOccurrences(of: " " + flag, with: "")
            }
        }
        for p in presenceWords {
            if rest.hasSuffix(" " + p) {
                presence = p
                rest = String(rest.dropLast(p.count + 1))
                break
            }
        }

        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { continue }

        var obj: JSONObject = [
            "type": .string(chatType),
            "title": .string(title),
            "last_message_time": .string(time),
        ]
        if !flags.isEmpty { obj["flags"] = .array(flags.map { .string($0) }) }
        if let p = presence { obj["presence"] = .string(p) }
        results.append(.object(obj))

        if let lim = limit, results.count >= lim { break }
    }
    return .array(results)
}

func teamsListCalendar(date: String?) throws -> JSONValue {
    let win = try teamsWindow0()
    guard let outerWebArea = findWebAreaMCP(win) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Teams not found"])
    }

    // Navigate to inner WebArea of calendar panel
    // path: [0,0,0,5,0,1,0] → AXWebArea
    guard let calGroup = axNav(outerWebArea, [0,0,0,5,0,1,0]),
          let innerWeb = axChildRole(calGroup, "AXWebArea") else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Calendar panel not found — open the Calendar tab in Teams first"])
    }

    // Collect all AXButton descendants with calendar event desc format
    var buttons: [AXUIElement] = []
    func collectButtons(_ el: AXUIElement, depth: Int) {
        guard depth > 0 else { return }
        if axStr(el, kAXRoleAttribute as String) == "AXButton",
           let d = axStr(el, kAXDescriptionAttribute as String),
           d.contains(" to "), d.contains(", ") {
            buttons.append(el)
        }
        for child in axChildren(el) { collectButtons(child, depth: depth - 1) }
    }
    collectButtons(innerWeb, depth: 20)

    // Parse each button desc: "Title, HH:mm to HH:mm, DayOfWeek, Month Day, Year, By Name, Status?, Flags?"
    var results: [JSONValue] = []
    for btn in buttons {
        guard let desc = axStr(btn, kAXDescriptionAttribute as String) else { continue }
        let parts = desc.components(separatedBy: ", ")
        guard parts.count >= 5 else { continue }

        // Find time part (contains " to ")
        guard let timePart = parts.first(where: { $0.contains(" to ") }) else { continue }
        let timeParts = timePart.components(separatedBy: " to ")
        let startTime = timeParts[0]
        let endTime = timeParts.count > 1 ? timeParts[1] : ""

        // Title = everything before the time part
        let timeIdx = parts.firstIndex(where: { $0.contains(" to ") }) ?? 1
        let title = parts[..<timeIdx].joined(separator: ", ")

        // Date fields after time
        let afterTime = Array(parts[(timeIdx+1)...])
        // afterTime[0] = DayOfWeek, [1] = "Month Day", [2] = Year, [3...] = By/status/flags
        var dateStr = ""
        if afterTime.count >= 3 {
            let monthDay = afterTime.count > 1 ? afterTime[1] : ""
            let year = afterTime.count > 2 ? afterTime[2] : ""
            dateStr = "\(monthDay) \(year)".trimmingCharacters(in: .whitespaces)
        }

        var organizer = ""
        var status = ""
        var flags: [String] = []
        for part in afterTime.dropFirst(3) {
            if part.hasPrefix("By ") { organizer = String(part.dropFirst(3)) }
            else if ["Tentative", "Accepted", "Declined", "None"].contains(part) { status = part }
            else if !part.isEmpty { flags.append(part) }
        }

        // Filter by date if requested
        if let filterDate = date, !dateStr.isEmpty {
            // Simple: check if year matches and rough date match
            if !dateStr.contains(filterDate.suffix(4)) { continue }
        }

        var obj: JSONObject = [
            "title": .string(title),
            "start": .string(startTime),
            "end": .string(endTime),
            "date": .string(dateStr),
        ]
        if !organizer.isEmpty { obj["organizer"] = .string(organizer) }
        if !status.isEmpty { obj["status"] = .string(status) }
        if !flags.isEmpty { obj["flags"] = .array(flags.map { .string($0) }) }
        results.append(.object(obj))
    }

    if results.isEmpty {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "No calendar events found — make sure the Calendar tab is open in Teams"])
    }
    return .array(results)
}

// Helper: first child with given role
func axChildRole(_ el: AXUIElement, _ role: String) -> AXUIElement? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
          let ch = ref as? [AXUIElement] else { return nil }
    return ch.first { axStr($0, kAXRoleAttribute as String) == role }
}

extension Optional where Wrapped == AXUIElement {
    func flatMap(_ fn: (AXUIElement) -> AXUIElement?) -> AXUIElement? {
        guard let self else { return nil }
        return fn(self)
    }
}

// read_teams_chat: đọc messages từ chat panel đang mở trong Teams.
// Path: WebArea → [0,0,0,6,0,0,0,0,0,0,0,2] → AXGroup children (message groups)
// Mỗi message: AXGroup [AXApplicationGroup] với desc = "Sender text Date Time."
func teamsReadChat(date: String?, limit: Int?) throws -> JSONValue {
    let win = try teamsWindow0()
    guard let webArea = findWebAreaMCP(win) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Teams not found"])
    }

    // Navigate to message container: [0,0,0,6,0,0,0,0,0,0,0,2]
    guard let msgContainer = axNav(webArea, [0,0,0,6,0,0,0,0,0,0,0,2]) else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "Chat messages not found — open a chat in Teams first"])
    }

    let children = axChildren(msgContainer)
    guard !children.isEmpty else {
        throw NSError(domain: "", code: -32603,
                      userInfo: [NSLocalizedDescriptionKey: "No messages visible in current chat"])
    }

    // Parse "today" filter — match against date header "Today" or the actual date
    let filterToday = date?.lowercased() == "today" || date == nil
    let filterDate = date  // e.g. "2026-11-30" or "30 November" or "today"

    var messages: [JSONValue] = []
    var currentDateHeader = ""
    var inTargetSection = filterDate == nil  // nil = include all

    for group in children {
        let role = axStr(group, kAXRoleAttribute as String) ?? ""
        let desc = axStr(group, kAXDescriptionAttribute as String) ?? ""
        let subrole = axStr(group, kAXSubroleAttribute as String) ?? ""

        // Date header: AXHeading with short desc like "Today", "23 November", "30 November 2026"
        if role == "AXHeading" && subrole != "AXApplicationGroup" {
            currentDateHeader = desc
            if let fd = filterDate {
                let fdLower = fd.lowercased()
                inTargetSection = currentDateHeader.lowercased().contains(fdLower)
                    || (fdLower == "today" && currentDateHeader.lowercased() == "today")
            }
            continue
        }

        guard inTargetSection else { continue }
        guard subrole == "AXApplicationGroup", !desc.isEmpty else { continue }

        // desc format: "Sender message text [reactions?] Date Time[. Edited?]"
        // Parse by finding the timestamp pattern at the end
        // Patterns: "23 November 2026 14:47." or "Today at 16:57." or "Today at 16:57. Edited"
        var sender = ""
        var text = ""
        var timestamp = ""

        // Try to extract timestamp from AXTimeGroup child
        var timeFromAX = ""
        let msgGroup = axChildren(group).first(where: {
            axStr($0, kAXSubroleAttribute as String) == "AXApplicationGroup"
        }) ?? group
        // Walk children looking for AXTimeGroup
        func findTime(_ el: AXUIElement) -> String {
            for child in axChildren(el) {
                if axStr(child, kAXSubroleAttribute as String) == "AXTimeGroup" {
                    return axStr(child, kAXDescriptionAttribute as String) ?? ""
                }
                let found = findTime(child)
                if !found.isEmpty { return found }
            }
            return ""
        }
        timeFromAX = findTime(group)

        // Parse sender + text from desc
        // desc starts with "Sender text [reactions] datetime."
        // Find sender: first part before first space that could be a name (Lastname, Firstname pattern)
        // Simpler: use AXStaticText children for sender name
        func findSenderName(_ el: AXUIElement) -> String {
            for child in axChildren(el) {
                let r = axStr(child, kAXRoleAttribute as String) ?? ""
                let v = axStr(child, kAXValueAttribute as String) ?? ""
                if r == "AXStaticText" && !v.isEmpty && !v.contains(":") {
                    // Sender name is typically "Lastname, Firstname" format
                    return v
                }
                let found = findSenderName(child)
                if !found.isEmpty { return found }
            }
            return ""
        }
        sender = findSenderName(group)

        // Extract message text: AXGroup with desc=text title=text (last meaningful group)
        func findMessageText(_ el: AXUIElement) -> String {
            var result = ""
            for child in axChildren(el) {
                let r = axStr(child, kAXRoleAttribute as String) ?? ""
                let d = axStr(child, kAXDescriptionAttribute as String) ?? ""
                // Message content group: has desc that matches content (not empty, not a name, not a time)
                if r == "AXGroup", !d.isEmpty, d != sender,
                   !d.hasSuffix("."), d.count > 2 {
                    result = d
                }
                let sub = findMessageText(child)
                if !sub.isEmpty { result = sub }
            }
            return result
        }
        text = findMessageText(group)

        // Fallback: parse from desc directly if AX traversal didn't find text
        if text.isEmpty, !sender.isEmpty {
            var stripped = desc
            if stripped.hasPrefix(sender) {
                stripped = String(stripped.dropFirst(sender.count)).trimmingCharacters(in: .whitespaces)
            }
            // Remove trailing timestamp and reactions
            let tsPatterns = [" Today at ", " \\d{1,2} \\w+ \\d{4} \\d{2}:\\d{2}"]
            for pattern in tsPatterns {
                if let range = stripped.range(of: pattern, options: .regularExpression) {
                    stripped = String(stripped[..<range.lowerBound])
                    break
                }
            }
            // Remove reaction counts at end: "X Like reactions." etc
            stripped = stripped.replacingOccurrences(of: "\\d+ \\w+ reactions?\\.", with: "",
                                                     options: .regularExpression)
            text = stripped.trimmingCharacters(in: .whitespaces)
        }

        guard !sender.isEmpty, !text.isEmpty else { continue }
        timestamp = timeFromAX.isEmpty ? currentDateHeader : timeFromAX

        var obj: JSONObject = [
            "sender": .string(sender),
            "text": .string(text),
            "timestamp": .string(timestamp),
        ]
        if !currentDateHeader.isEmpty { obj["date"] = .string(currentDateHeader) }
        messages.append(.object(obj))

        if let lim = limit, messages.count >= lim { break }
    }

    if messages.isEmpty {
        return .string("No messages found for the specified date filter. Currently open chat may not have messages in that date range, or the date filter didn't match.")
    }

    // Also return chat title from heading
    var chatTitle = ""
    if let heading = axNav(webArea, [0,0,0,6,0,0,0,1,0,0,0]),
       let h = axChildRole(heading, "AXHeading") {
        chatTitle = axStr(h, kAXDescriptionAttribute as String) ?? ""
    }

    return .object([
        "chat": .string(chatTitle),
        "message_count": .int(messages.count),
        "messages": .array(messages),
    ])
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
    if let s = since { conds.append("started_at >= '\(s)'") }
    if !conds.isEmpty { sql += " WHERE " + conds.joined(separator: " AND ") }
    sql += " ORDER BY started_at DESC"
    if let l = limit { sql += " LIMIT \(l)" }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return .array([]) }
    defer { sqlite3_finalize(stmt) }
    var rows: [JSONValue] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        func col(_ i: Int32) -> String { String(cString: sqlite3_column_text(stmt, i)) }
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
    if let f = from { sql += " AND start_ts >= '\(f)'" }
    if let t = to   { sql += " AND start_ts <= '\(t)'" }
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
        func col(_ i: Int32) -> String { String(cString: sqlite3_column_text(stmt, i)) }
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
    if let s = since { conds.append("ml.start_ts >= '\(s)'") }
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
        func col(_ i: Int32) -> String { String(cString: sqlite3_column_text(stmt, i)) }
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

func getMeetingActions(meetingId: Int64?, mineOnly: Bool) throws -> JSONValue {
    let db = try openMeetingDB()
    defer { sqlite3_close(db) }
    var conds: [String] = []
    if let mid = meetingId { conds.append("meeting_id = \(mid)") }
    if mineOnly { conds.append("is_mine = 1") }
    conds.append("status = 'open'")
    let sql = "SELECT id, meeting_id, owner, task, due_text, is_mine FROM meeting_actions WHERE \(conds.joined(separator: " AND ")) ORDER BY id"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return .array([]) }
    defer { sqlite3_finalize(stmt) }
    var rows: [JSONValue] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        func col(_ i: Int32) -> String { String(cString: sqlite3_column_text(stmt, i)) }
        rows.append(.object([
            "id": .int(Int(sqlite3_column_int64(stmt, 0))),
            "meeting_id": .int(Int(sqlite3_column_int64(stmt, 1))),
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
            "INSERT INTO meeting_actions (meeting_id, owner, task, due_text, is_mine) VALUES (?,?,?,?,?)",
            -1, &s2, nil) == SQLITE_OK else { continue }
        sqlite3_bind_int64(s2, 1, meetingId)
        func bindStr(_ i: Int32, _ v: String) {
            sqlite3_bind_text(s2, i, (v as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        bindStr(2, owner); bindStr(3, task); bindStr(4, dueText)
        sqlite3_bind_int(s2, 5, isMine)
        sqlite3_step(s2)
        sqlite3_finalize(s2)
        inserted += 1
    }
    // Write summary to ~/.deskbuddy/meetings/<id>_summary.md for now
    // (Phase D full flow: write to notes table when it exists)
    let summaryDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/meetings")
    try? FileManager.default.createDirectory(at: summaryDir, withIntermediateDirectories: true)
    let summaryFile = summaryDir.appendingPathComponent("\(meetingId)_summary.md")
    try? markdown.write(to: summaryFile, atomically: true, encoding: .utf8)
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

private func formatTranscriptTS(_ iso: String) -> String {
    guard let d = parseISO(iso) else { return iso }
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: d)
}

// MARK: - Inbox SQLite

let inboxDBPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".deskbuddy/inbox.db").path

func openInboxDB() throws -> OpaquePointer {
    var db: OpaquePointer?
    guard sqlite3_open(inboxDBPath, &db) == SQLITE_OK, let db else {
        throw NSError(domain: "", code: -32603, userInfo: [NSLocalizedDescriptionKey: "Cannot open inbox.db"])
    }
    sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil)
    sqlite3_exec(db, "PRAGMA foreign_keys=ON", nil, nil, nil)
    // Create FTS5 table if not exists
    let sql = """
    CREATE VIRTUAL TABLE IF NOT EXISTS inbox USING fts5(
        id UNINDEXED,
        date UNINDEXED,
        category,
        topic,
        people,
        tags,
        action_items,
        links,
        content
    );
    """
    sqlite3_exec(db, sql, nil, nil, nil)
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
        func col(_ i: Int32) -> String { String(cString: sqlite3_column_text(stmt, i)) }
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
        toolDef("delete_task", "Permanently remove a task from tasks.json", [
            "id": ("string", "Task ID", true),
        ]),
        toolDef("read_ledger", "Read recent ledger entries (last 50 lines)", [:]),
        toolDef("add_inbox", "Save an item to the inbox (notes, links, tasks, images, etc.) with extracted metadata", [
            "content": ("string", "Raw text or description of the item", true),
            "extracted": ("object", "Extracted fields: {topic, people:[], tags:[], action_items:[], links:[], date (ISO8601), category}", true),
        ]),
        toolDef("search_inbox", "Search inbox by keyword and optional filters", [
            "query": ("string", "FTS5 keyword query (empty string returns all)", true),
            "filters": ("object", "Optional: {category?, topic? (substring match), date_from? (ISO8601), date_to? (ISO8601), people?}", false),
        ]),
        toolDef("debug_teams_nav", "Debug: navigate Teams window step by step and report child counts", [:]),
        toolDef("teams_find", "Debug: search Teams AX tree for text — returns path to matching elements. Use to find correct AX paths when other tools fail.", [
            "query": ("string", "Text to search for in Teams AX tree", true),
        ]),
        toolDef("debug_teams", "Debug: list running apps and AX permission status", [:]),
        toolDef("list_teams_chats", "List Teams chat conversations from the sidebar. After calling, use add_inbox to save any important unread chats to inbox.", [
            "filter": ("string", "Optional: 'Meeting chat' | 'Chat' | 'Group chat'", false),
            "limit": ("integer", "Max results", false),
        ]),
        toolDef("list_teams_calendar", "List calendar events visible in Teams Calendar tab. After calling, use add_inbox to save today's meetings to inbox. Teams must be open on the Calendar tab.", [
            "date": ("string", "Filter by year e.g. '2026' (optional)", false),
        ]),
        toolDef("read_teams_chat", "Read messages from the chat currently open in Teams. After calling, use add_inbox to save important info to inbox. Open the desired chat in Teams first.", [
            "date": ("string", "Filter: 'today' for today's messages only, or omit for all visible messages", false),
            "limit": ("integer", "Max messages to return (default: all visible)", false),
        ]),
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
        toolDef("get_meeting_actions", "Get action items from meetings", [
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

// MARK: - AX Dump (CLI mode)

struct AXDumpOptions {
    var bundleId: String
    var depth: Int
    var outPath: String?
    var findText: String?
}

func axDump(_ opts: AXDumpOptions) {
    // Resolve running PID for the given bundle ID
    let runningApps = NSWorkspace.shared.runningApplications
    guard let app = runningApps.first(where: { $0.bundleIdentifier == opts.bundleId }) else {
        fputs("Error: app '\(opts.bundleId)' is not running.\n", stderr)
        exit(1)
    }
    let pid = app.processIdentifier
    let appElement = AXUIElementCreateApplication(pid)

    // Enable accessibility enhancements (best-effort)
    AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(appElement, 0.5)
    Thread.sleep(forTimeInterval: 1.0)

    var lines: [String] = []
    // For --find: store (path, matchElement, parentElement) so we can expand siblings
    struct FoundMatch {
        var path: [String]
        var el: AXUIElement
        var parent: AXUIElement?
    }
    var foundMatches: [FoundMatch] = []

    func strAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success,
              let v = val else { return nil }
        if CFGetTypeID(v) == CFStringGetTypeID() { return (v as? String) }
        return nil
    }

    func describeEl(_ el: AXUIElement, indent: String) -> String {
        let role   = strAttr(el, kAXRoleAttribute as String) ?? "?"
        let sub    = strAttr(el, kAXSubroleAttribute as String).map { " [\($0)]" } ?? ""
        let ident  = strAttr(el, "AXIdentifier").map { " id=\($0)" } ?? ""
        let desc   = strAttr(el, kAXDescriptionAttribute as String).map { " desc=\($0)" } ?? ""
        let title  = strAttr(el, kAXTitleAttribute as String).map { " title=\($0)" } ?? ""
        var value  = strAttr(el, kAXValueAttribute as String) ?? ""
        if value.count > 200 { value = String(value.prefix(200)) + "…" }
        let valStr = value.isEmpty ? "" : " val=\(value)"
        var frame = ""
        var frameRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, "AXFrame" as CFString, &frameRef) == .success,
           let fr = frameRef {
            var rect = CGRect.zero
            AXValueGetValue(fr as! AXValue, .cgRect, &rect)
            frame = " frame=(\(Int(rect.origin.x)),\(Int(rect.origin.y)) \(Int(rect.size.width))x\(Int(rect.size.height)))"
        }
        return "\(indent)\(role)\(sub)\(ident)\(desc)\(title)\(valStr)\(frame)"
    }

    func dump(_ el: AXUIElement, depth: Int, pathSoFar: [String], parent: AXUIElement?) {
        guard depth >= 0 else { return }
        let indent = String(repeating: "  ", count: pathSoFar.count)
        let line = describeEl(el, indent: indent)
        lines.append(line)

        // --find: check value/title/desc against search text
        if let find = opts.findText?.lowercased() {
            let role  = strAttr(el, kAXRoleAttribute as String) ?? "?"
            let value = strAttr(el, kAXValueAttribute as String) ?? ""
            let title = strAttr(el, kAXTitleAttribute as String) ?? ""
            let desc  = strAttr(el, kAXDescriptionAttribute as String) ?? ""
            let haystack = "\(value)\(title)\(desc)".lowercased()
            if !find.isEmpty, haystack.contains(find) {
                foundMatches.append(FoundMatch(path: pathSoFar + ["\(role)"], el: el, parent: parent))
            }
        }

        // Recurse into children
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as String as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return }
        for (i, child) in children.enumerated() {
            let role = strAttr(el, kAXRoleAttribute as String) ?? "?"
            dump(child, depth: depth - 1, pathSoFar: pathSoFar + ["\(role)[\(i)]"], parent: el)
        }
    }

    dump(appElement, depth: opts.depth, pathSoFar: [], parent: nil)

    if let find = opts.findText, !find.isEmpty {
        if foundMatches.isEmpty {
            print("No elements found matching '\(find)'")
        } else {
            for match in foundMatches {
                print("--- Match ---")
                print("  Path: \(match.path.joined(separator: " → "))")
                // Print parent's children (siblings + match node) with 2-level expansion
                if let parent = match.parent {
                    print("  Parent children:")
                    var sibRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as String as CFString, &sibRef) == .success,
                       let sibs = sibRef as? [AXUIElement] {
                        for (i, sib) in sibs.enumerated() {
                            print("    [\(i)] \(describeEl(sib, indent: "").trimmingCharacters(in: .whitespaces))")
                            // Expand children of each sibling (1 level)
                            var cRef: CFTypeRef?
                            if AXUIElementCopyAttributeValue(sib, kAXChildrenAttribute as String as CFString, &cRef) == .success,
                               let cs = cRef as? [AXUIElement] {
                                for (j, c) in cs.enumerated() {
                                    print("      [\(i)][\(j)] \(describeEl(c, indent: "").trimmingCharacters(in: .whitespaces))")
                                }
                            }
                        }
                    }
                } else {
                    print("  (no parent)")
                }
            }
        }
    } else {
        let output = lines.joined(separator: "\n")
        if let out = opts.outPath {
            try? output.write(toFile: out, atomically: true, encoding: .utf8)
            print("Wrote \(lines.count) lines to \(out)")
        } else {
            print(output)
        }
    }
}

func runCLI(_ args: [String]) {
    guard args.count >= 2 else {
        fputs("Usage: deskbuddy-mcp <command> [options]\n  ax-dump --bundle <id> [--depth N] [--out path] [--find text]\n  read-chat [--date today]\n", stderr)
        exit(1)
    }
    switch args[1] {
    case "ax-dump":
        var bundleId = "com.microsoft.teams2"
        var depth = 60
        var outPath: String? = nil
        var findText: String? = nil
        var i = 2
        while i < args.count {
            switch args[i] {
            case "--bundle": i += 1; if i < args.count { bundleId = args[i] }
            case "--depth":  i += 1; if i < args.count { depth = Int(args[i]) ?? 60 }
            case "--out":    i += 1; if i < args.count { outPath = (args[i] as NSString).expandingTildeInPath }
            case "--find":   i += 1; if i < args.count { findText = args[i] }
            default: break
            }
            i += 1
        }
        axDump(AXDumpOptions(bundleId: bundleId, depth: depth, outPath: outPath, findText: findText))
        exit(0)

    case "read-chat":
        var date: String? = "today"
        var i = 2
        while i < args.count {
            if args[i] == "--date", i + 1 < args.count { i += 1; date = args[i] }
            i += 1
        }
        do {
            let result = try teamsReadChat(date: date, limit: nil)
            let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
            if let data = try? enc.encode(result), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
        exit(0)

    default:
        fputs("Unknown command: \(args[1])\n", stderr)
        exit(1)
    }
}

// MARK: - Main: CLI or MCP server

if CommandLine.arguments.count > 1 {
    runCLI(CommandLine.arguments)
}

// MARK: - Main loop

let enc = JSONEncoder()
let dec = JSONDecoder()
mcpLog("start \(CommandLine.arguments[0])")

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    guard let data = line.data(using: .utf8),
          let req = try? dec.decode(Request.self, from: data) else { continue }

    var resp = Response(id: req.id)
    let started = Date()
    let toolName = req.method == "tools/call" ? (req.params?["name"]?.stringValue ?? "?") : nil
    do {
        resp.result = try handle(method: req.method, params: req.params)
        if let t = toolName { mcpLog("tool \(t) ok \(Int(Date().timeIntervalSince(started) * 1000))ms") }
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
