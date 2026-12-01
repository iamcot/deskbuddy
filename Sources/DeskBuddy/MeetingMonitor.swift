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
    private var promptedMeetingKey: String?   // title+startDate to avoid re-prompting
    private var noCapsBubbleShown = false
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
        captionReader?.stop()
        captionReader = nil
        MeetingStore.shared.endMeeting(mid, at: Date())
        onRecordingEnded?(mid)
        activeMeetingId = nil
    }

    func forceStartDebug() {
        guard activeMeetingId == nil else { forceStop(); return }
        startRecording(title: "Debug Test Meeting")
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
        AXUIElementSetMessagingTimeout(appEl, 0.5)

        let captionVisible = isCaptionContainerVisible(appEl)

        if captionVisible {
            noCapsBubbleShown = false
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
            if captionReader == nil {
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
        let mid = MeetingStore.shared.createMeeting(title: title, startedAt: Date(),
                                                     calendarEventId: nil)
        guard mid > 0 else { return }
        activeMeetingId = mid

        let reader = CaptionReader(meetingId: mid, bundleId: bundleId)
        reader.onLine = { line in
            MeetingStore.shared.insertLine(line)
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
        for path in [[0,0,0,4,0,0,0,2,0,0,0], [0,0,0,4,0,0,0,2,0,0],
                     [0,0,0,4,0,0,0,2,0], [0,0,0,4,0,0,0,2]] {
            if let el = axNavEl(webArea, path) {
                var childrenRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                      let rows = childrenRef as? [AXUIElement], !rows.isEmpty else { continue }
                if let first = rows.first {
                    var fc: CFTypeRef?
                    if AXUIElementCopyAttributeValue(first, kAXChildrenAttribute as CFString, &fc) == .success,
                       let children = fc as? [AXUIElement], children.count >= 2 { return true }
                }
            }
        }
        return false
    }

    private func teamsWebAreaFromApp(_ app: AXUIElement) -> AXUIElement? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else { return nil }
        // Try known paths to WebArea from window
        for win in windows {
            for path in [[0,0,1,0,0,0], [0,1,0,0,0,0], [0,0,0,0,0,0]] {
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
        // Try to read window title of meeting window (second window)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], windows.count > 1 else { return nil }
        var titleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(windows[1], kAXTitleAttribute as CFString, &titleRef) == .success,
           let title = titleRef as? String, !title.isEmpty { return title }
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
