import Foundation

/// Trạng thái hiển thị của một phiên Claude Code.
/// Nguồn chính: field `status` trong ~/.claude/sessions/<pid>.json (busy/idle),
/// gộp thêm tín hiệu "chờ duyệt quyền" từ hook Notification.
enum SessionState: String, Equatable {
    case idle            // status == idle
    case working         // status == busy
    case waitingForUser  // hook Notification vừa bắn, chờ người dùng duyệt quyền
    case stale           // busy nhưng không nhúc nhích > staleThreshold

    var label: String {
        switch self {
        case .idle:           return "Idle"
        case .working:        return "Working"
        case .waitingForUser: return "Waiting for you"
        case .stale:          return "Stale"
        }
    }
}

/// Trạng thái gộp của toàn bộ phiên, dùng cho animation của nhân vật.
enum MascotMood: String, Equatable {
    case noSession   // không có phiên nào
    case idle        // có phiên, tất cả idle
    case working     // có ít nhất một phiên đang chạy
    case attention   // có ít nhất một phiên chờ duyệt quyền
    case error       // có phiên treo (stale)
}

/// Dữ liệu thô đọc từ ~/.claude/sessions/<pid>.json.
struct SessionFile: Decodable {
    let pid: Int32?
    let status: String?        // "busy" | "idle" | "waiting"
    let waitingFor: String?    // vd "input needed" khi status == "waiting"
    let updatedAt: Double?
    let startedAt: Double?
    let entrypoint: String?
    let cwd: String?
    let name: String?
    let title: String?
    let sessionId: String?
    let messagingSocketPath: String?
}

/// Một phiên Claude Code đang sống, đưa lên UI.
struct SessionInfo: Equatable {
    let sessionId: String
    let pid: Int32
    let name: String
    let state: SessionState
    let cwd: String
    let entrypoint: String
    let title: String?
    let updatedAt: Double
    let startedAt: Double
    let messagingSocketPath: String?
    /// message kèm theo khi đang waitingForUser (từ hook Notification).
    let waitingMessage: String?

    /// 8 ký tự đầu của sessionId — khớp với output `--by session`.
    var sessionKey: String { String(sessionId.prefix(8)) }

    /// cwd rút gọn để hiển thị: `~` cho home, chỉ giữ 2 thành phần cuối.
    var displayCwd: String {
        guard !cwd.isEmpty else { return "" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = cwd
        if path == home {
            return "~"
        } else if path.hasPrefix(home + "/") {
            path = "~/" + String(path.dropFirst(home.count + 1))
        }
        let parts = path.split(separator: "/")
        if parts.count > 2 {
            return "…/" + parts.suffix(2).joined(separator: "/")
        }
        return path
    }
}

/// Logic quyết định trạng thái — tách ra pure function để unit-test độc lập,
/// không phụ thuộc filesystem.
enum SessionStateMachine {
    /// > ngưỡng này mà `updatedAt` không đổi trong khi busy → coi là stale.
    static let staleThreshold: TimeInterval = 30 * 60

    /// Quyết định state của một phiên.
    /// Nguồn chính là `status` do Claude Code ghi: "waiting" → chờ user (tự clear khi đổi).
    /// Ngoài ra, hook (`PermissionRequest`/`agent_needs_input`) có thể báo "chờ user" SỚM hơn khi
    /// status chưa kịp chuyển — ta tôn trọng cờ hook MIỄN LÀ status không phải "busy".
    /// `busy` luôn thắng (session đang chạy thật) nên không bao giờ treo như bug TTL cũ.
    /// - rawStatus: field `status` ("busy"/"idle"/"waiting"/khác).
    /// - hookWaiting: hook đang báo phiên chờ user (permission/input).
    /// - updatedAt: ms epoch, lần cuối phiên đổi trạng thái.
    /// - now: thời điểm hiện tại (ms epoch) — tham số hoá để test.
    static func state(
        rawStatus: String?,
        hookWaiting: Bool,
        updatedAt: Double,
        now: Double
    ) -> SessionState {
        if rawStatus == "busy" {
            let ageSec = (now - updatedAt) / 1000.0
            return ageSec > staleThreshold ? .stale : .working
        }
        // Không busy: "waiting" của status, hoặc cờ hook, đều → chờ user.
        if rawStatus == "waiting" || hookWaiting { return .waitingForUser }
        switch rawStatus {
        case "idle":
            return .idle
        default:
            return .idle  // thiếu/không rõ → coi là idle
        }
    }

