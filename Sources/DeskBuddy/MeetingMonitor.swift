import AppKit
import ApplicationServices

// MARK: - MeetingMonitor
// Mỗi 5s (trên AXService.queue): Teams có cửa sổ cuộc họp không, có khung phụ đề không.
//  - Có cuộc họp, chưa thấy phụ đề → thanh "Đang chờ phụ đề" + nút Ghi (bug 2: trước đây
//    không có nút nào) + bubble nhắc bật live captions một lần.
//  - Thấy phụ đề → mời ghi.
//  - Đang ghi: chỉ dừng khi không còn dấu hiệu cuộc họp nào (>10s) mà cũng không thấy phụ đề,
//    hoặc mất phụ đề >15 phút. Mở chat Teams làm cửa sổ họp đổi tiêu đề thành "Chat | <tên họp>"
//    và giấu khung phụ đề: không được coi là hết họp (DECISIONS §5).

@MainActor
final class MeetingMonitor {
    var showPrompt: ((_ meetingTitle: String, _ start: @escaping () -> Void, _ skip: @escaping () -> Void) -> Void)?
    var showBubble: ((String) -> Void)?
    var onWaitingForCaptions: ((_ meetingTitle: String) -> Void)?
    var onMeetingGone: (() -> Void)?
    var onRecordingStarted: ((_ meetingId: Int64, _ title: String) -> Void)?
    var onRecordingEnded: ((_ meetingId: Int64) -> Void)?
    /// (số dòng đã lưu, đang thấy khung phụ đề)
    var onStats: ((Int, Bool) -> Void)?

    private var pollTimer: Timer?
    private var captionReader: CaptionReader?
    private var activeMeetingId: Int64?
    private var manualRecording = false
    private var promptedKey: String?
    private var skippedKey: String?
    private var waitingKey: String?
    private var meetingGoneTicks = 0
    private var captionGoneTicks = 0
    private var captionEverSeen = false
    private var lastProbe = Probe()

    struct Probe: Sendable {
        var teamsRunning = false
        var axTrusted = true
        var meetingTitle: String?
        var captionFound = false
        var meetingWindows = 0
        /// Chỉ khi đang ghi: còn dấu hiệu cuộc họp (cửa sổ họp, cửa sổ có tên cuộc họp đang ghi,
        /// hoặc cửa sổ nhỏ/floating của Teams như khung họp thu gọn).
        var meetingAlive = false
    }

