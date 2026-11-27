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
        case .idle:           return "Idle — chờ bạn nhắn"
        case .working:        return "Đang chạy"
        case .waitingForUser: return "Đang chờ bạn duyệt"
        case .stale:          return "Treo (không nhúc nhích)"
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
    let status: String?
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

    /// Quyết định state của một phiên từ dữ liệu file + tín hiệu phụ.
    /// - rawStatus: field `status` ("busy"/"idle"/khác).
    /// - isWaitingForPermission: hook Notification còn hiệu lực cho phiên này.
    /// - updatedAt: ms epoch, lần cuối phiên đổi trạng thái.
    /// - now: thời điểm hiện tại (ms epoch) — tham số hoá để test.
    static func state(
        rawStatus: String?,
        isWaitingForPermission: Bool,
        updatedAt: Double,
        now: Double
    ) -> SessionState {
        if isWaitingForPermission { return .waitingForUser }
        switch rawStatus {
        case "busy":
            let ageSec = (now - updatedAt) / 1000.0
            return ageSec > staleThreshold ? .stale : .working
        case "idle":
            return .idle
        default:
            return .idle  // thiếu/không rõ → coi là idle
        }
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

    /// sessionId của chính main session do Desk Buddy spawn — tự loại khỏi danh sách.
    var excludedSessionId: String?
    /// pid của chính app — phòng khi app cũng có file session.
    var excludedPID: Int32?

    /// Cung cấp tập sessionId đang chờ duyệt quyền (do PermissionWatcher nạp vào).
    var permissionWaitingProvider: (() -> Set<String>)?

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

    // MARK: - Refresh

    private func refresh() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: sessionsURL, includingPropertiesForKeys: nil) else {
            publish(sessions: [])
            return
        }
        let jsonFiles = files.filter { $0.pathExtension == "json" }
        if jsonFiles.isEmpty { publish(sessions: []); return }

        let waiting = permissionWaitingProvider?() ?? []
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
            if let ex = excludedSessionId, !ex.isEmpty, sid == ex { continue }
            if let exPid = excludedPID, pid == exPid { continue }

            let isWaiting = waiting.contains(sid)
            let state = SessionStateMachine.state(
                rawStatus: f.status,
                isWaitingForPermission: isWaiting,
                updatedAt: f.updatedAt ?? 0,
                now: now
            )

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
                waitingMessage: isWaiting ? "đang chờ bạn duyệt quyền" : nil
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