    /// Câu chữ hiển thị cho phiên đang chờ user. Ưu tiên lý do từ hook (phân biệt
    /// permission vs input); nếu không có hook thì suy từ `waitingFor` của session file;
    /// mặc định coi là chờ input.
    static func waitingReason(hookKind: WaitKind?, waitingFor: String?) -> String {
        if let k = hookKind {
            return k == .permission ? "needs your permission" : "waiting for your input"
        }
        // Không có hook: dựa vào waitingFor. Claude ghi "input needed" cho chờ nhập;
        // nếu nhắc tới quyền/permission thì coi là xin quyền.
        if let w = waitingFor?.lowercased(), w.contains("permission") {
            return "needs your permission"
        }
        return "waiting for your input"
    }

    /// Trạng thái gộp cho nhân vật từ danh sách phiên.
    static func mood(for sessions: [SessionInfo]) -> MascotMood {
        if sessions.isEmpty { return .noSession }
        if sessions.contains(where: { $0.state == .waitingForUser }) { return .attention }
        if sessions.contains(where: { $0.state == .stale }) { return .error }
        if sessions.contains(where: { $0.state == .working }) { return .working }
        return .idle
    }
}

private func isProcessAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}

/// Theo dõi ~/.claude/sessions/*.json và phát danh sách phiên + mood ra UI.
final class StatusMonitor: @unchecked Sendable {
    private let sessionsURL: URL
    private let queue = DispatchQueue(label: "deskbuddy.status.monitor", qos: .utility)

    // watcher thư mục
    private var dirSource: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1

    // watcher từng file: path → (fd, source)
    private var fileWatchers: [String: (Int32, DispatchSourceFileSystemObject)] = [:]

    // poll fallback
    private var pollTimer: DispatchSourceTimer?

    /// sessionId của chính main session do Cotlet spawn — tự loại khỏi danh sách.
    /// Đọc lại mỗi lần refresh: id bộ não đổi khi xoá chat / sang ngày mới / lần đầu chạy.
    var excludedSessionIdProvider: (() -> String?)?
    /// Thư mục làm việc của bộ não (~/.deskbuddy/workspace). Phiên nào chạy ở đây là bộ não,
    /// loại ra kể cả khi chưa biết sessionId (trước đây bị đếm trùng thành một session thường).
    var excludedCwds: [String] = []
    /// pid của chính app — phòng khi app cũng có file session.
    var excludedPID: Int32?

    /// Cung cấp map sessionId → lý do chờ (do PermissionWatcher nạp vào).
    var permissionWaitingProvider: (() -> [String: WaitKind])?
    /// Gọi khi phát hiện phiên đã hoạt động lại (busy) nhưng vẫn còn cờ waiting cũ —
    /// để PermissionWatcher xoá cờ đó ngay (self-heal, thay cho TTL).
    var onSessionResumed: ((String) -> Void)?

    var onChange: ((MascotMood, [SessionInfo]) -> Void)?

    private(set) var sessions: [SessionInfo] = []
    private(set) var mood: MascotMood = .noSession

    /// Thời điểm bắt đầu của phiên sống lâu nhất — để tính token theo phiên.
    var oldestSessionDate: Date? {
        sessions.compactMap { s -> Date? in
            guard s.startedAt > 0 else { return nil }
            return Date(timeIntervalSince1970: s.startedAt / 1000)
        }.min()
    }

    init(sessionsURL: URL? = nil) {
        if let url = sessionsURL {
            self.sessionsURL = url
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.sessionsURL = home.appendingPathComponent(".claude/sessions")
        }
    }

    func start() {
        refresh()
        watchDirectory()
        watchCurrentFiles()
        startPollTimer()
    }

    func stop() {
        pollTimer?.cancel(); pollTimer = nil
        dirSource?.cancel(); dirSource = nil
        if dirFD >= 0 { close(dirFD); dirFD = -1 }
        for (_, (fd, src)) in fileWatchers { src.cancel(); close(fd) }
        fileWatchers.removeAll()
    }

    /// Gọi khi tín hiệu quyền thay đổi để tính lại ngay, không đợi poll.
    func refreshNow() { queue.async { [weak self] in self?.refresh() } }

