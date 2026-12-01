import AppKit
import ApplicationServices

// MARK: - AX helpers

func axNavEl(_ el: AXUIElement, _ path: [Int]) -> AXUIElement? {
    var cur = el
    for idx in path {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(cur, kAXChildrenAttribute as CFString, &ref) == .success,
              let children = ref as? [AXUIElement], idx < children.count else { return nil }
        cur = children[idx]
    }
    return cur
}

func axChildrenEl(_ el: AXUIElement) -> [AXUIElement] {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
          let ch = ref as? [AXUIElement] else { return [] }
    return ch
}

func axStrEl(_ el: AXUIElement, _ attr: String) -> String? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success,
          let v = ref, CFGetTypeID(v) == CFStringGetTypeID() else { return nil }
    return v as? String
}

func axChildCount(_ el: AXUIElement) -> Int {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
          let ch = ref as? [AXUIElement] else { return 0 }
    return ch.count
}

// Fetch role+subrole+children+identifier in one IPC call
private func axMultiAttr(_ el: AXUIElement) -> (role: String, subrole: String, children: [AXUIElement], identifier: String) {
    let role       = axStrEl(el, kAXRoleAttribute as String) ?? ""
    let subrole    = axStrEl(el, kAXSubroleAttribute as String) ?? ""
    let children   = axChildrenEl(el)
    let identifier = axStrEl(el, "AXIdentifier") ?? ""
    return (role, subrole, children, identifier)
}

// MARK: - Teams app element

func teamsAppElement() throws -> AXUIElement {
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
    AXUIElementSetMessagingTimeout(el, 1.0)
    Thread.sleep(forTimeInterval: 1.5)  // allow Teams to populate AX tree
    return el
}

// MARK: - Window selection

func teamsMainWindowEl() throws -> AXUIElement {
    let app = try teamsAppElement()

    // Prefer kAXMainWindowAttribute
    var mainRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &mainRef) == .success,
       let win = mainRef,
       CFGetTypeID(win) == AXUIElementGetTypeID(),
       axStrEl(win as! AXUIElement, kAXRoleAttribute as String) == "AXWindow" {
        return win as! AXUIElement
    }

    // Fall back to windows list — skip toasts/dialogs/small windows
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
          let wins = ref as? [AXUIElement], !wins.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Teams window not found"])
    }

    let skipSubroles: Set<String> = ["AXSystemDialog", "AXFloatingWindow", "AXSystemFloatingWindow"]
    let candidates = wins.filter { win in
        let sub = axStrEl(win, kAXSubroleAttribute as String) ?? ""
        if skipSubroles.contains(sub) { return false }
        var frameRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, "AXFrame" as CFString, &frameRef) == .success,
           let fr = frameRef {
            var rect = CGRect.zero
            AXValueGetValue(fr as! AXValue, .cgRect, &rect)
            if rect.width < 200 { return false }
        }
        return true
    }
    guard let win = candidates.first else {
        throw NSError(domain: "vn.deskbuddy", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Teams main window not found"])
    }
    return win
}

// MARK: - WebArea cache

private struct CachedWebArea {
    let element: AXUIElement
    let windowPID: pid_t
}
nonisolated(unsafe) private var webAreaCache: CachedWebArea?

func teamsWebAreaEl() throws -> AXUIElement {
    webAreaCache = nil  // always fresh for channel support

    let win = try teamsMainWindowEl()
    let winTitle = axStrEl(win, kAXTitleAttribute as String) ?? "?"

    // Try known fixed paths — [0,0,1,0,0,0] confirmed from ax-dump for both chat and channel
    for path in [[0,0,1,0,0,0], [0,1,0,0,0,0], [0,0,0,0,0,0]] {
        if let wa = axNavEl(win, path),
           axStrEl(wa, kAXRoleAttribute as String) == "AXWebArea" {
            return wa
        }
    }

    // BFS fallback
    let deadline = Date().addingTimeInterval(2.0)
    var nodeCount = 0
    struct BFSItem { let el: AXUIElement; let depth: Int }
    var queue: [BFSItem] = [BFSItem(el: win, depth: 0)]
    var idx = 0
    while idx < queue.count, Date() < deadline, nodeCount < 50 {
        let item = queue[idx]; idx += 1; nodeCount += 1
        let role = axStrEl(item.el, kAXRoleAttribute as String) ?? ""
        if role == "AXWebArea" { return item.el }
        guard item.depth < 8, role != "AXMenuBar", role != "AXToolbar" else { continue }
        for child in axChildrenEl(item.el) {
            queue.append(BFSItem(el: child, depth: item.depth + 1))
        }
    }

    throw NSError(domain: "vn.deskbuddy", code: 3,
                  userInfo: [NSLocalizedDescriptionKey: "Teams WebArea not found (win='\(winTitle)')"])
}

