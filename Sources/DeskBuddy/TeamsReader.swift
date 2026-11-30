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
