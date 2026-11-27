import Foundation

/// Theo dõi ~/.deskbuddy/events/ nơi hook `Notification` ghi vào.
/// Mỗi file = một sự kiện "phiên hỏi quyền". Đọc xong thì xoá file.
/// Giữ sessionId trong trạng thái "chờ duyệt" tối đa `ttl`, trừ khi được xoá sớm
/// (khi phiên quay về busy/idle, StatusMonitor sẽ không còn thấy nó là waiting).
final class PermissionWatcher: @unchecked Sendable {
    private let eventsURL: URL
    private let queue = DispatchQueue(label: "deskbuddy.permission.watcher", qos: .utility)
    private let ttl: TimeInterval

    private var dirSource: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private var pollTimer: DispatchSourceTimer?

    private let lock = NSLock()
    // sessionId → thời điểm hết hạn
    private var waiting: [String: Date] = [:]

    /// Gọi khi tập "chờ duyệt" đổi, để StatusMonitor tính lại ngay.
    var onChange: (() -> Void)?

    init(eventsURL: URL? = nil, ttl: TimeInterval = 5 * 60) {
        if let url = eventsURL {
            self.eventsURL = url
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.eventsURL = home.appendingPathComponent(".deskbuddy/events")
        }
        self.ttl = ttl
    }

    /// Tập sessionId đang chờ duyệt quyền (đã lọc hết hạn).
    func waitingSessionIDs() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        waiting = waiting.filter { $0.value > now }
        return Set(waiting.keys)
    }

    /// Phiên đã thoát khỏi trạng thái chờ (vd status về idle) → xoá khỏi tập.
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
            let message: String?
            let cwd: String?
        }
        let payload: Payload?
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
                  let sid = ev.payload?.session_id, !sid.isEmpty
            else { continue }
            // Chỉ quan tâm Notification (hook duy nhất ta cài), nhưng không chặn cứng
            // phòng khi payload thiếu hook_event_name.
            lock.lock()
            waiting[sid] = Date().addingTimeInterval(ttl)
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
