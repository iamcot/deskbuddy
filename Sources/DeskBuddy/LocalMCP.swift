import Foundation
import Darwin

struct MCPToolID: Hashable, Sendable {
    let server: String
    let name: String
}

struct MCPToolRegistry: Sendable {
    struct Tool: Sendable {
        let id: MCPToolID
        let description: String
        let inputSchema: Data
    }
    private(set) var tools: [MCPToolID: Tool] = [:]
    mutating func replace(server: String, with entries: [Tool]) throws {
        var next = tools.filter { $0.key.server != server }
        for entry in entries {
            guard entry.id.server == server, next[entry.id] == nil else { throw MCPManager.Failure.invalid }
            next[entry.id] = entry
        }
        tools = next
    }
}

/// Configuration is snapshotted before the user approves launching a server.
/// No extension descriptor or model response can authorize tools/call.
enum MCPManager {
    enum Failure: String, Error {
        case invalid = "Phản hồi MCP không hợp lệ"
        case timeout = "Quá thời gian chờ"
        case closed = "Server đóng kết nối"
        case unsupported = "Chưa hỗ trợ cấu hình này"
        case incompatible = "Server chưa hỗ trợ phiên bản MCP hoặc tools"
        case rejected = "Server trả lỗi"
        case limit = "Vượt giới hạn dữ liệu"
    }
    struct Server: Sendable, Equatable, Encodable {
        let name: String
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
    }

    static var bundled: Server {
        Server(name: Extensions.reservedServer, executable: Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/DeskBuddyMCP"), arguments: [], environment: [:])
    }

    static func configured(_ name: String, root: URL = Extensions.rootURL) throws -> Server {
        if name == Extensions.reservedServer { return bundled }
        guard let cfg = Extensions.mcp(root: root).servers[name] as? [String: Any],
              cfg["url"] == nil, cfg["disabled"] as? Bool != true,
              (cfg["type"] as? String ?? "stdio") == "stdio",
              let command = cfg["command"] as? String, !command.isEmpty,
              let args = (cfg["args"] ?? [String]()) as? [String],
              let env = (cfg["env"] ?? [String: String]()) as? [String: String]
        else { throw Failure.unsupported }
        let executable: URL
        if command.hasPrefix("/") {
            executable = URL(fileURLWithPath: command)
        } else {
            guard !command.contains("/"), let home = ProcessInfo.processInfo.environment["HOME"],
                  let path = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", home + "/.local/bin"]
                    .map({ $0 + "/" + command }).first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            else { throw Failure.unsupported }
            executable = URL(fileURLWithPath: path)
        }
        return Server(name: name, executable: executable, arguments: args, environment: env)
    }

    static func discover(_ server: Server) async throws -> [MCPToolRegistry.Tool] {
        try await Task.detached(priority: .userInitiated) {
            try session(server) { rpc in
                try catalog(server.name) { cursor in
                    try rpc("tools/list", cursor.map { ["cursor": $0] } ?? [:])
                }
            }
        }.value
    }

    static func catalog(_ server: String, page: (String?) throws -> [String: Any]) throws -> [MCPToolRegistry.Tool] {
        var cursor: String?
        var seen = Set<String>()
        var names = Set<String>()
        var tools = [MCPToolRegistry.Tool]()
        repeat {
            let response = try page(cursor)
            guard let items = response["tools"] as? [[String: Any]] else { throw Failure.invalid }
            for item in items {
                guard let name = item["name"] as? String, !name.isEmpty, name.utf8.count <= 256,
                      name.rangeOfCharacter(from: .controlCharacters) == nil, names.insert(name).inserted,
                      let schema = item["inputSchema"] as? [String: Any], schema["type"] as? String == "object"
                else { throw Failure.invalid }
                guard tools.count < 1024 else { throw Failure.limit }
                tools.append(.init(id: .init(server: server, name: name),
                                   description: item["description"] as? String ?? "",
                                   inputSchema: try JSONSerialization.data(withJSONObject: schema)))
            }
            guard let next = response["nextCursor"], !(next is NSNull) else { break }
            guard let value = next as? String, !value.isEmpty, value.utf8.count <= 2048,
                  seen.insert(value).inserted, seen.count < 32 else { throw Failure.limit }
            cursor = value
        } while true
        return tools
    }

    fileprivate static func bundledText(_ result: [String: Any]) throws -> String {
        guard result["isError"] as? Bool != true,
              let content = result["content"] as? [[String: Any]],
              let text = content.first?["text"] as? String else { throw Failure.rejected }
        return text
    }

    /// `pooled` is only for read tools. A write keeps its own process and action code (M8.2).
    fileprivate static func bundledResult(_ call: LocalCall, action: String?, pooled: Bool) throws -> String {
        let params: [String: Any] = ["name": call.name, "arguments": call.arguments]
        if pooled && action == nil {
            return try MCPReadPool.shared.call(bundled, timeout: 15) { rpc in
                try bundledText(rpc("tools/call", params))
            }
        }
        return try session(bundled, action: action) { rpc in
            try bundledText(rpc("tools/call", params))
        }
    }

    static func session<T>(_ server: Server, action: String? = nil, timeout: TimeInterval = 15,
        work: ((_ method: String, _ params: [String: Any]) throws -> [String: Any]) throws -> T) throws -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let connection = try MCPConnection(server, action: action, deadline: deadline)
        defer { connection.close() }
        return try work { method, params in
            try connection.rpc(method, params, deadline: deadline)
        }
    }
}

