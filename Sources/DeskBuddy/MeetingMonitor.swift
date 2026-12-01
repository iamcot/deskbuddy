import AppKit
import ApplicationServices

// MARK: - MeetingMonitor
// Poll 5s: Teams running + caption container visible → prompt user to record.

@MainActor
final class MeetingMonitor {
    var showPrompt: ((_ meetingTitle: String, _ start: @escaping () -> Void, _ skip: @escaping () -> Void) -> Void)?
    var showBubble: ((String) -> Void)?
    var onRecordingStarted: ((_ meetingId: Int64, _ title: String) -> Void)?
    var onRecordingEnded: ((_ meetingId: Int64) -> Void)?

    private var pollTimer: Timer?
    private var captionReader: CaptionReader?
    private var activeMeetingId: Int64?
    private var promptedMeetingKey: String?
    private var noCapsBubbleShown = false
    private var captionGoneCount = 0
    private let bundleId = "com.microsoft.teams2"

    func start() {
        MeetingStore.shared.reopenStaleRecordings()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func stop() {
        pollTimer?.invalidate()
        captionReader?.stop()
    }

    func forceStop() {
        guard let mid = activeMeetingId else { return }
        let stack = Thread.callStackSymbols.prefix(4).joined(separator: "|")
        captionReader?.logToFile("forceStop from: \(stack)")
        captionReader?.stop()
        captionReader = nil
        MeetingStore.shared.endMeeting(mid, at: Date())
        onRecordingEnded?(mid)
        activeMeetingId = nil
        promptedMeetingKey = nil  // allow re-prompt if caption comes back
    }

    func forceStartDebug() {
        guard activeMeetingId == nil else { forceStop(); return }
        startRecording(title: "Debug Test Meeting")
    }

    func debugDetect(completion: @escaping (String) -> Void) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }) else {
            completion("Teams not running"); return
        }
        let pid = app.processIdentifier
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(appEl, 1.0)

        var winRef: CFTypeRef?
        let winResult = AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winRef)
        let windows = winRef as? [AXUIElement] ?? []

        var msg = "ts=\(Date()) pid=\(pid) wins=\(windows.count) wr=\(winResult.rawValue)\n"

        for (wi, win) in windows.enumerated() {
            let title = { var r: CFTypeRef?; AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &r); return r as? String ?? "" }()
            msg += "win[\(wi)] '\(title)'\n"
            for waPath in [[0,1,0,0,0,0], [0,0,1,0,0,0]] {
                if let wa = axNavEl(win, waPath),
                   axStrAttr(wa, kAXRoleAttribute as String) == "AXWebArea" {
                    msg += "  WebArea at \(waPath)\n"
                    for capPath in [[0,0,0,0,4,0,0,0,2],[0,0,0,4,0,0,0,2],[0,0,0,4,0,0,0,2,0,0,0]] {
                        if let cont = axNavEl(wa, capPath) {
                            var cr: CFTypeRef?; AXUIElementCopyAttributeValue(cont, kAXChildrenAttribute as CFString, &cr)
                            let cnt = (cr as? [AXUIElement])?.count ?? 0
                            msg += "  capPath\(capPath) children=\(cnt)\n"
                            if cnt > 0 { break }
                        } else {
                            // Find where it fails
                            var cur = wa
                            for (si, idx) in capPath.enumerated() {
                                var ref: CFTypeRef?
                                guard AXUIElementCopyAttributeValue(cur, kAXChildrenAttribute as CFString, &ref) == .success,
                                      let ch = ref as? [AXUIElement] else {
                                    msg += "  step\(si) can't get children\n"; break
                                }
                                if idx >= ch.count {
                                    msg += "  step\(si) idx=\(idx) OOB count=\(ch.count)\n"; break
                                }
                                cur = ch[idx]
                            }
                            break
                        }
                    }
                }
            }
        }
        completion(msg)
    }

    // MARK: - Poll

    private func poll() {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }) else {
            // Teams not running
            if captionReader != nil { forceStop() }
            return
        }

        let pid = app.processIdentifier
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(appEl, 0.5)

        // Check if meeting window still exists
        var winRef: CFTypeRef?
        let winCount = AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winRef) == .success
            ? (winRef as? [AXUIElement])?.count ?? 0 : 0
        let meetingWindowGone = captionReader != nil && winCount <= 1

        let captionVisible = !meetingWindowGone && isCaptionContainerVisible(appEl)

        if meetingWindowGone {
            // Meeting window closed → stop immediately
            forceStop()
            return
        }

        if captionVisible {
            noCapsBubbleShown = false
            captionGoneCount = 0
            if captionReader == nil {
                // Not recording yet — prompt
                let title = detectMeetingTitle(appEl) ?? "Teams Meeting"
                let key = title + "_" + dayString(Date())
                guard promptedMeetingKey != key else { return }
                promptedMeetingKey = key
                DispatchQueue.main.async {
                    self.showPrompt?(title, {
                        self.startRecording(title: title)
                    }, {
                        // skip — do nothing
                    })
                }
            }
        } else {
            if captionReader != nil {
                // Đang ghi nhưng caption biến mất — đếm, stop sau 60s
                captionGoneCount += 1
                if captionGoneCount >= 12 { // 12 * 5s = 60s
                    forceStop()
                }
            } else {
                // Teams running but no captions
                let inMeeting = isInMeeting(appEl)
                if inMeeting && !noCapsBubbleShown {
                    noCapsBubbleShown = true
                    DispatchQueue.main.async {
                        self.showBubble?("Bật live captions trong Teams để mình ghi lại nhé")
                    }
                }
            }
        }
    }

    // MARK: - Recording

    private func startRecording(title: String) {
        captionGoneCount = 0
        // Get caption container from current app element
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }) else { return }
        let pid = app.processIdentifier
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, true as CFTypeRef)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
        AXUIElementSetMessagingTimeout(appEl, 1.0)
        let container = findCaptionContainer(appEl)

        let mid = MeetingStore.shared.createMeeting(title: title, startedAt: Date(), calendarEventId: nil)
        guard mid > 0 else { return }
        activeMeetingId = mid

        let reader = CaptionReader(meetingId: mid, bundleId: bundleId)
        reader.initialContainer = container
        reader.onInsert = { line in
            MeetingStore.shared.insertLineReturningId(line)
        }
        reader.onUpdate = { rowId, text, endTs in
            MeetingStore.shared.updateLine(rowId: rowId, text: text, endTs: endTs)
        }
        reader.onStopped = { [weak self] in
            Task { @MainActor in
                guard let self, let mid = self.activeMeetingId else { return }
                MeetingStore.shared.endMeeting(mid, at: Date())
                self.onRecordingEnded?(mid)
                self.captionReader = nil
                self.activeMeetingId = nil
            }
        }
        reader.start()
        captionReader = reader
        onRecordingStarted?(mid, title)
    }

    // MARK: - AX Helpers

    private func isCaptionContainerVisible(_ app: AXUIElement) -> Bool {
        // Navigate to WebArea using confirmed path from ax-dump
        guard let webArea = teamsWebAreaFromApp(app) else { return false }

        // Caption container path from teams_captions.json:
        // WebArea → [0,0,0,4,0,0,0,2,0,0,0]
        // Try multiple paths since structure can vary
        for path in [[0,0,0,4,0,0,0,2,0,0,0], [0,0,0,0,4,0,0,0,2,0,0,0]] {
            if let el = axNavEl(webArea, path) {
                var childrenRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                      let rows = childrenRef as? [AXUIElement], !rows.isEmpty else { continue }
                return true  // container exists with rows = captions visible
            }
        }
        return false
    }

    private func findCaptionContainer(_ app: AXUIElement) -> AXUIElement? {
        guard let webArea = teamsWebAreaFromApp(app) else { return nil }
        for path in [[0,0,0,4,0,0,0,2,0,0,0], [0,0,0,0,4,0,0,0,2,0,0,0]] {
            if let el = axNavEl(webArea, path) {
                var cr: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &cr) == .success,
                   let rows = cr as? [AXUIElement], !rows.isEmpty { return el }
            }
        }
        return nil
    }

    private func teamsWebAreaFromApp(_ app: AXUIElement) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else { return nil }
        // Try known paths — [0,1,0,0,0,0] confirmed from ax-dump
        for win in windows {
            for path in [[0,1,0,0,0,0], [0,0,1,0,0,0], [0,0,0,0,0,0]] {
                if let wa = axNavEl(win, path),
                   axStrAttr(wa, kAXRoleAttribute as String) == "AXWebArea" {
                    return wa
                }
            }
        }
        return nil
    }

    private func axNavEl(_ el: AXUIElement, _ path: [Int]) -> AXUIElement? {
        var cur = el
        for idx in path {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(cur, kAXChildrenAttribute as CFString, &ref) == .success,
                  let children = ref as? [AXUIElement], idx < children.count else { return nil }
            cur = children[idx]
        }
        return cur
    }

    private func axStrAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
              let v = ref, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
        return v as? String
    }

    private func isInMeeting(_ app: AXUIElement) -> Bool {
        // Heuristic: Teams window exists and title/desc mentions "meeting"
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return false }
        return windows.count > 1 // meeting window opens separately
    }

    private func detectMeetingTitle(_ app: AXUIElement) -> String? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return nil }
        // Find meeting window: has caption container (already detected) or title is not Chat|
        for win in windows {
            var titleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                  let title = titleRef as? String, !title.isEmpty else { continue }
            // Skip chat window
            if title.hasPrefix("Chat |") || title.hasPrefix("Calendar") { continue }
            return title
        }
        return nil
    }

    private func axChild(_ el: AXUIElement, at index: Int) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement], index < children.count else { return nil }
        return children[index]
    }

    private func axChildRole(_ el: AXUIElement, role: String, at index: Int) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement] else { return nil }
        let matching = children.filter {
            var r: CFTypeRef?
            return AXUIElementCopyAttributeValue($0, kAXRoleAttribute as CFString, &r) == .success
                && (r as? String) == role
        }
        guard index < matching.count else { return nil }
        return matching[index]
    }

    private func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
}
