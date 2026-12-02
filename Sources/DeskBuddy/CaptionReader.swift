import AppKit
import ApplicationServices

// MARK: - CaptionReader: đọc phụ đề Teams mỗi 500ms trên AXService.queue
//
// Tìm khung phụ đề theo locator `captionContainer` (cache, kiểm tra lại bằng 1 call),
// chụp AXNode có giới hạn, parse dòng (TeamsParse.captionRows), gán token bằng
// CFEqual, đưa vào CaptionTracker → INSERT/UPDATE theo rowid.

final class CaptionReader: @unchecked Sendable {
    var onInsert: ((MeetingLine) -> Int64)?
    var onUpdate: ((Int64, String, Date) -> Void)?
    /// (số dòng đã lưu, đang thấy khung phụ đề) — gọi trên main mỗi khi đổi.
    var onStats: (@MainActor @Sendable (Int, Bool) -> Void)?
    var onStopped: (@Sendable () -> Void)?

    private let meetingId: Int64
    private var ax: AXService { AXService.shared }
    private var timer: DispatchSourceTimer?
    private let tracker = CaptionTracker()
    private var rowIds: [Int: Int64] = [:]
    /// Phần tử dòng của snapshot trước + token đã gán.
    private var prevElements: [(AXUIElement, Int)] = []
    private var nextToken = 1
    private var linesSaved = 0
    private var containerVisible = false
    private var lastStats: (Int, Bool) = (-1, false)
    private var missingTicks = 0
    private var recordURL: URL?

    static let recordSnapshotsKey = "deskbuddy.recordCaptionSnapshots"

    init(meetingId: Int64) {
        self.meetingId = meetingId
    }

    func start() {
        DiagLog.write("meeting", "reader start meeting=\(meetingId)")
        if UserDefaults.standard.bool(forKey: Self.recordSnapshotsKey) {
            let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/debug")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            recordURL = dir.appendingPathComponent("captions-\(meetingId).jsonl")
            DiagLog.write("meeting", "recording snapshots → \(recordURL!.lastPathComponent)")
        }
        let t = DispatchSource.makeTimerSource(queue: ax.queue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        ax.queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel(); self.timer = nil
            DiagLog.write("meeting", "reader stop meeting=\(self.meetingId) lines=\(self.linesSaved)")
            let cb = self.onStopped
            DispatchQueue.main.async { cb?() }
        }
    }

    // MARK: - Tick (trên ax.queue)

    private func tick() {
        guard let container = findContainer() else {
            missingTicks += 1
            if missingTicks == 1 || missingTicks % 120 == 0 {
                DiagLog.write("meeting", "caption container missing ticks=\(missingTicks)")
            }
            setVisible(false)
            return
        }
        missingTicks = 0
        setVisible(true)

        let limits = ax.target("captionContainer")?.snapshot ?? AXLimits(maxDepth: 6, maxNodes: 600, maxSeconds: 1)
        let (node, elements) = ax.snapshot(container, limits: limits, elementsUpTo: 6)
        let rows = TeamsParse.captionRows(node)

        // Token theo CFEqual với phần tử dòng của snapshot trước.
        var current: [(AXUIElement, Int)] = []
        var obs: [CaptionObservation] = []
        for r in rows {
            var token: Int?
            if let el = elements[r.path] {
                if let match = prevElements.first(where: { CFEqual($0.0, el) }) {
                    token = match.1
                } else {
                    token = nextToken; nextToken += 1
                }
                current.append((el, token!))
            }
            obs.append(CaptionObservation(token: token, speaker: r.speaker, text: r.text))
        }
        prevElements = current
        record(obs)

        let now = Date()
        for ev in tracker.ingest(obs) {
            switch ev {
            case .insert(let id, let speaker, let text):
                let line = MeetingLine(meetingId: meetingId, startTs: now, endTs: now, speaker: speaker, text: text)
                let rowId = onInsert?(line) ?? -1
                if rowId > 0 { rowIds[id] = rowId; linesSaved += 1 }
                else { DiagLog.write("meeting", "INSERT failed meeting=\(meetingId)") }
            case .update(let id, let text):
                if let rowId = rowIds[id] { onUpdate?(rowId, text, now) }
            }
        }
        publishStats()
    }

    private var cached: AXUIElement?
    private var lastSearch = Date.distantPast

    /// Container đã cache còn sống → dùng luôn (1 call). Mất → tìm lại, tối đa mỗi 5s.
    private func findContainer() -> AXUIElement? {
        if let c = cached, ax.isAlive(c) { return c }
        cached = nil
        guard Date().timeIntervalSince(lastSearch) >= 5 else { return nil }
        lastSearch = Date()
        guard let pair = try? ax.teamsApp() else { return nil }
        let app = pair.0
        var wins = ax.meetingWindows(app)
        if let main = ax.mainWindow(app), !wins.contains(where: { CFEqual($0, main) }) { wins.append(main) }
        for w in wins {
            guard let wa = ax.webArea(of: w) else { continue }
            if let c = ax.locate("captionContainer", under: wa) { cached = c; return c }
        }
        return nil
    }

    private func setVisible(_ v: Bool) {
        guard v != containerVisible else { return }
        containerVisible = v
        DiagLog.write("meeting", "caption container \(v ? "found" : "lost")")
        publishStats()
    }

    private func publishStats() {
        let s = (linesSaved, containerVisible)
        guard s != lastStats else { return }
        lastStats = s
        let cb = onStats
        Task { @MainActor in cb?(s.0, s.1) }
    }

    /// Chế độ debug: ghi mọi snapshot vào ~/.deskbuddy/debug/captions-<id>.jsonl (MEETINGS B.4).
    private func record(_ obs: [CaptionObservation]) {
        guard let url = recordURL else { return }
        struct Line: Encodable { let ts: Double; let rows: [CaptionObservation] }
        guard let data = try? JSONEncoder().encode(Line(ts: Date().timeIntervalSince1970, rows: obs)) else { return }
        var line = data; line.append(0x0A)
        if let fh = FileHandle(forWritingAtPath: url.path) {
            fh.seekToEndOfFile(); fh.write(line); fh.closeFile()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: line)
        }
    }
}