/// One stdio process speaking MCP. The owner serializes calls.
final class MCPConnection: @unchecked Sendable {
    let server: MCPManager.Server
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var frames = MCPFrames()
    private var sequence = 0
    private let state = NSLock()
    private var closed = false

    init(_ server: MCPManager.Server, action: String?, deadline: TimeInterval) throws {
        self.server = server
        process.executableURL = server.executable
        process.arguments = server.arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        if server.name != Extensions.reservedServer {
            env = env.filter { ["HOME","USER","TMPDIR","LANG","LC_ALL","PATH"].contains($0.key) }
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            env.merge(server.environment) { _, explicit in explicit }
        }
        env["DESKBUDDY_LOCAL_ACTION"] = action
        process.environment = env
        try process.run()
        do {
            let hello = try rpc("initialize", ["protocolVersion":"2025-06-18", "capabilities":[String:String](),
                                               "clientInfo":["name":"DeskBuddy","version":"1"]], deadline: deadline)
            guard let version = hello["protocolVersion"] as? String,
                  ["2024-11-05","2025-03-26","2025-06-18"].contains(version),
                  let caps = hello["capabilities"] as? [String: Any], caps["tools"] is [String: Any]
            else { throw MCPManager.Failure.incompatible }
            try send("notifications/initialized", [:], id: nil)
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    var isAlive: Bool {
        state.lock()
        let done = closed
        state.unlock()
        return !done && process.isRunning
    }

    /// The 4 MiB input limit applies to each call on a kept session.
    func resetBudget() { frames.resetBudget() }

    func close() {
        state.lock()
        let already = closed
        closed = true
        state.unlock()
        guard !already else { return }
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        let process = self.process
        if process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    private func send(_ method: String, _ params: [String: Any], id: Int?) throws {
        var request: [String: Any] = ["jsonrpc":"2.0", "method":method, "params":params]
        if let id { request["id"] = id }
        var data = try JSONSerialization.data(withJSONObject: request)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func rpc(_ method: String, _ params: [String: Any], deadline: TimeInterval) throws -> [String: Any] {
        sequence += 1
        try send(method, params, id: sequence)
        while true {
            if let result = try frames.take(id: sequence) { return result }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw MCPManager.Failure.timeout }
            let handle = output.fileHandleForReading
            var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fd, 1, Int32(remaining * 1000))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { throw MCPManager.Failure.timeout }
            guard ready > 0 else { throw MCPManager.Failure.closed }
            var bytes = [UInt8](repeating: 0, count: 65536)
            let count = bytes.withUnsafeMutableBytes {
                Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count)
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw MCPManager.Failure.closed }
            try frames.append(Data(bytes.prefix(count)))
        }
    }
}

/// Read tools reuse one running process per server so a turn does not pay a launch per call.
/// Writes never come here: each keeps its own process and action code (M8.2), and a write
/// closes the kept session of its server so the next read starts fresh.
final class MCPReadPool: @unchecked Sendable {
    static let shared = MCPReadPool()
    static let idle: TimeInterval = 300

