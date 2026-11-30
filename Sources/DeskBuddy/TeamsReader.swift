import AppKit
import ApplicationServices

// Shared AX navigation helpers (dùng trong DeskBuddy app, có AX permission)

func teamsReadChatAX(date: String?) throws -> [String: Any] {
    let apps = NSWorkspace.shared.runningApplications
    guard let app = apps.first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
                 ?? apps.first(where: { $0.localizedName?.lowercased().contains("teams") == true })
    else {
        throw NSError(domain: "vn.deskbuddy", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Teams is not running"])
    }
    let pid = app.processIdentifier
    let appEl = AXUIElementCreateApplication(pid)
    AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(appEl, 2.0)
    Thread.sleep(forTimeInterval: 1.0)

    // Debug: check AX permission
    let trusted = AXIsProcessTrustedWithOptions(nil)
    NSLog("[TeamsReader] AXTrusted=\(trusted) pid=\(pid)")

    // AXWindow[0] → [0,1,0,0,0,0] → WebArea
    // Try kAXWindowsAttribute first, then kAXFocusedWindowAttribute
    var windowsRef: CFTypeRef?
    var windows: [AXUIElement] = []
    if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
       let wins = windowsRef as? [AXUIElement], !wins.isEmpty {
        windows = wins
    } else {
        // Fallback: focused window
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let win = focusedRef {
            windows = [win as! AXUIElement]
        }
    }
    guard !windows.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Teams window not found"])
    }

    // Find main window (most children)
    let win = windows.max(by: { axChildCount($0) < axChildCount($1) }) ?? windows[0]

    guard let webArea = axNavEl(win, [0,1,0,0,0,0]) else {
        throw NSError(domain: "vn.deskbuddy", code: 3,
                      userInfo: [NSLocalizedDescriptionKey: "Teams WebArea not found"])
    }

    guard let msgContainer = axNavEl(webArea, [0,0,0,6,0,0,0,0,0,0,0,2]) else {
        throw NSError(domain: "vn.deskbuddy", code: 4,
                      userInfo: [NSLocalizedDescriptionKey: "Chat messages not found — open a chat in Teams first"])
    }

    let children = axChildrenEl(msgContainer)
    guard !children.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 5,
                      userInfo: [NSLocalizedDescriptionKey: "No messages visible"])
    }

    var messages: [[String: String]] = []
    var currentDateHeader = ""
    var inTargetSection = true

    for group in children {
        let role    = axStrEl(group, kAXRoleAttribute as String) ?? ""
        let desc    = axStrEl(group, kAXDescriptionAttribute as String) ?? ""
        let subrole = axStrEl(group, kAXSubroleAttribute as String) ?? ""

        if role == "AXHeading" && subrole != "AXApplicationGroup" {
            currentDateHeader = desc
            if let d = date, !d.isEmpty {
                inTargetSection = d.lowercased() == "today"
                    ? currentDateHeader.lowercased() == "today"
                    : currentDateHeader.lowercased().contains(d.lowercased())
            }
            continue
        }
        guard inTargetSection, subrole == "AXApplicationGroup", !desc.isEmpty else { continue }

        // Find sender name via AXStaticText child
        var sender = ""
        func findSender(_ el: AXUIElement) {
            for child in axChildrenEl(el) {
                let r = axStrEl(child, kAXRoleAttribute as String) ?? ""
                let v = axStrEl(child, kAXValueAttribute as String) ?? ""
                if r == "AXStaticText", !v.isEmpty { sender = v; return }
                findSender(child)
                if !sender.isEmpty { return }
            }
        }
        findSender(group)

        // Find timestamp
        var timestamp = ""
        func findTime(_ el: AXUIElement) {
            for child in axChildrenEl(el) {
                if axStrEl(child, kAXSubroleAttribute as String) == "AXTimeGroup" {
                    timestamp = axStrEl(child, kAXDescriptionAttribute as String) ?? ""
                    return
                }
                findTime(child)
                if !timestamp.isEmpty { return }
            }
        }
        findTime(group)

        // Parse message text from desc: strip sender + timestamp patterns
        var text = desc
        if !sender.isEmpty, text.hasPrefix(sender) {
            text = String(text.dropFirst(sender.count)).trimmingCharacters(in: .whitespaces)
        }
        // Strip "Guest" badge
        if text.hasPrefix("Guest ") { text = String(text.dropFirst(6)) }
        // Strip timestamp at end: "Today at HH:mm." or "DD Month YYYY HH:mm."
        for pattern in [" Today at \\d{1,2}:\\d{2}\\. ?.*$", " \\d{1,2} \\w+ \\d{4} \\d{2}:\\d{2}\\. ?.*$"] {
            if let range = text.range(of: pattern, options: .regularExpression) {
                text = String(text[..<range.lowerBound])
            }
        }
        // Strip reactions: "N Word reactions."
        text = text.replacingOccurrences(of: "\\d+ \\w+ reactions?\\.", with: "",
                                         options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !sender.isEmpty, !text.isEmpty else { continue }

        messages.append([
            "sender": sender,
            "text": text,
            "timestamp": timestamp,
            "date": currentDateHeader,
        ])
    }

    // Chat title from heading
    var chatTitle = ""
    if let h = axNavEl(webArea, [0,0,0,6,0,0,0,1,0,0,0]) {
        for child in axChildrenEl(h) {
            if axStrEl(child, kAXRoleAttribute as String) == "AXHeading" {
                chatTitle = axStrEl(child, kAXDescriptionAttribute as String) ?? ""
                break
            }
        }
    }

    return ["chat": chatTitle, "message_count": messages.count, "messages": messages]
}