    /// So đường dẫn đã chuẩn hoá (bỏ "/" cuối, giải symlink như /private/var).
    static func isExcludedCwd(_ cwd: String?, excluded: [String]) -> Bool {
        guard let cwd, !cwd.isEmpty, !excluded.isEmpty else { return false }
        func norm(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
        let c = norm(cwd)
        return excluded.contains { norm($0) == c }
    }

    // MARK: - Refresh

    private func refresh() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: sessionsURL, includingPropertiesForKeys: nil) else {
            publish(sessions: [])
            return
        }
        let jsonFiles = files.filter { $0.pathExtension == "json" }
        if jsonFiles.isEmpty { publish(sessions: []); return }

        let waiting = permissionWaitingProvider?() ?? [:]
        let now = Date().timeIntervalSince1970 * 1000
        var live: [SessionInfo] = []
        let decoder = JSONDecoder()

        for url in jsonFiles {
            guard let data = try? Data(contentsOf: url),
                  let f = try? decoder.decode(SessionFile.self, from: data)
            else { continue }
            guard let pid = f.pid, isProcessAlive(pid) else { continue }
            let sid = f.sessionId ?? ""
            // Tự loại chính mình.
            if let ex = excludedSessionIdProvider?(), !ex.isEmpty, sid == ex { continue }
            if Self.isExcludedCwd(f.cwd, excluded: excludedCwds) { continue }
            if let exPid = excludedPID, pid == exPid { continue }

            let waitKind = waiting[sid]
            let state = SessionStateMachine.state(
                rawStatus: f.status,
                hookWaiting: waitKind != nil,
                updatedAt: f.updatedAt ?? 0,
                now: now
            )
            let waitingMessage: String? = (state == .waitingForUser)
                ? SessionStateMachine.waitingReason(hookKind: waitKind, waitingFor: f.waitingFor)
                : nil
            // Session đang chạy lại thật (busy) mà còn cờ hook cũ → dọn (self-heal).
            // KHÔNG dọn khi idle+hook: đó vẫn là "chờ input", giữ cờ.
            if f.status == "busy", waitKind != nil { onSessionResumed?(sid) }

            live.append(SessionInfo(
                sessionId: sid,
                pid: pid,
                name: f.name ?? "Claude session",
                state: state,
                cwd: f.cwd ?? "",
                entrypoint: f.entrypoint ?? "",
                title: f.title.flatMap { $0.isEmpty ? nil : $0 },
                updatedAt: f.updatedAt ?? 0,
                startedAt: f.startedAt ?? 0,
                messagingSocketPath: f.messagingSocketPath,
                waitingMessage: waitingMessage
            ))
        }

        // Ưu tiên: chờ duyệt → đang chạy → còn lại; trong mỗi nhóm, mới nhất trước.
        live.sort { a, b in
            func rank(_ s: SessionState) -> Int {
                switch s {
                case .waitingForUser: return 0
                case .working, .stale: return 1
                case .idle: return 2
                }
            }
            if rank(a.state) != rank(b.state) { return rank(a.state) < rank(b.state) }
            return a.updatedAt > b.updatedAt
        }
        publish(sessions: live)
    }

    private func publish(sessions: [SessionInfo]) {
        self.sessions = sessions
        let newMood = SessionStateMachine.mood(for: sessions)
        self.mood = newMood
        let snapshot = sessions
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(newMood, snapshot)
        }
    }

    // MARK: - Directory watcher

    private func watchDirectory() {
        dirFD = open(sessionsURL.path, O_EVTONLY)
        guard dirFD >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.refresh()
            self?.watchCurrentFiles()
        }
        source.setCancelHandler { [weak self] in
            guard let self, self.dirFD >= 0 else { return }
            close(self.dirFD); self.dirFD = -1
        }
        dirSource = source
        source.resume()
    }

    // MARK: - Per-file watchers

    private func watchCurrentFiles() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: sessionsURL, includingPropertiesForKeys: nil) else { return }
        let jsonPaths = Set(files.filter { $0.pathExtension == "json" }.map { $0.path })

        for path in fileWatchers.keys where !jsonPaths.contains(path) {
            if let (fd, src) = fileWatchers.removeValue(forKey: path) { src.cancel(); close(fd) }
        }
        for path in jsonPaths where fileWatchers[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .attrib, .extend],
                queue: queue
            )
            source.setEventHandler { [weak self] in self?.refresh() }
            source.setCancelHandler { close(fd) }
            source.resume()
            fileWatchers[path] = (fd, source)
        }
    }

    // MARK: - Poll fallback

    private func startPollTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1.0)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        pollTimer = timer
    }
}