// MARK: - read chat

func teamsReadChatAX(date: String?) throws -> [String: Any] {
    webAreaCache = nil
    let webArea = try teamsWebAreaEl()

    // Debug: log WebArea child count
    let webAreaChildren = axChildrenEl(webArea).count
    if date == "debug" {
        // Step through path [0,0,0,0,6,...] manually to find where it fails
        var cur = webArea
        var pathLog = "wa(\(webAreaChildren))"
        var lastNode: AXUIElement = webArea
        for (i, idx) in [0,0,0,0,6,0,0,0,0,0,0,0].enumerated() {
            let children = axChildrenEl(cur)
            if idx >= children.count {
                pathLog += " →step\(i)=FAIL(count=\(children.count))"
                break
            }
            cur = children[idx]
            lastNode = cur
            let role = axStrEl(cur, kAXRoleAttribute as String) ?? "?"
            let cnt = axChildrenEl(cur).count
            pathLog += " →[\(idx)]\(role)(\(cnt))"
        }
        // Show sample of last node's children
        let lastChildren = axChildrenEl(lastNode)
        let sample = lastChildren.prefix(3).map { el -> String in
            let r = axStrEl(el, kAXRoleAttribute as String) ?? "?"
            let sub = axStrEl(el, kAXSubroleAttribute as String) ?? ""
            let t = axStrEl(el, "AXTitle") ?? axStrEl(el, kAXValueAttribute as String) ?? ""
            let cnt = axChildrenEl(el).count
            return "\(r)/\(sub) t='\(t.prefix(40))' c=\(cnt)"
        }.joined(separator: " | ")
        return ["path_log": pathLog, "last_children_count": lastChildren.count, "sample": sample] as [String: Any]
    }

    // Try known fixed paths first (faster than BFS)
    var msgContainer: AXUIElement?
    for path in [[0,0,0,0,6,0,0,0,0,0,0,0,2], [0,0,0,0,6,0,0,0,0,0,2,0,2],
                 [0,0,0,0,6,0,0,0,0,0,0,0],   // channel threads
                 [0,0,0,0,6,0,0,0,0,0,2,0],
                 [0,0,0,0,6,0,0,0,0,0,0,0,0]] {
        if let node = axNavEl(webArea, path), !axChildrenEl(node).isEmpty {
            let children = axChildrenEl(node)
            let headingsWithBy = children.prefix(10).filter { child in
                axStrEl(child, kAXRoleAttribute as String) == "AXHeading" &&
                (axStrEl(child, "AXTitle") ?? "").contains(" by ")
            }.count
            let headingsAny = children.prefix(10).filter { child in
                axStrEl(child, kAXRoleAttribute as String) == "AXHeading" &&
                !(axStrEl(child, "AXTitle") ?? "").isEmpty
            }.count
            // Channel: children are AXGroup, count >= 3 is enough
            let groupCount = children.prefix(10).filter { child in
                axStrEl(child, kAXRoleAttribute as String) == "AXGroup"
            }.count
            if headingsWithBy >= 1 || headingsAny >= 1 || groupCount >= 3 { msgContainer = node; break }
        }
    }

    // BFS fallback
    if msgContainer == nil {
    let deadline = Date().addingTimeInterval(4.0)
    var nodeCount = 0
    struct BFSNode2 { let el: AXUIElement; let depth: Int }
    var bfsQ2: [BFSNode2] = [BFSNode2(el: webArea, depth: 0)]
    var bfsI2 = 0

    while bfsI2 < bfsQ2.count, msgContainer == nil, Date() < deadline, nodeCount < 3000 {
        let node = bfsQ2[bfsI2]; bfsI2 += 1; nodeCount += 1
        let role = axStrEl(node.el, kAXRoleAttribute as String) ?? ""
        let children = axChildrenEl(node.el)

        // Check if this node is a message container:
        // - Has multiple children where many are AXHeading with " by " in title
        if children.count >= 5 {
            let headingsWithBy = children.prefix(10).filter { child in
                axStrEl(child, kAXRoleAttribute as String) == "AXHeading" &&
                (axStrEl(child, kAXTitleAttribute as String) ?? "").contains(" by ")
            }.count
            if headingsWithBy >= 2 { msgContainer = node.el; break }
        }

        guard node.depth < 20, role != "AXMenuBar", role != "AXToolbar" else { continue }
        for child in children {
            bfsQ2.append(BFSNode2(el: child, depth: node.depth + 1))
        }
    }
    } // end BFS fallback

    guard let msgContainer else {
        throw NSError(domain: "vn.deskbuddy", code: 4,
                      userInfo: [NSLocalizedDescriptionKey: "Chat messages not found — open a chat in Teams first"])
    }

    let children = axChildrenEl(msgContainer)
    guard !children.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 5,
                      userInfo: [NSLocalizedDescriptionKey: "No messages visible (container children=0)"])
    }

    // Debug mode: return raw sample
    if date == "debug" {
        let sample = children.prefix(3).map { el -> [String: String] in
            [
                "role": axStrEl(el, kAXRoleAttribute as String) ?? "?",
                "subrole": axStrEl(el, kAXSubroleAttribute as String) ?? "",
                "title": String((axStrEl(el, kAXTitleAttribute as String) ?? "").prefix(80)),
                "desc": String((axStrEl(el, kAXDescriptionAttribute as String) ?? "").prefix(80)),
                "children": "\(axChildrenEl(el).count)",
            ]
        }
        let headingCount = children.filter {
            axStrEl($0, kAXRoleAttribute as String) == "AXHeading" &&
            (axStrEl($0, kAXTitleAttribute as String) ?? "").contains(" by ")
        }.count
        return ["debug": true, "container_children": children.count,
                "heading_with_by": headingCount, "sample": sample] as [String: Any]
    }

    var messages: [[String: String]] = []
    var currentDateHeader = ""
    var inTargetSection = (date == nil || date!.isEmpty || date == "debug" || date == "debug_channel")

    for group in children {
        let role    = axStrEl(group, kAXRoleAttribute as String) ?? ""
        // Teams stores message text in AXTitle, not AXDescription
        let desc    = axStrEl(group, "AXTitle")
            ?? axStrEl(group, kAXTitleAttribute as String)
            ?? axStrEl(group, kAXDescriptionAttribute as String) ?? ""
        let subrole = axStrEl(group, kAXSubroleAttribute as String) ?? ""

        if role == "AXHeading" && subrole != "AXApplicationGroup" {
            if desc.contains(" by ") {
                // Chat format: "text... by Sender, Name"
                guard inTargetSection else { continue }
                if let byRange = desc.range(of: " by ", options: .backwards) {
                    let msgText = String(desc[..<byRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let sender = String(desc[byRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !msgText.isEmpty, !sender.isEmpty {
                        let cleanText = msgText.hasSuffix("...") ? String(msgText.dropLast(3)) + "…" : msgText
                        messages.append(["sender": sender, "text": cleanText, "timestamp": "", "date": currentDateHeader])
                    }
                }
            } else if desc.contains(", ") && !desc.contains("quote") {
                // Channel format: "Sender, Name text..." (name contains comma)
                guard inTargetSection else { continue }
                // Find first comma+space, check if looks like a name
                let parts = desc.components(separatedBy: " ")
                if parts.count >= 2 {
                    // Try to split "Lastname, Firstname rest..."
                    let combined = desc
                    if let commaIdx = combined.range(of: ", ") {
                        // Check if word after comma is a name (capitalized, short)
                        let afterComma = String(combined[commaIdx.upperBound...])
                        let firstWord = afterComma.components(separatedBy: " ").first ?? ""
                        if firstWord.first?.isUppercase == true && firstWord.count < 20 {
                            // "Lastname, Firstname rest" → sender = "Lastname, Firstname"
                            let words = afterComma.components(separatedBy: " ")
                            if words.count >= 2 {
                                let lastName = String(combined[..<commaIdx.lowerBound])
                                let firstName = words[0]
                                let sender = "\(lastName), \(firstName)"
                                let text = words.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
                                if !text.isEmpty {
                                    let cleanText = text.hasSuffix("...") ? String(text.dropLast(3)) + "…" : text
                                    messages.append(["sender": sender, "text": cleanText, "timestamp": "", "date": currentDateHeader])
                                }
                            }
                        }
                    }
                }
            } else {
                // Date separator or other heading
                currentDateHeader = desc.isEmpty ? (axStrEl(group, kAXValueAttribute as String) ?? "") : desc
                if let d = date, !d.isEmpty {
                    inTargetSection = d.lowercased() == "today"
                        ? currentDateHeader.lowercased() == "today"
                        : currentDateHeader.lowercased().contains(d.lowercased())
                }
            }
            continue
        }
        // Legacy AXApplicationGroup format
        guard inTargetSection else { continue }

        // Channel AXGroup format: group children are AXGroup with title="Sender, Name text..."
        if role == "AXGroup" && subrole != "AXApplicationGroup" {
            // Try title directly — channel format: "Lastname, Firstname message text"
            let titleStr = axStrEl(group, "AXTitle") ?? axStrEl(group, kAXTitleAttribute as String) ?? ""
            if !titleStr.isEmpty && titleStr.contains(", ") {
                // Parse "Lastname, Firstname rest of message"
                if let commaRange = titleStr.range(of: ", ") {
                    let afterComma = String(titleStr[commaRange.upperBound...])
                    let words = afterComma.components(separatedBy: " ")
                    if words.count >= 2, words[0].first?.isUppercase == true {
                        let lastName = String(titleStr[..<commaRange.lowerBound])
                        let firstName = words[0]
                        let sender = "\(lastName), \(firstName)"
                        let text = words.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
                        if !text.isEmpty {
                            messages.append(["sender": sender, "text": text, "timestamp": "", "date": currentDateHeader])
                        }
                        continue
                    }
                }
            }
            // Fallback: find AXStaticText children
            let groupChildren = axChildrenEl(group)
            var sender = ""
            var text = ""
            for child in groupChildren {
                let r = axStrEl(child, kAXRoleAttribute as String) ?? ""
                if r == "AXStaticText" {
                    let v = axStrEl(child, kAXValueAttribute as String) ?? axStrEl(child, "AXTitle") ?? ""
                    if !v.isEmpty {
                        if sender.isEmpty { sender = v }
                        else if text.isEmpty { text = v }
                        else { break }
                    }
                }
            }
            if !sender.isEmpty, !text.isEmpty {
                messages.append(["sender": sender, "text": text, "timestamp": "", "date": currentDateHeader])
            }
            continue
        }

        guard subrole == "AXApplicationGroup" else { continue }
        guard inTargetSection else { continue }

        // Debug: log all attrs of first AXApplicationGroup (before effectiveDesc check)
        if date == "debug_channel" {
            let allAttrs = ["AXTitle", kAXTitleAttribute as String, kAXDescriptionAttribute as String,
                            kAXValueAttribute as String, "AXLabel", "AXHelp"].map { attr -> String in
                let v = axStrEl(group, attr) ?? "nil"
                return "\(attr)='\(v.prefix(50))'"
            }.joined(separator: " | ")
            return ["subrole": subrole, "desc": desc, "attrs": allAttrs,
                    "children_count": axChildrenEl(group).count] as [String: Any]
        }

        // Channel AXApplicationGroup: title = "Sender, Name text", desc is empty
        // Chat AXApplicationGroup: desc/title = "text by Sender, Name"
        let effectiveDesc = desc.isEmpty
            ? (axStrEl(group, "AXTitle") ?? axStrEl(group, kAXTitleAttribute as String) ?? "")
            : desc
        guard !effectiveDesc.isEmpty else { continue }

        // Remap for channel format "Sender, Name text" (no " by ")
        if !effectiveDesc.contains(" by ") && effectiveDesc.contains(", ") {
            if let commaRange = effectiveDesc.range(of: ", ") {
                let afterComma = String(effectiveDesc[commaRange.upperBound...])
                let words = afterComma.components(separatedBy: " ")
                if words.count >= 2, words[0].first?.isUppercase == true {
                    let lastName = String(effectiveDesc[..<commaRange.lowerBound])
                    let firstName = words[0]
                    let sender = "\(lastName), \(firstName)"
                    let text = words.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty {
                        messages.append(["sender": sender, "text": text, "timestamp": "", "date": currentDateHeader])
                    }
                }
            }
            continue
        }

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

        var text = effectiveDesc
        if !sender.isEmpty, text.hasPrefix(sender) {
            text = String(text.dropFirst(sender.count)).trimmingCharacters(in: .whitespaces)
        }
        if text.hasPrefix("Guest ") { text = String(text.dropFirst(6)) }
        for pattern in [" Today at \\d{1,2}:\\d{2}\\. ?.*$", " \\d{1,2} \\w+ \\d{4} \\d{2}:\\d{2}\\. ?.*$"] {
            if let range = text.range(of: pattern, options: .regularExpression) {
                text = String(text[..<range.lowerBound])
            }
        }
        text = text.replacingOccurrences(of: "\\d+ \\w+ reactions?\\.", with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !sender.isEmpty, !text.isEmpty else { continue }
        messages.append(["sender": sender, "text": text, "timestamp": timestamp, "date": currentDateHeader])
    }

    // Post-filter by date if requested
    let filteredMessages: [[String: String]]
    if let d = date, !d.isEmpty, d != "debug", d != "debug_channel" {
        let dLower = d.lowercased()
        filteredMessages = messages.filter { msg in
            let msgDate = (msg["date"] ?? "").lowercased()
            if dLower == "today" {
                // Include messages with "today" date OR empty date (Teams doesn't set header for recent msgs)
                return msgDate == "today" || msgDate.isEmpty
            }
            return msgDate.contains(dLower)
        }
    } else {
        filteredMessages = messages
    }

    var chatTitle = ""
    if let h = axNavEl(webArea, [0,0,0,6,0,0,0,1,0,0,0]) {
        for child in axChildrenEl(h) {
            if axStrEl(child, kAXRoleAttribute as String) == "AXHeading" {
                chatTitle = axStrEl(child, kAXDescriptionAttribute as String) ?? ""
                break
            }
        }
    }

    return ["chat": chatTitle, "message_count": filteredMessages.count, "messages": filteredMessages]
}

// MARK: - list chats

func teamsListChatsAX(filter: String?, limit: Int?) throws -> [[String: Any]] {
    webAreaCache = nil  // always fresh for listChats
    let webArea = try teamsWebAreaEl()

    // Fixed path: WebArea → [0,0,0,0,3,0,0,3] = AXOutline
    var outline: AXUIElement?
    var debugInfo = ""
    for path in [[0,0,0,0,3,0,0,3], [0,0,0,0,3,0,0,3,1], [0,0,0,0,3,0,0,3,2], [0,0,0,3,0,0,3]] {
        if let node = axNavEl(webArea, path) {
            let nodeRole = axStrEl(node, kAXRoleAttribute as String) ?? "?"
            debugInfo = "path=\(path) role=\(nodeRole)"
            if nodeRole == "AXOutline" {
                outline = node; break
            }
            if let o = axChildrenEl(node).first(where: { axStrEl($0, kAXRoleAttribute as String) == "AXOutline" }) {
                outline = o; break
            }
        }
    }

    // BFS fallback: depth ≤ 15, ≤ 2000 nodes, ≤ 5s
    if outline == nil {
        let deadline = Date().addingTimeInterval(5.0)
        var nodeCount = 0
        struct BFSItem { let el: AXUIElement; let depth: Int }
        var bfsQueue: [BFSItem] = [BFSItem(el: webArea, depth: 0)]
        var bfsIdx = 0

        while bfsIdx < bfsQueue.count, outline == nil {
            guard Date() < deadline, nodeCount < 2000 else { break }
            let item = bfsQueue[bfsIdx]; bfsIdx += 1; nodeCount += 1
            let role = axStrEl(item.el, kAXRoleAttribute as String) ?? ""
            if role == "AXOutline" {
                let rows = axChildrenEl(item.el).filter { axStrEl($0, kAXSubroleAttribute as String) == "AXOutlineRow" }
                if !rows.isEmpty { outline = item.el; break }
            }
            guard item.depth < 15 else { continue }
            for child in axChildrenEl(item.el) {
                bfsQueue.append(BFSItem(el: child, depth: item.depth + 1))
            }
        }
    }

    guard let outline else {
        throw NSError(domain: "vn.deskbuddy", code: 4,
                      userInfo: [NSLocalizedDescriptionKey: "Teams chat outline not found [\(debugInfo)] — open Teams chat tab"])
    }

    // Collect AXRow descendants (rows can be nested inside AXOutline)
    var rows: [AXUIElement] = []
    func collectRows(_ el: AXUIElement, depth: Int) {
        guard depth >= 0 else { return }
        let role = axStrEl(el, kAXRoleAttribute as String) ?? ""
        if role == "AXRow" {
            rows.append(el)
        }
        for child in axChildrenEl(el) { collectRows(child, depth: depth - 1) }
    }
    collectRows(outline, depth: 5)

    let knownFlags = ["Muted", "Has pinned messages", "Unread message", "Everyone at mention",
                      "In a meeting", "Meeting in progress"]
    let presenceWords = ["Away", "Available", "Offline", "In a meeting", "Busy", "Do not disturb"]
    let typePrefix = ["Meeting chat", "Group chat", "Chat"]
    let timeRegex = try? NSRegularExpression(pattern: " (\\d{1,2}[:/]\\d{2}|\\d{1,2}/\\d{2})$")

    var results: [[String: Any]] = []
    for row in rows {
        // Teams uses title attribute (description is empty)
        let desc = axStrEl(row, kAXTitleAttribute as String)
            ?? axStrEl(row, kAXDescriptionAttribute as String) ?? ""
        guard !desc.isEmpty, desc != "See more" else { continue }
        var chatType = "unknown"
        var rest = desc
        for t in typePrefix {
            if rest.hasPrefix(t + " ") { chatType = t; rest = String(rest.dropFirst(t.count + 1)); break }
        }
        if chatType == "unknown" { continue }
        if let f = filter, chatType != f { continue }

        var time = ""
        if let m = timeRegex?.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
           let matchRange = Range(m.range, in: rest),
           let r = Range(m.range(at: 1), in: rest) {
            time = String(rest[r])
            rest = String(rest[..<matchRange.lowerBound])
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
    webAreaCache = nil

    // Fresh app element with AX enhancements for calendar
    let apps = NSWorkspace.shared.runningApplications
    guard let app = apps.first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
                 ?? apps.first(where: { $0.localizedName?.lowercased().contains("teams") == true })
    else {
        throw NSError(domain: "vn.deskbuddy", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Teams is not running"])
    }
    let appEl = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(appEl, 2.0)
    Thread.sleep(forTimeInterval: 2.0)  // wait for calendar to render AX

    var winRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winRef) == .success,
          let wins = winRef as? [AXUIElement], !wins.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "Teams window not found"])
    }
    let win = wins.first(where: { (axStrEl($0, kAXTitleAttribute as String) ?? "").contains("Calendar") })
        ?? wins[0]

    // BFS from window to find AXButton with calendar event format
    var buttons: [AXUIElement] = []
    let deadline = Date().addingTimeInterval(6.0)
    var nodeCount = 0
    struct BFSCal { let el: AXUIElement; let depth: Int }
    var bfsQ: [BFSCal] = [BFSCal(el: win, depth: 0)]
    var bfsI = 0

    while bfsI < bfsQ.count, Date() < deadline, nodeCount < 5000 {
        let node = bfsQ[bfsI]; bfsI += 1; nodeCount += 1
        let role = axStrEl(node.el, kAXRoleAttribute as String) ?? ""
        if role == "AXButton" {
            let d = axStrEl(node.el, kAXDescriptionAttribute as String)
                ?? axStrEl(node.el, "AXTitle") ?? ""
            if d.contains(" to "), d.contains(", ") {
                buttons.append(node.el)
            }
            continue  // don't go into button children
        }
        guard node.depth < 20, role != "AXMenuBar", role != "AXToolbar" else { continue }
        for child in axChildrenEl(node.el) {
            bfsQ.append(BFSCal(el: child, depth: node.depth + 1))
        }
    }

    guard !buttons.isEmpty else {
        throw NSError(domain: "vn.deskbuddy", code: 5,
                      userInfo: [NSLocalizedDescriptionKey: "No calendar events found — open Calendar tab in Teams (searched \(nodeCount) nodes)"])
    }

    var results: [[String: Any]] = []
    for btn in buttons {
        let desc = axStrEl(btn, kAXDescriptionAttribute as String)
            ?? axStrEl(btn, "AXTitle") ?? axStrEl(btn, kAXTitleAttribute as String) ?? ""
        guard !desc.isEmpty else { continue }
        let parts = desc.components(separatedBy: ", ")
        guard parts.count >= 5, let timePart = parts.first(where: { $0.contains(" to ") }) else { continue }
        let timeParts = timePart.components(separatedBy: " to ")
        let startTime = timeParts[0]
        let endTime = timeParts.count > 1 ? timeParts[1] : ""
        let timeIdx = parts.firstIndex(where: { $0.contains(" to ") }) ?? 1
        let title = parts[..<timeIdx].joined(separator: ", ")
        let afterTime = Array(parts[(timeIdx+1)...])
        let dateStr = afterTime.count > 2 ? "\(afterTime[1]) \(afterTime[2])" : ""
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

// MARK: - debug probe

func teamsDebugProbe() -> String {
    var out = ""

    guard let app = NSWorkspace.shared.runningApplications
        .first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
        ?? NSWorkspace.shared.runningApplications
            .first(where: { $0.localizedName?.lowercased().contains("teams") == true })
    else {
        return "Teams not running\n"
    }

    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(el, 1.0)

    let trusted = AXIsProcessTrustedWithOptions(nil)
    out += "ax_trusted: \(trusted)  pid: \(app.processIdentifier)\n\n"

    // Window list
    var winRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &winRef)
    let wins = winRef as? [AXUIElement] ?? []

    var mainWinRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXMainWindowAttribute as CFString, &mainWinRef)
    var focusedRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &focusedRef)

    out += "Windows (\(wins.count)):\n"
    var mainWinIdx = -1
    for (i, win) in wins.enumerated() {
        let title = axStrEl(win, kAXTitleAttribute as String) ?? axStrEl(win, kAXDescriptionAttribute as String) ?? ""
        let role = axStrEl(win, kAXRoleAttribute as String) ?? "?"
        let sub = axStrEl(win, kAXSubroleAttribute as String) ?? ""
        var frameStr = ""
        var frameRef2: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, "AXFrame" as CFString, &frameRef2) == .success,
           let fr = frameRef2 {
            var rect = CGRect.zero
            AXValueGetValue(fr as! AXValue, .cgRect, &rect)
            frameStr = " frame=(\(Int(rect.origin.x)),\(Int(rect.origin.y)) \(Int(rect.size.width))x\(Int(rect.size.height)))"
        }
        let children = axChildrenEl(win)
        var tags = ""
        if let m = mainWinRef, CFEqual(m, win) { tags += " [MAIN]"; mainWinIdx = i }
        if let f = focusedRef, CFEqual(f, win) { tags += " [FOCUSED]" }
        out += "  [\(i)] \(role)/\(sub) \"\(title)\"\(frameStr) children=\(children.count)\(tags)\n"
    }

    // BFS probe on main window
    let probeWin = mainWinIdx >= 0 ? wins[mainWinIdx] : wins.first
    guard let probeWin else {
        out += "\nNo window to probe\n"
        return out
    }

    out += "\nBFS probe on window[\(mainWinIdx >= 0 ? mainWinIdx : 0)] (depth≤12, ≤400 nodes, ≤3s):\n"
    let deadline = Date().addingTimeInterval(3.0)
    var nodeCount = 0
    var slowCalls: [String] = []

    struct BFSNode { let el: AXUIElement; let path: String; let depth: Int }
    var bfsQ: [BFSNode] = [BFSNode(el: probeWin, path: "", depth: 0)]
    var bfsI = 0

    while bfsI < bfsQ.count, nodeCount < 400, Date() < deadline {
        let node = bfsQ[bfsI]; bfsI += 1
        nodeCount += 1

        let t0 = Date()
        // Lấy role/subrole riêng (nhanh), children riêng
        let role    = axStrEl(node.el, kAXRoleAttribute as String) ?? "?"
        let subrole = axStrEl(node.el, kAXSubroleAttribute as String) ?? ""
        let identifier = axStrEl(node.el, "AXIdentifier") ?? ""
        let domId   = axStrEl(node.el, "AXDOMIdentifier") ?? ""
        let children = axChildrenEl(node.el)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)

        let isWebArea = role == "AXWebArea"
        let marker = isWebArea ? " *** AXWebArea ***" : ""
        let pathStr = node.path.isEmpty ? "root" : node.path
        let idStr = identifier.isEmpty ? "" : " id=\(identifier)"
        let domStr = domId.isEmpty ? "" : " domId=\(domId)"
        let subStr = subrole.isEmpty ? "" : "/\(subrole)"
        out += "  \(pathStr): \(role)\(subStr)\(idStr)\(domStr) children=\(children.count) \(ms)ms\(marker)\n"

        if ms > 200 { slowCalls.append("\(pathStr): \(ms)ms") }

        guard node.depth < 12 else { continue }
        let skipRoles: Set<String> = ["AXMenuBar", "AXToolbar"]
        if skipRoles.contains(role) { continue }
        for (ci, child) in children.enumerated() {
            let childPath = node.path.isEmpty ? "\(ci)" : "\(node.path),\(ci)"
            bfsQ.append(BFSNode(el: child, path: childPath, depth: node.depth + 1))
        }
    }

    let elapsed = String(format: "%.2f", Date().timeIntervalSince(deadline) + 3.0)
    out += "\nProbed \(nodeCount) nodes in \(elapsed)s\n"
    if !slowCalls.isEmpty {
        out += "Slow calls (>200ms): \(slowCalls.joined(separator: ", "))\n"
    }

    return out
}

