import AppKit
import ApplicationServices

// MARK: - CaptionReader
// Đọc live captions từ Teams qua Accessibility API.
// AXObserver + 500ms poll → snapshot [(speaker, text)] → dedup/chốt (B.3) → ghi DB.

final class CaptionReader: @unchecked Sendable {
    var onLine: ((MeetingLine) -> Void)?
    var onStopped: (@Sendable () -> Void)?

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

    func start() {
        queue.async { self.setup() }
    }

    func stop() {
        queue.async { self.teardown() }
    }

    // MARK: - Setup

    private func setup() {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }) else {
            onStopped?()
            return
        }
        let pid = app.processIdentifier
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(el, 0.5)
        appElement = el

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
        pollTimer?.cancel()
        pollTimer = nil
        if let obs = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        axObserver = nil
        flushAllOpen()
        DispatchQueue.main.async { [weak self] in self?.onStopped?() }
    }

    // MARK: - Snapshot

    private func takeSnapshot() {
        guard let app = appElement else { return }

        // Re-find container if nil or invalid
        if containerElement == nil {
            containerElement = findCaptionContainer(in: app)
        }

        guard let container = containerElement else {
            containerMissingCount += 1
            if containerMissingCount >= 120 { // 60s
                teardown()
            }
            return
        }
        containerMissingCount = 0

        // Read caption rows
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let rows = childrenRef as? [AXUIElement] else {
            containerElement = nil
            return
        }

        var snapshot: [(speaker: String?, text: String)] = []
        var lastSpeaker: String? = nil

        for row in rows {
            var rowChildrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(row, kAXChildrenAttribute as CFString, &rowChildrenRef) == .success,
                  let children = rowChildrenRef as? [AXUIElement], children.count >= 2 else { continue }
            let speaker = strAttr(children[0], kAXValueAttribute as String)?.nilIfEmpty ?? lastSpeaker
            let text    = strAttr(children[1], kAXValueAttribute as String) ?? ""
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
        // Path derived from teams_captions.json:
        // AXWindow[0] > AXGroup[0] > AXGroup[1] > AXGroup[0] > AXGroup[0] >
        // AXScrollArea[0] > AXWebArea[0] > AXGroup[0] > AXGroup[0] > AXGroup[0] >
        // AXGroup[4] > AXGroup[0] > AXGroup[0] > AXGroup[0] > AXGroup[2] >
        // AXGroup[0] > AXGroup[0] > AXGroup[0]
        // Then children of that group are caption rows.
        let steps: [(String, Int)] = [
            (kAXWindowsAttribute as String, 0),
        ]
        // Navigate via children step by step
        var el: AXUIElement = app

        // Get windows first
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else { return nil }
        el = windows[0]  // AXWindow[0]

        let childPath = [0, 1, 0, 0]  // AXGroup[0] > AXGroup[1] > AXGroup[0] > AXGroup[0]
        for idx in childPath {
            guard let next = child(el, at: idx) else { return nil }
            el = next
        }
        // AXScrollArea[0]
        guard let scrollArea = child(el, role: "AXScrollArea", at: 0) else { return nil }
        el = scrollArea
        // AXWebArea[0]
        guard let webArea = child(el, role: "AXWebArea", at: 0) else { return nil }
        el = webArea

        // From WebArea: [0][0][0][4][0][0][0][2][0][0][0]
        let deepPath = [0, 0, 0, 4, 0, 0, 0, 2, 0, 0, 0]
        for idx in deepPath {
            guard let next = child(el, at: idx) else { return nil }
            el = next
        }

        // Verify: children should be caption rows (AXGroup with 2 AXStaticText children)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let rows = childrenRef as? [AXUIElement], !rows.isEmpty else { return nil }

        // Check first row looks like a caption row
        if let firstRow = rows.first {
            var firstChildren: CFTypeRef?
            if AXUIElementCopyAttributeValue(firstRow, kAXChildrenAttribute as CFString, &firstChildren) == .success,
               let fc = firstChildren as? [AXUIElement], fc.count >= 2 {
                return el
            }
        }
        return nil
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