    /// Thuần, có test: còn dấu hiệu cuộc họp đang ghi không.
    /// `windows`: (tiêu đề, floating) của mọi cửa sổ Teams.
    nonisolated static func meetingAlive(recordingTitle: String, meetingWindowCount: Int,
                                         windows: [(title: String, floating: Bool)]) -> Bool {
        if meetingWindowCount > 0 { return true }
        let t = recordingTitle.trimmingCharacters(in: .whitespaces)
        for w in windows {
            if w.floating { return true }   // khung họp thu gọn khi chuyển sang chat
            if t.count >= 3, w.title.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                return true                 // "Chat | <tên họp>": chat trong cuộc họp
            }
        }
        return false
    }

    var isRecording: Bool { activeMeetingId != nil }

    func start() {
        MeetingStore.shared.reopenStaleRecordings()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    func stop() {
        pollTimer?.invalidate()
        captionReader?.stop()
    }

    // MARK: - Probe (trên ax.queue)

    nonisolated static func probe(searchCaptions: Bool, recordingTitle: String? = nil) -> Probe {
        let ax = AXService.shared
        var p = Probe()
        p.axTrusted = ax.isTrusted
        guard ax.runningTeams() != nil else { return p }
        p.teamsRunning = true
        guard let pair = try? ax.teamsApp() else { return p }
        let wins = ax.meetingWindows(pair.0)
        p.meetingWindows = wins.count
        if let rt = recordingTitle {
            let all = ax.windows(pair.0).map { (title: ax.title($0), floating: ax.isFloating($0)) }
            p.meetingAlive = meetingAlive(recordingTitle: rt, meetingWindowCount: wins.count, windows: all)
        }
        guard let first = wins.first else { return p }
        p.meetingTitle = TeamsParse.meetingTitle(fromWindowTitle: ax.title(first))
        if searchCaptions {
            for w in wins {
                guard let wa = ax.webArea(of: w) else { continue }
                if ax.locate("captionContainer", under: wa) != nil { p.captionFound = true; break }
            }
        }
        return p
    }

    // MARK: - Poll

    private func poll() {
        let searchCaptions = !isRecording   // khi đang ghi, CaptionReader tự theo dõi khung
        let rt = isRecording ? recordingTitle : nil
        AXService.shared.queue.async { [weak self] in
            let p = Self.probe(searchCaptions: searchCaptions, recordingTitle: rt)
            Task { @MainActor in self?.apply(p) }
        }
    }

    private func apply(_ p: Probe) {
        if p.meetingWindows != lastProbe.meetingWindows || p.captionFound != lastProbe.captionFound
            || p.teamsRunning != lastProbe.teamsRunning {
            DiagLog.write("meeting", "probe teams=\(p.teamsRunning) ax=\(p.axTrusted) meetingWindows=\(p.meetingWindows) captions=\(p.captionFound)")
        }
        lastProbe = p

        if isRecording {
            guard !manualRecording else { return }
            if p.meetingAlive != lastAlive {
                lastAlive = p.meetingAlive
                DiagLog.write("meeting", "recording meetingAlive=\(p.meetingAlive) captionsVisible=\(captionVisible)")
            }
            // Hết họp: Teams tắt, hoặc không còn dấu hiệu cuộc họp và không thấy phụ đề >10s.
            if !p.teamsRunning || (!p.meetingAlive && !captionVisible) {
                meetingGoneTicks += 1
                if meetingGoneTicks >= 2 { DiagLog.write("meeting", "meeting gone → stop"); forceStop(); return }
            } else {
                meetingGoneTicks = 0
            }
            // Còn họp nhưng mất phụ đề quá lâu (tắt phụ đề, rời họp mà còn cửa sổ) → dừng sau 15 phút.
            if captionEverSeen {
                captionGoneTicks = captionVisible ? 0 : captionGoneTicks + 1
                if captionGoneTicks >= Self.captionGoneStopTicks {
                    DiagLog.write("meeting", "captions gone 15m → stop"); forceStop()
                }
            }
            return
        }

        guard let title = p.meetingTitle else {
            if waitingKey != nil || promptedKey != nil { onMeetingGone?() }
            waitingKey = nil; promptedKey = nil
            return
        }
        let key = title + "_" + dayString(Date())
        if p.captionFound {
            guard promptedKey != key, skippedKey != key else { return }
            promptedKey = key
            showPrompt?(title, { [weak self] in self?.startRecording(title: title) },
                        { [weak self] in self?.skippedKey = key })
        } else if waitingKey != key, skippedKey != key {
            waitingKey = key
            onWaitingForCaptions?(title)
        }
    }

    // MARK: - Recording

    /// Bấm Ghi (từ lời mời, thanh chờ phụ đề, /rec hoặc ⌘⇧R).
    func startFromUser() {
        guard !isRecording else { return }
        let title = lastProbe.meetingTitle ?? "Ghi thủ công"
        manualRecording = lastProbe.meetingTitle == nil
        startRecording(title: title)
    }

    func toggleFromUser() {
        if isRecording { forceStop() } else { startFromUser() }
    }

    func forceStop() {
        guard let mid = activeMeetingId else { return }
        captionReader?.stop()
        captionReader = nil
        MeetingStore.shared.endMeeting(mid, at: Date())
        activeMeetingId = nil
        manualRecording = false
        DiagLog.write("meeting", "recording ended meeting=\(mid) lines=\(MeetingStore.shared.countLines(meetingId: mid))")
        onRecordingEnded?(mid)
    }

    private func startRecording(title: String) {
        guard !isRecording else { return }
        meetingGoneTicks = 0
        captionGoneTicks = 0
        captionEverSeen = false
        captionVisible = false
        recordingTitle = title
        lastAlive = true
        let mid = MeetingStore.shared.createMeeting(title: title, startedAt: Date(), calendarEventId: nil)
        guard mid > 0 else {
            DiagLog.write("meeting", "createMeeting FAILED")
            showBubble?("Không tạo được cuộc họp trong database. Xem Chẩn đoán > Kiểm tra hệ thống.")
            return
        }
        activeMeetingId = mid
        DiagLog.write("meeting", "recording started meeting=\(mid) manual=\(manualRecording)")

        let reader = CaptionReader(meetingId: mid)
        reader.onInsert = { line in MeetingStore.shared.insertLineReturningId(line) }
        reader.onUpdate = { rowId, text, endTs in MeetingStore.shared.updateLine(rowId: rowId, text: text, endTs: endTs) }
        reader.onStats = { [weak self] lines, visible in
            self?.handleStats(meetingId: mid, lines: lines, visible: visible)
        }
        reader.start()
        captionReader = reader
        onRecordingStarted?(mid, title)
    }

    private var captionVisible = false
    private var recordingTitle: String?
    private var lastAlive = true
    /// 15 phút × 12 tick/phút (poll 5s).
    static let captionGoneStopTicks = 15 * 12

    private func handleStats(meetingId: Int64, lines: Int, visible: Bool) {
        guard activeMeetingId == meetingId else { return }
        captionVisible = visible
        if visible { captionEverSeen = true }
        onStats?(lines, visible)
    }

    // MARK: - Debug

    func debugDetect(completion: @escaping @MainActor (String) -> Void) {
        AXService.shared.queue.async {
            let p = Self.probe(searchCaptions: true)
            let info = TeamsReader.debugInfo()
            let infoText = (try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "\(info)"
            let msg = """
            ts=\(Date())
            teamsRunning=\(p.teamsRunning) axTrusted=\(p.axTrusted)
            meetingWindows=\(p.meetingWindows) meetingTitleLen=\(p.meetingTitle?.count ?? 0)
            captionContainerFound=\(p.captionFound)
            \(infoText)
            """
            Task { @MainActor in completion(msg) }
        }
    }

    private func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}
