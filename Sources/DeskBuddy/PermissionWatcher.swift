import Foundation

/// Vì sao một phiên đang "chờ user".
enum WaitKind: String, Equatable {
    case permission  // cần duyệt quyền (hook PermissionRequest)
    case input       // đang đợi user nhập (background agent: agent_needs_input)
}

/// Theo dõi ~/.deskbuddy/events/ nơi hook PermissionRequest/Notification ghi vào.
/// Mỗi file = một sự kiện "phiên cần user". Đọc xong thì xoá file.
/// KHÔNG dùng TTL: một phiên ở trạng thái "chờ" cho tới khi được `clear()` —
/// StatusMonitor gọi clear khi phiên hoạt động lại (status về busy).
final class PermissionWatcher: @unchecked Sendable {
    private let eventsURL: URL
    private let queue = DispatchQueue(label: "deskbuddy.permission.watcher", qos: .utility)

    private var dirSource: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private var pollTimer: DispatchSourceTimer?

    private let lock = NSLock()
    // sessionId → lý do đang chờ
    private var waiting: [String: WaitKind] = [:]

    /// Gọi khi tập "chờ" đổi, để StatusMonitor tính lại ngay.
    var onChange: (() -> Void)?

    init(eventsURL: URL? = nil) {
        if let url = eventsURL {
            self.eventsURL = url
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.eventsURL = home.appendingPathComponent(".deskbuddy/events")
        }
    }

    /// Map sessionId → lý do chờ hiện tại.
    func waitingKinds() -> [String: WaitKind] {
        lock.lock(); defer { lock.unlock() }
        return waiting
    }

    /// Tập sessionId đang chờ (bất kể lý do).
    func waitingSessionIDs() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(waiting.keys)
    }

    /// Phiên đã thoát khỏi trạng thái chờ (vd status về busy/idle) → xoá khỏi tập.
    func clear(sessionId: String) {
        lock.lock(); let removed = waiting.removeValue(forKey: sessionId) != nil; lock.unlock()
        if removed { onChange?() }
    }

    func start() {
        try? FileManager.default.createDirectory(at: eventsURL, withIntermediateDirectories: true)
        drain()
        watchDirectory()
        startPollTimer()
    }

    func stop() {
        pollTimer?.cancel(); pollTimer = nil
        dirSource?.cancel(); dirSource = nil
        if dirFD >= 0 { close(dirFD); dirFD = -1 }
    }

    // MARK: - Drain

    private struct EventFile: Decodable {
        struct Payload: Decodable {
            let session_id: String?
            let hook_event_name: String?
            let notification_type: String?
            let message: String?
            let cwd: String?
        }
        let payload: Payload?
    }

    /// Phân loại một payload → lý do chờ, hoặc nil nếu không phải tín hiệu "chờ user".
    static func classify(hookEvent: String?, notificationType: String?) -> WaitKind? {
        switch hookEvent {
        case "PermissionRequest":
            return .permission
        case "Notification":
            // CHỈ nhận khi là background agent thật sự chờ input.
            // KHÔNG nhận `idle_prompt`: nó bắn khi session chỉ NHÀN RỖI >60s (idle thường),
            // không phải phiên chủ động dừng để hỏi — báo nó sẽ gây dương tính giả.
            // `status: "waiting"` trong session file mới là nguồn chuẩn cho "chờ user".
            // Các type khác (auth_*, quota_*, elicitation_*, plugin_*, permission_prompt…) cũng bỏ.
            switch notificationType {
            case "agent_needs_input":
                return .input
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private func drain() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: eventsURL, includingPropertiesForKeys: nil) else { return }
        let jsonFiles = files.filter { $0.pathExtension == "json" }
        guard !jsonFiles.isEmpty else { return }

        var changed = false
        let decoder = JSONDecoder()
        for url in jsonFiles {
            defer { try? fm.removeItem(at: url) }   // đọc xong xoá ngay
            guard let data = try? Data(contentsOf: url),
                  let ev = try? decoder.decode(EventFile.self, from: data),
                  let sid = ev.payload?.session_id, !sid.isEmpty,
                  let kind = Self.classify(
                      hookEvent: ev.payload?.hook_event_name,
                      notificationType: ev.payload?.notification_type)
            else { continue }
            lock.lock()
            waiting[sid] = kind
            lock.unlock()
            changed = true
        }
        if changed { onChange?() }
    }

    // MARK: - Watchers

    private func watchDirectory() {
        dirFD = open(eventsURL.path, O_EVTONLY)
        guard dirFD >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: dirFD,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { [weak self] in
            guard let self, self.dirFD >= 0 else { return }
            close(self.dirFD); self.dirFD = -1
        }
        dirSource = source
        source.resume()
    }

    private func startPollTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1.0)
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        pollTimer = timer
    }
}