// MARK: - AX helpers (DeskBuddy app)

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

private func axChildrenEl(_ el: AXUIElement) -> [AXUIElement] {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
          let ch = ref as? [AXUIElement] else { return [] }
    return ch
}

private func axStrEl(_ el: AXUIElement, _ attr: String) -> String? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
          let v = ref, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
    return v as? String
}

private func axChildCount(_ el: AXUIElement) -> Int {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
          let ch = ref as? [AXUIElement] else { return 0 }
    return ch.count
}

private func findWebArea(_ el: AXUIElement, maxDepth: Int) -> AXUIElement? {
    guard maxDepth > 0 else { return nil }
    if axStrEl(el, kAXRoleAttribute as String) == "AXWebArea" { return el }
    for child in axChildrenEl(el) {
        if let found = findWebArea(child, maxDepth: maxDepth - 1) { return found }
    }
    return nil
}

// MARK: - Shared Teams app element

private func teamsAppEl() throws -> AXUIElement {
    let apps = NSWorkspace.shared.runningApplications
    guard let app = apps.first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
                 ?? apps.first(where: { $0.localizedName?.lowercased().contains("teams") == true })
    else {
        throw NSError(domain: "vn.deskbuddy", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Teams is not running"])
    }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(el, 2.0)
    return el
}

private func teamsMainWindow() throws -> AXUIElement {
    let app = try teamsAppEl()
    Thread.sleep(forTimeInterval: 0.3)
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
          let wins = ref as? [AXUIElement], !wins.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Teams window not found"])
    }
    // Window[0] = AXGroup (main), Window[1,2,3] = buttons — pick the AXGroup
    return wins.first(where: { axStrEl($0, kAXRoleAttribute as String) == "AXWindow" }) ?? wins[0]
}

private func teamsWebAreaEl() throws -> AXUIElement {
    let win = try teamsMainWindow()
    // Fixed path from ax-dump: Window → [0] AXGroup → [0] AXGroup → [0] AXGroup → [0] AXGroup → [0] AXScrollArea → [0] AXWebArea
    // Try several known paths
    let paths: [[Int]] = [
        [0,0,0,0,0,0],  // most likely based on ax-dump
        [0,0,0,0,0],
        [0,0,0,0],
        [0,0,0],
        [0,0],
    ]
    for path in paths {
        if let node = axNavEl(win, path),
           axStrEl(node, kAXRoleAttribute as String) == "AXWebArea" {
            return node
        }
    }
    // Last resort: check direct children roles to find ScrollArea → WebArea
    var cur = win
    for _ in 0..<8 {
        let children = axChildrenEl(cur)
        // Find ScrollArea or WebArea
        if let wa = children.first(where: { axStrEl($0, kAXRoleAttribute as String) == "AXWebArea" }) {
            return wa
        }
        if let sa = children.first(where: { axStrEl($0, kAXRoleAttribute as String) == "AXScrollArea" }) {
            let saChildren = axChildrenEl(sa)
            if let wa = saChildren.first(where: { axStrEl($0, kAXRoleAttribute as String) == "AXWebArea" }) {
                return wa
            }
        }
        // Go deeper via first AXGroup child
        guard let next = children.first(where: { axStrEl($0, kAXRoleAttribute as String) == "AXGroup" }) else { break }
        cur = next
    }
    throw NSError(domain: "vn.deskbuddy", code: 3,
                  userInfo: [NSLocalizedDescriptionKey: "Teams WebArea not found"])
}

// MARK: - list chats