    private final class Entry: @unchecked Sendable {
        let connection: MCPConnection
        let gate = NSLock()
        var lastUse: TimeInterval
        init(_ connection: MCPConnection) {
            self.connection = connection
            lastUse = ProcessInfo.processInfo.systemUptime
        }
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func call<T>(_ server: MCPManager.Server, timeout: TimeInterval,
                 work: ((_ method: String, _ params: [String: Any]) throws -> [String: Any]) throws -> T) throws -> T {
        for attempt in 0..<2 {
            let (entry, reused) = try checkout(server, timeout: timeout)
            entry.gate.lock()
            defer { entry.gate.unlock() }
            guard entry.connection.isAlive else {
                drop(server.name, entry)
                if attempt == 0 { continue }
                throw MCPManager.Failure.closed
            }
            entry.connection.resetBudget()
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            var broken = false
            do {
                let value = try work { method, params in
                    do { return try entry.connection.rpc(method, params, deadline: deadline) }
                    catch MCPManager.Failure.rejected { throw MCPManager.Failure.rejected }
                    catch { broken = true; throw error }
                }
                touch(entry)
                return value
            } catch {
                guard broken else { touch(entry); throw error }
                drop(server.name, entry)
                // A kept process that died between turns gets one fresh launch. Never after a timeout.
                let gone = (error as? MCPManager.Failure).map { $0 == .closed } ?? true
                if reused && attempt == 0 && gone { continue }
                throw error
            }
        }
        throw MCPManager.Failure.closed
    }

    /// Call after a write to this server, so later reads see a fresh process.
    func invalidate(_ name: String) {
        lock.lock()
        let entry = entries.removeValue(forKey: name)
        lock.unlock()
        guard let entry else { return }
        DispatchQueue.global(qos: .utility).async {
            entry.gate.lock()
            entry.connection.close()
            entry.gate.unlock()
        }
    }

    func closeAll() {
        lock.lock()
        let all = Array(entries.values)
        entries.removeAll()
        lock.unlock()
        all.forEach { $0.connection.close() }
    }

    private func checkout(_ server: MCPManager.Server, timeout: TimeInterval) throws -> (Entry, Bool) {
        if let entry = live(server) { return (entry, true) }
        let connection = try MCPConnection(server, action: nil,
                                           deadline: ProcessInfo.processInfo.systemUptime + timeout)
        lock.lock()
        if let existing = entries[server.name], existing.connection.server == server, existing.connection.isAlive {
            existing.lastUse = ProcessInfo.processInfo.systemUptime
            lock.unlock()
            connection.close()
            return (existing, true)
        }
        let stale = entries[server.name]
        let entry = Entry(connection)
        entries[server.name] = entry
        lock.unlock()
        stale?.connection.close()
        scheduleReap()
        return (entry, false)
    }

    private func live(_ server: MCPManager.Server) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[server.name], entry.connection.server == server, entry.connection.isAlive
        else { return nil }
        entry.lastUse = ProcessInfo.processInfo.systemUptime
        return entry
    }

    private func touch(_ entry: Entry) {
        lock.lock()
        entry.lastUse = ProcessInfo.processInfo.systemUptime
        lock.unlock()
        scheduleReap()
    }

    private func drop(_ name: String, _ entry: Entry) {
        lock.lock()
        if entries[name] === entry { entries[name] = nil }
        lock.unlock()
        entry.connection.close()
    }

    private func scheduleReap() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.idle + 1) { [self] in reap() }
    }

    private func reap() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let expired = entries.filter { now - $0.value.lastUse >= Self.idle }
        for name in expired.keys { entries[name] = nil }
        lock.unlock()
        for entry in expired.values {
            entry.gate.lock()
            entry.connection.close()
            entry.gate.unlock()
        }
    }
}

struct MCPFrames {
    private var buffer = Data()
    private var total = 0
    mutating func append(_ data: Data) throws {
        total += data.count
        guard total <= 4_194_304 else { throw MCPManager.Failure.limit }
        buffer.append(data)
    }

    mutating func resetBudget() { total = buffer.count }

    mutating func take(id: Int) throws -> [String: Any]? {
        while let newline = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: newline)
            buffer.removeSubrange(...newline)
            if line.isEmpty { continue }
            guard let frame = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  frame["jsonrpc"] as? String == "2.0" else { throw MCPManager.Failure.invalid }
            if frame["id"] == nil, frame["method"] is String { continue }
            guard frame["id"] as? Int == id else { throw MCPManager.Failure.invalid }
            guard frame["error"] == nil, let result = frame["result"] as? [String: Any]
            else { throw MCPManager.Failure.rejected }
            return result
        }
        return nil
    }
}


