import AppKit
import ApplicationServices

// MARK: - CaptionReader
// Đọc live captions từ Teams qua Accessibility API.
// AXObserver + 500ms poll → snapshot [(speaker, text)] → dedup/chốt (B.3) → ghi DB.

final class CaptionReader: @unchecked Sendable {
    var onLine: ((MeetingLine) -> Void)?
    var onStopped: (@Sendable () -> Void)?
    var initialContainer: AXUIElement?  // set by MeetingMonitor before start()

    private let meetingId: Int64
    private let bundleId: String

    private var appElement: AXUIElement?
    private var containerElement: AXUIElement?
    private var axObserver: AXObserver?
    private var pollTimer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "vn.deskbuddy.captionreader", qos: .userInitiated)

    // Dedup state
    private var openEntries: [OpenEntry] = []
    private var finalized: [FinalizedEntry] = []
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
        // Lấy PID và tạo app element trên main thread
        let pid = NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == bundleId })?.processIdentifier
        guard let pid else {
            NSLog("[CaptionReader] start: Teams not found")
            onStopped?()
            return
        }
        // Set AX enhancements trên main thread — cần thiết trước khi navigate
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
        // Use pre-found container if available
        if let c = initialContainer { containerElement = c; logToFile("using initialContainer") }

        // Register AXObserver — dùng passUnretained, lifetime được đảm bảo bởi pollTimer
        var obs: AXObserver?
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        AXObserverCreate(pid, { _, element, notif, ctx in
            guard let ctx = ctx else { return }
            let reader = Unmanaged<CaptionReader>.fromOpaque(ctx).takeUnretainedValue()
            reader.queue.async { reader.takeSnapshot() }
        }, &obs)
        axObserver = obs

        // Poll every 500ms as backup
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in self?.takeSnapshot() }
        timer.resume()
        pollTimer = timer

        // Initial snapshot after 1s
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
        flushAllOpen()
        NSLog("[CaptionReader] teardown called, stack: %@", Thread.callStackSymbols.prefix(5).joined(separator: "\n"))
        DispatchQueue.main.async { [weak self] in self?.onStopped?() }
    }

    // MARK: - Snapshot

    private func takeSnapshot() {
        guard let app = appElement else { return }

        // Re-find container if nil or invalid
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

        // Read caption rows
        var childrenRef: CFTypeRef?
        let axResult = AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef)
        guard axResult == .success, let rows = childrenRef as? [AXUIElement] else {
            if axResult == .invalidUIElement {
                containerElement = nil
            }
            logToFile("snapshot axResult=\(axResult.rawValue)")
            return
        }

        logToFile("snapshot rows=\(rows.count)")

        var snapshot: [(speaker: String?, text: String)] = []
        var lastSpeaker: String? = nil
        var loggedOnce = false

        for row in rows {
            var rowChildrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(row, kAXChildrenAttribute as CFString, &rowChildrenRef) == .success,
                  let children = rowChildrenRef as? [AXUIElement], children.count >= 2 else { continue }
            let speaker = strAttr(children[0], kAXValueAttribute as String)?.nilIfEmpty
                ?? strAttr(children[0], "AXTitle")?.nilIfEmpty
                ?? lastSpeaker
            let text = strAttr(children[1], kAXValueAttribute as String)
                ?? strAttr(children[1], "AXTitle")
                ?? ""
            if !loggedOnce {
                let s0v = strAttr(children[0], kAXValueAttribute as String) ?? "nil"
                let s0t = strAttr(children[0], "AXTitle") ?? "nil"
                let s1v = strAttr(children[1], kAXValueAttribute as String) ?? "nil"
                let s1t = strAttr(children[1], "AXTitle") ?? "nil"
                logToFile("row[0] val='\(s0v)' title='\(s0t)'")
                logToFile("row[1] val='\(s1v)' title='\(s1t)'")
                loggedOnce = true
            }
            guard !text.isEmpty else { continue }
            lastSpeaker = speaker
            snapshot.append((speaker: speaker, text: text))
        }

        processSnapshot(snapshot)
    }

    // MARK: - Dedup / Finalize (B.3)

    private struct OpenEntry {
        var id: UUID = UUID()
        var speaker: String?
        var text: String
        var firstSeen: Date = Date()
        var lastChanged: Date = Date()
    }

    private struct FinalizedEntry {
        var speaker: String?
        var text: String
        var startTs: Date
        var endTs: Date
    }

    private func processSnapshot(_ snapshot: [(speaker: String?, text: String)]) {
        let now = Date()

        // Mark which open entries were seen this snapshot
        var matched = Set<UUID>()

        for (snapSpeaker, snapText) in snapshot {
            if let idx = bestMatch(for: snapSpeaker, text: snapText, in: openEntries) {
                let old = openEntries[idx].text
                matched.insert(openEntries[idx].id)
                if old != snapText {
                    openEntries[idx].text = snapText
                    openEntries[idx].lastChanged = now
                }
            } else {
                openEntries.append(OpenEntry(speaker: snapSpeaker, text: snapText, firstSeen: now, lastChanged: now))
                matched.insert(openEntries.last!.id)
            }
        }

        // Finalize entries that disappeared from snapshot or haven't changed in 2.5s
        var toFinalize: [Int] = []
        for (i, entry) in openEntries.enumerated() {
            let disappeared = !matched.contains(entry.id)
            let stale = now.timeIntervalSince(entry.lastChanged) >= 2.5
            if disappeared || stale {
                toFinalize.append(i)
            }
        }

        for i in toFinalize.reversed() {
            let entry = openEntries.remove(at: i)
            commitEntry(entry, endTs: now)
        }

        // Also finalize entries that have a newer entry for same speaker
        var speakerLatest: [String: Date] = [:]
        for entry in openEntries {
            let key = entry.speaker ?? ""
            speakerLatest[key] = max(speakerLatest[key] ?? .distantPast, entry.firstSeen)
        }
        var toFinalizeOld: [Int] = []
        for (i, entry) in openEntries.enumerated() {
            let key = entry.speaker ?? ""
            if let latest = speakerLatest[key], latest > entry.firstSeen {
                toFinalizeOld.append(i)
            }
        }
        for i in toFinalizeOld.reversed() {
            let entry = openEntries.remove(at: i)
            commitEntry(entry, endTs: now)
        }
    }

    private func commitEntry(_ entry: OpenEntry, endTs: Date) {
        guard !entry.text.trimmingCharacters(in: .whitespaces).isEmpty else { return }

        // Dedup against last 5 finalized: skip if text is substring of existing or vice versa
        let text = entry.text
        for recent in finalized.suffix(5) {
            guard recent.speaker == entry.speaker else { continue }
            if recent.text.contains(text) || text.contains(recent.text) {
                // Keep longer version — if new is longer, update last finalized
                if text.count > recent.text.count,
                   let last = finalized.indices.last(where: { finalized[$0].speaker == entry.speaker }) {
                    finalized[last] = FinalizedEntry(speaker: entry.speaker, text: text,
                                                     startTs: recent.startTs, endTs: endTs)
                    // Re-emit update — in production would need rowid update; for now skip
                }
                return
            }
        }

        let line = FinalizedEntry(speaker: entry.speaker, text: text,
                                  startTs: entry.firstSeen, endTs: endTs)
        finalized.append(line)
        // Keep only last 50 for dedup
        if finalized.count > 50 { finalized.removeFirst() }

        onLine?(MeetingLine(meetingId: meetingId, startTs: line.startTs, endTs: line.endTs,
                            speaker: line.speaker, text: line.text))
    }

    private func flushAllOpen() {
        let now = Date()
        for entry in openEntries {
            commitEntry(entry, endTs: now)
        }
        openEntries.removeAll()
    }

    // MARK: - Matching

    private func bestMatch(for speaker: String?, text: String, in entries: [OpenEntry]) -> Int? {
        var bestIdx: Int? = nil
        var bestScore = 0.0

        for (i, entry) in entries.enumerated() {
            guard entry.speaker == speaker else { continue }
            let score = matchScore(old: entry.text, new: text)
            if score > bestScore && score >= 0.6 {
                bestScore = score
                bestIdx = i
            }
        }
        return bestIdx
    }

    // Score: 1.0 if new starts with old (ignoring last 3 words), else word-overlap ratio
    private func matchScore(old: String, new: String) -> Double {
        let oldWords = old.split(separator: " ").map(String.init)
        let newWords = new.split(separator: " ").map(String.init)

        // New starts with old minus last 3 words
        let trimCount = min(3, oldWords.count)
        let trimmedOld = oldWords.dropLast(trimCount)
        if !trimmedOld.isEmpty && newWords.starts(with: trimmedOld) {
            return 1.0
        }

        // Word overlap
        let oldSet = Set(oldWords)
        let newSet = Set(newWords)
        let common = oldSet.intersection(newSet).count
        let total = max(oldSet.union(newSet).count, 1)
        return Double(common) / Double(total)
    }

    // MARK: - Locator (from teams_captions.json path)

    private func findCaptionContainer(in app: AXUIElement) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else { return nil }

        // Try each window — meeting window may not be index 0
        for win in windows {
            // Try both WebArea paths — [0,1,0,0,0,0] confirmed from ax-dump
            for waPath in [[0,1,0,0,0,0], [0,0,1,0,0,0]] {
                if let webArea = navigateTo(win, path: waPath),
                   strAttr(webArea, kAXRoleAttribute as String) == "AXWebArea" {
                    // Caption container: WebArea → [0,0,0,4,0,0,0,2,0,0,0]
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

    private func child(_ el: AXUIElement, at index: Int, role: String? = nil) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement], index < children.count else { return nil }
        let c = children[index]
        if let role = role {
            let r = strAttr(c, kAXRoleAttribute as String)
            guard r == role else { return nil }
        }
        return c
    }

    private func child(_ el: AXUIElement, role: String, at index: Int) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement] else { return nil }
        let matching = children.filter { strAttr($0, kAXRoleAttribute as String) == role }
        guard index < matching.count else { return nil }
        return matching[index]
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