// MARK: - ax find (run inside app to use AX permission)

func teamsAxFind(query: String) -> String {
    guard let app = NSWorkspace.shared.runningApplications
        .first(where: { $0.bundleIdentifier == "com.microsoft.teams2" })
        ?? NSWorkspace.shared.runningApplications
            .first(where: { $0.localizedName?.lowercased().contains("teams") == true })
    else { return "Teams not running\n" }

    let el = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, true as CFTypeRef)
    AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, true as CFTypeRef)
    AXUIElementSetMessagingTimeout(el, 1.0)
    Thread.sleep(forTimeInterval: 1.0)

    var winRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &winRef)
    let wins = winRef as? [AXUIElement] ?? []
    guard let win = wins.first else { return "No window\n" }

    var out = ""
    let lowerQ = query.lowercased()
    let deadline = Date().addingTimeInterval(5.0)
    var count = 0

    struct Node { let el: AXUIElement; let path: String; let depth: Int }
    var queue: [Node] = [Node(el: win, path: "win", depth: 0)]
    var i = 0

    while i < queue.count, Date() < deadline, count < 3000 {
        let node = queue[i]; i += 1; count += 1
        let role = axStrEl(node.el, kAXRoleAttribute as String) ?? "?"
        let title = axStrEl(node.el, kAXTitleAttribute as String) ?? ""
        let desc = axStrEl(node.el, kAXDescriptionAttribute as String) ?? ""
        let val = axStrEl(node.el, kAXValueAttribute as String) ?? ""
        let haystack = "\(role) \(title) \(desc) \(val)".lowercased()
        if haystack.contains(lowerQ) {
            out += "PATH: \(node.path)\n  role=\(role) title='\(title.prefix(80))' desc='\(desc.prefix(80))'\n\n"
        }
        guard node.depth < 20 else { continue }
        for (ci, child) in axChildrenEl(node.el).enumerated() {
            queue.append(Node(el: child, path: "\(node.path),\(ci)", depth: node.depth + 1))
        }
    }
    out += "Searched \(count) nodes\n"
    return out.isEmpty ? "Not found\n" : out
}