/// Stdio calls to the bundled server. Reads reuse a kept process; a reminder write gets its own.
/// No shell, extension or model-supplied binary.
enum LocalMCP {
    static func execute(_ call: LocalCall, allowed: [LocalSkill], approvedID: String?) async throws -> String {
        let skill = try call.validated(for: allowed)
        let definition = try SkillDefinition.load(skill.rawValue)
        guard try definition.authorizedTools() == [skill] else { throw LocalCall.Problem.denied }
        guard skill != .reminder || approvedID == call.actionID else { throw LocalCall.Problem.denied }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            do {
                return try MCPManager.bundledResult(call, action: skill == .reminder ? call.actionID : nil,
                                                    pooled: skill != .reminder)
            } catch { throw LocalCall.Problem.unavailable }
        }.value
    }
}

extension MCPManager {
    static func balances(_ server: Server, account: String? = nil) async throws -> String {
        guard server.name == "myfin" else { throw Failure.unsupported }
        return try await Task.detached {
            try MCPReadPool.shared.call(server, timeout: 15) { rpc in
                let tools = try catalog(server.name) { cursor in
                    try rpc("tools/list", cursor.map { ["cursor": $0] } ?? [:])
                }
                guard tools.contains(where: { $0.id.name == "finance_overview" }) else {
                    throw Failure.unsupported
                }
                return try balanceText(rpc("tools/call", ["name": "finance_overview", "arguments": [String:String]()]), account: account)
            }
        }.value
    }

    static func balanceText(_ result: [String: Any], account: String? = nil) throws -> String {
        guard result["isError"] as? Bool != true else { throw Failure.rejected }
        let data: Data
        if let value = result["structuredContent"] {
            data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        } else {
            guard let blocks = result["content"] as? [[String: Any]], blocks.count == 1,
                  let text = blocks.first?["text"] as? String else { throw Failure.invalid }
            data = Data(text.utf8)
        }
        struct Account: Decodable { let name: String; let balance: Int64 }
        struct Worth: Decodable { let accounts: [Account] }
        struct Overview: Decodable { let ok: Bool; let net_worth: Worth }
        let overview = try JSONDecoder().decode(Overview.self, from: data)
        guard overview.ok else { throw Failure.rejected }
        let accounts = overview.net_worth.accounts
        if accounts.isEmpty { return "Sổ chưa có tài khoản." }
        let selected = account.map { query in
            accounts.filter { BalanceLookup.matches($0.name, account: query) }
        } ?? accounts
        guard !selected.isEmpty else { return "Không tìm thấy tài khoản khớp trong sổ MyFin. Gõ @myfin để xem danh sách." }
        return try selected.map { account in
            guard !account.name.isEmpty, account.name.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw Failure.invalid }
            return account.name + " · " + account.balance.formatted(.number.locale(Locale(identifier: "vi_VN"))) + " ₫"
        }.joined(separator: "\n")
    }
}

extension MCPManager {
    /// `reuse` only for read tools listed in LocalCatalog.Entry (automatic or marketRead).
    static func invoke(_ server: Server, tool: MCPToolRegistry.Tool, arguments: Data,
                       reuse: Bool = false) async throws -> String {
        guard server.name == tool.id.server else { throw Failure.invalid }
        return try await Task.detached(priority: .userInitiated) {
            let work: ((_ method: String, _ params: [String: Any]) throws -> [String: Any]) throws -> String = { rpc in
                guard let args = try JSONSerialization.jsonObject(with: arguments) as? [String:Any] else {
                    throw Failure.invalid
                }
                let result = try rpc("tools/call", ["name":tool.id.name, "arguments":args])
                guard result["isError"] as? Bool != true else { throw Failure.rejected }
                if let value = result["structuredContent"] {
                    let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
                    return String(decoding: data, as: UTF8.self)
                }
                guard let blocks = result["content"] as? [[String:Any]] else { throw Failure.invalid }
                let text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
                guard !text.isEmpty else { throw Failure.invalid }
                return text
            }
            if reuse { return try MCPReadPool.shared.call(server, timeout: 80, work: work) }
            return try session(server, timeout: 80, work: work)
        }.value
    }
}