func teamsListChatsAX(filter: String?, limit: Int?) throws -> [[String: Any]] {
    let webArea = try teamsWebAreaEl()

    // Find AXOutline containing chat rows via BFS
    func findOutline(_ el: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth > 0 else { return nil }
        if axStrEl(el, kAXRoleAttribute as String) == "AXOutline" {
            // Verify it has AXOutlineRow children
            let rows = axChildrenEl(el).filter { axStrEl($0, kAXSubroleAttribute as String) == "AXOutlineRow" }
            if !rows.isEmpty { return el }
        }
        for child in axChildrenEl(el) {
            if let found = findOutline(child, depth: depth - 1) { return found }
        }
        return nil
    }
    guard let outline = findOutline(webArea, depth: 15) else {
        throw NSError(domain: "vn.deskbuddy", code: 4,
                      userInfo: [NSLocalizedDescriptionKey: "Teams chat outline not found"])
    }

    let rows = axChildrenEl(outline).filter {
        axStrEl($0, kAXSubroleAttribute as String) == "AXOutlineRow"
    }

    let knownFlags = ["Muted", "Has pinned messages", "Unread message", "Everyone at mention",
                      "In a meeting", "Meeting in progress"]
    let presenceWords = ["Away", "Available", "Offline", "In a meeting", "Busy", "Do not disturb"]
    let typePrefix = ["Meeting chat", "Group chat", "Chat"]
    let timeRegex = try? NSRegularExpression(pattern: " (\\d{1,2}[:/]\\d{2})$")

    var results: [[String: Any]] = []
    for row in rows {
        guard let desc = axStrEl(row, kAXDescriptionAttribute as String), !desc.isEmpty,
              desc != "See more" else { continue }
        var chatType = "unknown"
        var rest = desc
        for t in typePrefix {
            if rest.hasPrefix(t + " ") { chatType = t; rest = String(rest.dropFirst(t.count + 1)); break }
        }
        if chatType == "unknown" { continue }
        if let f = filter, chatType != f { continue }

        var time = ""
        if let m = timeRegex?.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let r = Range(m.range(at: 1), in: rest) {
            time = String(rest[r])
            rest = String(rest[..<rest.index(rest.startIndex, offsetBy: m.range.location)])
        }
        var flags: [String] = []
        var presence: String? = nil
        for flag in knownFlags { if rest.contains(" " + flag) { flags.append(flag); rest = rest.replacingOccurrences(of: " " + flag, with: "") } }
        for p in presenceWords { if rest.hasSuffix(" " + p) { presence = p; rest = String(rest.dropLast(p.count + 1)); break } }
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { continue }

        var obj: [String: Any] = ["type": chatType, "title": title, "last_message_time": time]
        if !flags.isEmpty { obj["flags"] = flags }
        if let p = presence { obj["presence"] = p }
        results.append(obj)
        if let lim = limit, results.count >= lim { break }
    }
    return results
}

// MARK: - list calendar

func teamsListCalendarAX(date: String?) throws -> [[String: Any]] {
    let webArea = try teamsWebAreaEl()

    guard let calGroup = axNavEl(webArea, [0,0,0,5,0,1,0]),
          let innerWeb = axChildrenEl(calGroup).first(where: {
              axStrEl($0, kAXRoleAttribute as String) == "AXWebArea"
          })
    else {
        throw NSError(domain: "vn.deskbuddy", code: 5,
                      userInfo: [NSLocalizedDescriptionKey: "Calendar panel not found — open Calendar tab in Teams"])
    }

    var buttons: [AXUIElement] = []
    func collectButtons(_ el: AXUIElement, depth: Int) {
        guard depth > 0 else { return }
        if axStrEl(el, kAXRoleAttribute as String) == "AXButton",
           let d = axStrEl(el, kAXDescriptionAttribute as String),
           d.contains(" to "), d.contains(", ") { buttons.append(el) }
        for child in axChildrenEl(el) { collectButtons(child, depth: depth - 1) }
    }
    collectButtons(innerWeb, depth: 20)

    var results: [[String: Any]] = []
    for btn in buttons {
        guard let desc = axStrEl(btn, kAXDescriptionAttribute as String) else { continue }
        let parts = desc.components(separatedBy: ", ")
        guard parts.count >= 5, let timePart = parts.first(where: { $0.contains(" to ") }) else { continue }
        let timeParts = timePart.components(separatedBy: " to ")
        let startTime = timeParts[0]
        let endTime = timeParts.count > 1 ? timeParts[1] : ""
        let timeIdx = parts.firstIndex(where: { $0.contains(" to ") }) ?? 1
        let title = parts[..<timeIdx].joined(separator: ", ")
        let afterTime = Array(parts[(timeIdx+1)...])
        var dateStr = afterTime.count > 2 ? "\(afterTime[1]) \(afterTime[2])" : ""
        if let fd = date, !dateStr.isEmpty, !dateStr.contains(fd.suffix(4)) { continue }
        var organizer = ""; var status = ""; var flags: [String] = []
        for part in afterTime.dropFirst(3) {
            if part.hasPrefix("By ") { organizer = String(part.dropFirst(3)) }
            else if ["Tentative","Accepted","Declined","None"].contains(part) { status = part }
            else if !part.isEmpty { flags.append(part) }
        }
        var obj: [String: Any] = ["title": title, "start": startTime, "end": endTime, "date": dateStr]
        if !organizer.isEmpty { obj["organizer"] = organizer }
        if !status.isEmpty { obj["status"] = status }
        if !flags.isEmpty { obj["flags"] = flags }
        results.append(obj)
    }
    return results
}
