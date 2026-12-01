import AppKit
import ApplicationServices

// MARK: - CaptionReader
// Đọc live captions từ Teams qua Accessibility API.
// Poll 500ms → đọc AX rows → track theo CFHash(element) → emit khi câu ổn định.
//
// Element identity: Teams giữ nguyên AXUIElement object cho mỗi caption row
// (confirmed 42/46 hashes stable 20/20 polls). Dùng CFHash làm row ID thay vì
// so sánh text — tránh hoàn toàn vấn đề duplicate từ cửa sổ trượt.

final class CaptionReader: @unchecked Sendable {
    var onInsert: ((MeetingLine) -> Int64)?   // INSERT row, trả rowId
    var onUpdate: ((Int64, String, Date) -> Void)?  // UPDATE rowId với text mới
    var onLine: ((MeetingLine) -> Void)?      // legacy, không dùng
    var onStopped: (@Sendable () -> Void)?
    var initialContainer: AXUIElement?  // set by MeetingMonitor before start()

    private let meetingId: Int64
    private let bundleId: String

    private var appElement: AXUIElement?
    private var containerElement: AXUIElement?
    private var axObserver: AXObserver?
    private var pollTimer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "vn.deskbuddy.captionreader", qos: .userInitiated)

    // Element-based tracking: hash → entry
    private var tracked: [CFHashCode: TrackedRow] = [:]
    private var containerMissingCount = 0

    init(meetingId: Int64, bundleId: String = "com.microsoft.teams2") {
        self.meetingId = meetingId
        self.bundleId = bundleId
    }

    // MARK: - Start / Stop

    func logToFile(_ msg: String) {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".deskbuddy/caption_reader.log").path
        let line = "\(Date()): \(msg)\n"
        if let data = line.data(using: .utf8),
           let fh = FileHandle(forWritingAtPath: path) {
            fh.seekToEndOfFile(); fh.write(data); fh.closeFile()
        } else {
            FileManager.default.createFile(atPath: path, contents: line.data(using: .utf8))
        }
    }

    func start() {
        let pid = NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == bundleId })?.processIdentifier
        guard let pid else {
            NSLog("[CaptionReader] start: Teams not found")
            onStopped?()
            return
        }
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(el, 1.0)
        queue.async { self.setup(pid: pid, appEl: el) }
    }

    func stop() {
        logToFile("stop() called")
        queue.async { self.teardown() }
    }

    // MARK: - Setup

    private func setup(pid: pid_t, appEl: AXUIElement) {
        logToFile("setup pid=\(pid)")
        Thread.sleep(forTimeInterval: 0.5)
        appElement = appEl
        if let c = initialContainer { containerElement = c; logToFile("using initialContainer") }

        var obs: AXObserver?
        AXObserverCreate(pid, { _, _, _, ctx in
            guard let ctx = ctx else { return }
            let reader = Unmanaged<CaptionReader>.fromOpaque(ctx).takeUnretainedValue()
            reader.queue.async { reader.takeSnapshot() }
        }, &obs)
        axObserver = obs

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in self?.takeSnapshot() }
        timer.resume()
        pollTimer = timer

        queue.asyncAfter(deadline: .now() + 1.0) { self.takeSnapshot() }
    }

    private func teardown() {
        logToFile("teardown called")
        pollTimer?.cancel()
        pollTimer = nil
        if let obs = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        axObserver = nil
        flushAllTracked()
        DispatchQueue.main.async { [weak self] in self?.onStopped?() }
    }

    // MARK: - Snapshot

    private func takeSnapshot() {
        guard let app = appElement else { return }

        if containerElement == nil {
            containerElement = findCaptionContainer(in: app)
            logToFile("re-find container: \(containerElement != nil ? "found" : "nil")")
        }

        guard let container = containerElement else {
            containerMissingCount += 1
            logToFile("container missing count=\(containerMissingCount)")
            return
        }
        containerMissingCount = 0

        var childrenRef: CFTypeRef?
        let axResult = AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef)
        guard axResult == .success, let rows = childrenRef as? [AXUIElement] else {
            if axResult == .invalidUIElement { containerElement = nil }
            logToFile("snapshot axResult=\(axResult.rawValue)")
            return
        }

        logToFile("snapshot rows=\(rows.count)")
        processRows(rows)
    }

    // MARK: - Element-based tracking

    private struct TrackedRow {
        var hash: CFHashCode
        var speaker: String?
        var text: String
        var firstSeen: Date
        var lastChanged: Date
        var rowId: Int64 = -1   // SQLite rowid sau khi INSERT
    }

    private func processRows(_ rows: [AXUIElement]) {
        let now = Date()
        var seenHashes = Set<CFHashCode>()
        var lastSpeaker: String? = nil

        for row in rows {
            let h = CFHash(row)
            seenHashes.insert(h)

            var rowChildrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(row, kAXChildrenAttribute as CFString, &rowChildrenRef) == .success,
                  let children = rowChildrenRef as? [AXUIElement], children.count >= 2 else { continue }

            let speaker = strAttr(children[0], kAXValueAttribute as String)?.nilIfEmpty
                ?? strAttr(children[0], "AXTitle")?.nilIfEmpty
                ?? lastSpeaker
            let text = strAttr(children[1], kAXValueAttribute as String)
                ?? strAttr(children[1], "AXTitle")
                ?? ""
            guard !text.isEmpty else { continue }
            lastSpeaker = speaker

            if var entry = tracked[h] {
                if entry.text != text {
                    // Text thay đổi → UPDATE row đã INSERT
                    entry.text = text
                    entry.lastChanged = now
                    tracked[h] = entry
                    if entry.rowId > 0 {
                        onUpdate?(entry.rowId, text, now)
                        logToFile("update rowId=\(entry.rowId) text='\(text.prefix(60))'")
                    }
                }
            } else {
                // Row mới → INSERT ngay
                var entry = TrackedRow(hash: h, speaker: speaker, text: text,
                                       firstSeen: now, lastChanged: now)
                let line = MeetingLine(meetingId: meetingId, startTs: now, endTs: now,
                                       speaker: speaker, text: text)
                let rowId = onInsert?(line) ?? -1
                entry.rowId = rowId
                tracked[h] = entry
                logToFile("insert rowId=\(rowId) speaker='\(speaker ?? "?")' text='\(text.prefix(60))'")
            }
        }

        // Row biến mất → không cần làm gì (đã INSERT, text cuối đã UPDATE)
        for h in tracked.keys where !seenHashes.contains(h) {
            tracked.removeValue(forKey: h)
        }
    }

    private func flushAllTracked() {
        // Tất cả row đã được INSERT ngay khi thấy, không cần flush
        tracked.removeAll()
    }

    // MARK: - Locator

    private func findCaptionContainer(in app: AXUIElement) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else { return nil }

        for win in windows {
            for waPath in [[0,1,0,0,0,0], [0,0,1,0,0,0]] {
                if let webArea = navigateTo(win, path: waPath),
                   strAttr(webArea, kAXRoleAttribute as String) == "AXWebArea" {
                    if let container = navigateTo(webArea, path: [0,0,0,4,0,0,0,2,0,0,0]) {
                        if isCaptionContainer(container) { return container }
                    }
                }
            }
        }
        return nil
    }

    private func navigateTo(_ el: AXUIElement, path: [Int]) -> AXUIElement? {
        var cur = el
        for idx in path {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(cur, kAXChildrenAttribute as CFString, &ref) == .success,
                  let children = ref as? [AXUIElement], idx < children.count else { return nil }
            cur = children[idx]
        }
        return cur
    }

    private func isCaptionContainer(_ el: AXUIElement) -> Bool {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let rows = childrenRef as? [AXUIElement], !rows.isEmpty else { return false }
        if let first = rows.first {
            var fc: CFTypeRef?
            if AXUIElementCopyAttributeValue(first, kAXChildrenAttribute as CFString, &fc) == .success,
               let children = fc as? [AXUIElement], children.count >= 2 { return true }
        }
        return false
    }

    private func strAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val else { return nil }
        if CFGetTypeID(v) == CFStringGetTypeID() { return v as? String }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