// MARK: - parse calendar from ax-dump output

func teamsParseCalendarFromAxDump(_ raw: String, date: String?) throws -> [[String: Any]] {
    // ax-dump --find output: each match has Parent children with AXButton desc="Title, HH:mm to HH:mm, ..."
    var results: [[String: Any]] = []
    var seen = Set<String>()

    // Find all lines with "desc=..." containing " to "
    for line in raw.components(separatedBy: "\n") {
        // Format: [1] AXButton desc=Title, HH:mm to HH:mm, ... title=...
        guard line.contains(" to ") else { continue }
        // Extract desc value
        var desc = ""
        if let r = line.range(of: "desc=") {
            let after = String(line[r.upperBound...])
            // desc ends at " title=" or end of line
            if let titleRange = after.range(of: " title=") {
                desc = String(after[..<titleRange.lowerBound])
            } else {
                desc = after.trimmingCharacters(in: .whitespaces)
            }
        }
        guard !desc.isEmpty, desc.contains(" to "), !seen.contains(desc) else { continue }
        seen.insert(desc)

        let parts = desc.components(separatedBy: ", ")
        guard parts.count >= 4 else { continue }
        guard let timePart = parts.first(where: { $0.contains(" to ") }) else { continue }
        let timeParts = timePart.components(separatedBy: " to ")
        let startTime = timeParts[0]
        let endTime = timeParts.count > 1 ? timeParts[1] : ""
        let timeIdx = parts.firstIndex(where: { $0.contains(" to ") }) ?? 1
        let title = parts[..<timeIdx].joined(separator: ", ")
        let afterTime = Array(parts[(timeIdx+1)...])
        // afterTime: dayOfWeek, "Month Day", "Year", "By Name", status?, flags?
        var dateStr = afterTime.count >= 3 ? "\(afterTime[1]) \(afterTime[2])" : ""
        if let fd = date, !fd.isEmpty, !dateStr.isEmpty, !dateStr.contains(fd.suffix(4)) { continue }
        var organizer = ""; var status = ""
        for part in afterTime.dropFirst(3) {
            if part.hasPrefix("By ") { organizer = String(part.dropFirst(3)) }
            else if ["Tentative","Accepted","Declined","None"].contains(part) { status = part }
        }
        var obj: [String: Any] = ["title": title, "start": startTime, "end": endTime, "date": dateStr]
        if !organizer.isEmpty { obj["organizer"] = organizer }
        if !status.isEmpty { obj["status"] = status }
        results.append(obj)
    }
    if results.isEmpty {
        throw NSError(domain: "vn.deskbuddy", code: 5,
                      userInfo: [NSLocalizedDescriptionKey: "No calendar events found — open Calendar tab in Teams"])
    }
    return results
}
