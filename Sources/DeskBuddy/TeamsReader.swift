import AppKit
import ApplicationServices

// MARK: - TeamsReader: đọc Teams qua AXService (chạy trên AXService.queue)
//
// Mỗi hàm: tìm mục tiêu theo locator (có cache) → chụp AXNode có giới hạn →
// parser thuần trong TeamsParse. Lỗi luôn có mã (TeamsError) để bộ não biết
// "đọc trước, hỏi sau": chỉ hỏi user khi gặp mã lỗi.

enum TeamsReader {
    private static var ax: AXService { AXService.shared }

    // MARK: read chat

    static func readChat(date: String?, limit: Int?) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app) else {
            throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams. Nhờ người dùng mở cửa sổ Teams (không thu nhỏ).")
        }
        let winTitle = ax.title(win)
        guard let wa = ax.webArea(of: win) else {
            throw TeamsError(code: .windowNotFound, hint: "Cửa sổ Teams chưa sẵn sàng, thử lại sau vài giây.", detail: "no WebArea, win='\(winTitle)'")
        }
        guard let container = ax.locate("chatMessages", under: wa) else {
            throw TeamsError(code: .noChatOpen,
                             hint: "Không thấy tin nhắn nào. Nhờ người dùng mở cuộc chat cần đọc trong Teams (tab Chat), rồi thử lại.",
                             detail: "win='\(winTitle)'")
        }
        let (node, _) = ax.snapshot(container, limits: ax.target("chatMessages")?.snapshot ?? .snapshot)
        var msgs = TeamsParse.chatMessages(node, dateFilter: date)
        if msgs.isEmpty, TeamsParse.chatMessages(node).isEmpty {
            ax.forget("chatMessages")
            throw TeamsError(code: .nothingVisible, hint: "Chat đang mở nhưng chưa đọc được tin nào. Thử lại; nếu vẫn lỗi, chạy diagnose.",
                             detail: "nodes=\(node.nodeCount)")
        }
        let chatName = TeamsParse.chatTitle(fromWindowTitle: winTitle)
        // Lưu mọi tin đang hiện (không theo bộ lọc) để sau này hỏi lại không cần mở chat.
        let all = TeamsParse.chatMessages(node)
        MeetingStore.shared.saveTeamsMessages(chat: chatName, all.map {
            (day: TeamsParse.resolveDayHeader($0.dateHeader), time: $0.time, sender: $0.sender, text: $0.text)
        })
        if let l = limit, l > 0, msgs.count > l { msgs = Array(msgs.suffix(l)) }
        return [
            "chat": chatName,
            "saved": true,
            "message_count": msgs.count,
            "partial": true,
            "note": "Teams chỉ cho đọc phần đang hiện trên màn hình. Muốn đọc thêm, người dùng cuộn lên trong Teams rồi gọi lại.",
            "messages": msgs.map { ["sender": $0.sender, "text": $0.text, "time": $0.time, "date": $0.dateHeader] },
        ]
    }

    // MARK: Mở chat khác, đọc, trả lại trạng thái

    /// Người dùng đồng ý (2026-12-01) cho bot tự mở chat để đọc. Các bước:
    /// 1. Tìm dòng chat ở sidebar khớp `query` (chỉ các dòng đang hiện).
    /// 2. AXPress dòng đó (Teams ở nền vẫn được, không chiếm chuột/bàn phím), chờ tiêu đề cửa sổ đổi.
    /// 3. Đọc như readChat (tự lưu vào teams_messages).
    /// 4. Nếu chat đó đang unread: AXShowMenu trên tin cuối → menu item "Mark as unread".
    /// 5. Mở lại chat người dùng đang xem trước đó.
    /// Không gõ, không gửi, không xoá. Người gửi vẫn có thể thấy "Seen" (Teams gửi khi mở chat).
    static func openAndReadChat(_ query: String, date: String?, limit: Int?, keepUnread: Bool) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app), let wa = ax.webArea(of: win) else {
            throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams. Nhờ người dùng mở cửa sổ Teams (không thu nhỏ).")
        }
        let prevChat = TeamsParse.chatTitle(fromWindowTitle: ax.title(win))
        let rows = chatRows(under: wa)
        guard !rows.isEmpty else {
            throw TeamsError(code: .wrongTab, hint: "Không thấy danh sách chat. Nhờ người dùng chọn tab Chat ở thanh bên trái Teams.")
        }
        let q = query.lowercased()
        let exact = rows.filter { $0.item.title.lowercased() == q }
        let matches = exact.isEmpty ? rows.filter { $0.item.title.lowercased().contains(q) } : exact
        guard let target = matches.first else {
            throw TeamsError(code: .nothingVisible,
                             hint: "Không thấy chat '\(query)' trong danh sách đang hiện. Thử get_saved_chat, hoặc nhờ người dùng cuộn/ghim chat đó.",
                             detail: "visible=\(rows.prefix(15).map { $0.item.title }.joined(separator: "; "))")
        }
        if matches.count > 1, exact.isEmpty {
            throw TeamsError(code: .nothingVisible,
                             hint: "Có nhiều chat khớp '\(query)': \(matches.prefix(6).map { $0.item.title }.joined(separator: " | ")). Hỏi người dùng chọn một rồi gọi lại với tên đầy đủ.")
        }
        let title = target.item.title
        let wasUnread = target.item.flags.contains("Unread message")

        // Đang mở sẵn chat đó → đọc luôn.
        if prevChat == title { return try readChat(date: date, limit: limit) }

        DiagLog.write("teams", "open chat for reading unread=\(wasUnread)")
        guard press(target.element), waitForChat(title, win: win) else {
            throw TeamsError(code: .nothingVisible, hint: "Không mở được chat '\(title)'. Thử lại; nếu vẫn lỗi, chạy diagnose.")
        }
        ax.forget("chatMessages")
        Thread.sleep(forTimeInterval: 0.6)   // chờ Teams vẽ tin
        var result: [String: Any]
        do { result = try readChat(date: date, limit: limit) }
        catch {
            Thread.sleep(forTimeInterval: 0.8)
            ax.forget("chatMessages")
            result = try readChat(date: date, limit: limit)
        }

        if wasUnread && keepUnread {
            let ok = markLastMessageUnread(win: win, wa: wa)
            result["marked_unread"] = ok
            DiagLog.write("teams", "mark unread ok=\(ok)")
            if !ok { result["note_unread"] = "Không đánh dấu lại chưa đọc được; chat này giờ đã thành đã đọc. Báo người dùng." }
        }
        // Trả về chat người dùng đang xem.
        if !prevChat.isEmpty, prevChat != title,
           let back = chatRows(under: wa).first(where: { $0.item.title == prevChat }) {
            let ok = press(back.element) && waitForChat(prevChat, win: win)
            result["restored_previous_chat"] = ok
            ax.forget("chatMessages")
        }
        result["opened_by_bot"] = true
        return result
    }

    /// "Hôm nay có tin gì cần quan tâm": mở lần lượt các chat có tin hôm nay (giờ dạng HH:mm ở
    /// sidebar), đọc tin hôm nay, giữ unread, cuối cùng mở lại chat người dùng đang xem MỘT lần.
    static func readTodayChats(maxChats: Int, includeMuted: Bool) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app), let wa = ax.webArea(of: win) else {
            throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams. Nhờ người dùng mở cửa sổ Teams (không thu nhỏ).")
        }
        let prevChat = TeamsParse.chatTitle(fromWindowTitle: ax.title(win))
        let rows = chatRows(under: wa)
        guard !rows.isEmpty else {
            throw TeamsError(code: .wrongTab, hint: "Không thấy danh sách chat. Nhờ người dùng chọn tab Chat ở thanh bên trái Teams.")
        }
        let today = rows.filter { r in
            TeamsParse.isTodayChatTime(r.item.time) && (includeMuted || !r.item.flags.contains("Muted"))
        }
        let picked = Array(today.prefix(max(1, min(maxChats, 15))))
        DiagLog.write("teams", "readToday visible=\(rows.count) today=\(today.count) picked=\(picked.count)")
        var chats: [[String: Any]] = []
        let deadline = Date().addingTimeInterval(45)
        for r in picked {
            if Date() > deadline { break }
            let title = r.item.title
            let wasUnread = r.item.flags.contains("Unread message")
            var entry: [String: Any] = ["chat": title, "type": r.item.type, "unread": wasUnread]
            if !r.item.flags.isEmpty { entry["flags"] = r.item.flags }
            // Phần tử dòng có thể đã đổi sau khi chuyển chat → tìm lại theo tên.
            let el = chatRows(under: wa).first(where: { $0.item.title == title })?.element ?? r.element
            if TeamsParse.chatTitle(fromWindowTitle: ax.title(win)) != title {
                guard press(el), waitForChat(title, win: win) else {
                    entry["error"] = "không mở được"; chats.append(entry); continue
                }
                ax.forget("chatMessages")
                Thread.sleep(forTimeInterval: 0.6)
            }
            if let res = try? readChat(date: "today", limit: 40) {
                entry["messages"] = res["messages"]
            } else {
                Thread.sleep(forTimeInterval: 0.6); ax.forget("chatMessages")
                entry["messages"] = (try? readChat(date: "today", limit: 40))?["messages"] ?? [Any]()
            }
            if wasUnread {
                let ok = markLastMessageUnread(win: win, wa: wa)
                entry["marked_unread"] = ok
            }
            chats.append(entry)
        }
        var restored = false
        if !prevChat.isEmpty, TeamsParse.chatTitle(fromWindowTitle: ax.title(win)) != prevChat,
           let back = chatRows(under: wa).first(where: { $0.item.title == prevChat }) {
            restored = press(back.element) && waitForChat(prevChat, win: win)
            ax.forget("chatMessages")
        }
        let notUnread = chats.filter { ($0["unread"] as? Bool) == true && ($0["marked_unread"] as? Bool) == false }.map { $0["chat"] as? String ?? "" }
        var out: [String: Any] = [
            "partial": true,
            "today_chats_visible": today.count,
            "read": chats.count,
            "chats": chats,
            "restored_previous_chat": restored,
            "note": "Chỉ các chat đang hiện ở sidebar; mỗi chat chỉ đọc phần tin đang hiện. Đã lưu vào get_saved_chat.",
        ]
        if today.count > picked.count { out["skipped"] = today.count - picked.count }
        if !notUnread.isEmpty { out["now_marked_read"] = notUnread }
        return out
    }

    private static func chatRows(under wa: AXUIElement) -> [(item: TeamsParse.ChatListItem, element: AXUIElement)] {
        guard let t = ax.target("chatRow"), let m = t.item else { return [] }
        let root = ax.locate("chatList", under: wa) ?? wa
        let r = ax.search(from: root, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? []))
        return r.hits.compactMap { h in
            guard let it = TeamsParse.parseChatRow(h.attrs.text) else { return nil }
            return (it, h.element)
        }
    }

    private static func press(_ el: AXUIElement) -> Bool {
        if ax.perform(el, kAXPressAction as String) { return true }
        if ax.setSelected(el) { return true }
        for c in ax.children(el) where ax.perform(c, kAXPressAction as String) { return true }
        return false
    }

    private static func waitForChat(_ title: String, win: AXUIElement, timeout: TimeInterval = 3) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if TeamsParse.chatTitle(fromWindowTitle: ax.title(win)) == title { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return false
    }

    /// Mở menu ngữ cảnh của tin cuối (AXShowMenu = chuột phải) rồi bấm "Mark as unread".
    private static func markLastMessageUnread(win: AXUIElement, wa: AXUIElement) -> Bool {
        guard let t = ax.target("chatMessages"), let m = t.item,
              let container = ax.locate("chatMessages", under: wa) else { return false }
        let hits = ax.search(from: container, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? [])).hits
        guard let last = hits.last else { return false }
        guard ax.perform(last.element, kAXShowMenuAction as String) else {
            DiagLog.write("teams", "AXShowMenu failed")
            return false
        }
        guard let mt = ax.target("markUnreadMenuItem"), let mm = mt.item else { return false }
        let end = Date().addingTimeInterval(2)
        while Date() < end {
            Thread.sleep(forTimeInterval: 0.25)
            if let item = ax.search(from: win, match: mm, limits: mt.search ?? .search, stopAfter: 1).hits.first {
                return ax.perform(item.element, kAXPressAction as String)
            }
        }
        DiagLog.write("teams", "Mark as unread menu item not found")
        return false
    }

    // MARK: list chats

    static func listChats(filter: String?, limit: Int?) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app), let wa = ax.webArea(of: win) else {
            throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams. Nhờ người dùng mở cửa sổ Teams.")
        }
        guard let container = ax.locate("chatList", under: wa) else {
            throw TeamsError(code: .wrongTab, hint: "Không thấy danh sách chat. Nhờ người dùng chọn tab Chat ở thanh bên trái Teams.",
                             detail: "win='\(ax.title(win))'")
        }
        let (node, _) = ax.snapshot(container, limits: ax.target("chatList")?.snapshot ?? .snapshot)
        let items = TeamsParse.chatList(node, filter: filter, limit: limit)
        return [
            "partial": true,
            "count": items.count,
            "chats": items.map { i -> [String: Any] in
                var o: [String: Any] = ["type": i.type, "title": i.title, "last_message_time": i.time]
                if !i.flags.isEmpty { o["flags"] = i.flags }
                if let p = i.presence { o["presence"] = p }
                return o
            },
        ]
    }

    // MARK: list calendar

    static func listCalendar(date: String?) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let t = ax.target("calendarEvents"), let m = t.item else {
            throw TeamsError(code: .nothingVisible, hint: "Thiếu locator calendarEvents.")
        }
        // Lịch có thể nằm ở cửa sổ chính hoặc cửa sổ riêng → tìm ở mọi cửa sổ, có giới hạn.
        var seen = Set<String>()
        // date: "today" / "tomorrow" / "yyyy-MM-dd" → so theo ngày ISO; khác → chuỗi con của "November 30, 2026".
        // (Trước đây "today" không lọc gì cả.)
        let wantDay: String? = {
            guard let d = date?.trimmingCharacters(in: .whitespaces).lowercased(), !d.isEmpty else { return nil }
            if d == "today" { return TeamsParse.isoDay(Date()) }
            if d == "tomorrow" { return TeamsParse.isoDay(Date().addingTimeInterval(86_400)) }
            if d.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil { return d }
            return nil
        }()
        var events: [[String: Any]] = []
        var toSave: [SavedCalendarEvent] = []
        defer { MeetingStore.shared.saveCalendar(toSave) }   // lưu lại để nhắc khi Teams Calendar đóng
        for win in ax.windows(app) where !ax.isFloating(win) {
            guard let wa = ax.webArea(of: win) else { continue }
            let r = ax.search(from: wa, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? []))
            for h in r.hits {
                let raw = h.attrs.desc.isEmpty ? h.attrs.text : h.attrs.desc
                guard seen.insert(raw).inserted else { continue }
                if let ev = TeamsParse.parseCalendarButton(raw) {
                    let day = TeamsParse.calendarDay(ev.date)
                    let iso = day.map { TeamsParse.isoDay($0) }
                    if let day, let iso {
                        toSave.append(SavedCalendarEvent(
                            dateISO: iso, weekday: TeamsParse.weekdayVi(day), start: ev.start, end: ev.end,
                            startAt: TeamsParse.eventTime(day: day, time: ev.start),
                            endAt: TeamsParse.eventTime(day: day, time: ev.end),
                            title: ev.title, organizer: ev.organizer, status: ev.status, flags: ev.flags))
                    }
                    if let want = wantDay {
                        if let iso, iso != want { continue }
                        if iso == nil, !ev.date.contains(date ?? "") { continue }
                    } else if let d = date, !d.isEmpty, !ev.date.contains(d) { continue }
                    var o: [String: Any] = ["title": ev.title, "start": ev.start, "end": ev.end, "date": ev.date]
                    if let day, let iso {
                        o["date_iso"] = iso
                        o["weekday"] = TeamsParse.weekdayVi(day)
                    }
                    if let org = ev.organizer { o["organizer"] = org }
                    if let st = ev.status { o["status"] = st }
                    if !ev.flags.isEmpty { o["flags"] = ev.flags }
                    events.append(o)
                } else {
                    events.append(["raw": raw])
                }
            }
        }
        guard !events.isEmpty else {
            throw TeamsError(code: .wrongTab, hint: "Tab Calendar của Teams không mở. Dùng get_saved_calendar (lịch đã lưu từ lần đọc trước, báo kèm saved_at); chỉ nhờ người dùng mở Calendar nếu lịch đã lưu trống hoặc quá cũ.")
        }
        return ["partial": true, "count": events.count, "events": events]
    }

    // MARK: snapshot (debug / gói chẩn đoán)

    /// Chụp cấu trúc cây AX của mọi cửa sổ Teams vào ~/.deskbuddy/debug/.
    /// Mặc định thay chữ bằng độ dài (không lộ nội dung chat/họp).
    static func snapshot(includeText: Bool) throws -> [String: Any] {
        let (app, pid) = try ax.teamsApp()
        var wins: [[String: Any]] = []
        var payload: [[String: Any]] = []
        let limits = AXLimits(maxDepth: 45, maxNodes: 6000, maxSeconds: 4)
        let main = ax.mainWindow(app)
        for (i, w) in ax.windows(app).enumerated() {
            let (node, _) = ax.snapshot(w, limits: limits)
            let n = includeText ? node : node.redacted()
            let isMain = main.map { CFEqual($0, w) } ?? false
            wins.append(["index": i, "title": includeText ? ax.title(w) : "<\(ax.title(w).count) chars>",
                         "main": isMain, "nodes": node.nodeCount])
            if let data = try? JSONEncoder().encode(n),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                payload.append(["index": i, "main": isMain, "tree": obj])
            }
        }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy/debug")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("teams-snapshot-\(f.string(from: Date())).json")
        let doc: [String: Any] = ["pid": Int(pid), "includeText": includeText,
                                  "locatorSource": ax.locatorSource, "windows": payload]
        if let data = try? JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
        DiagLog.write("teams", "snapshot saved \(url.lastPathComponent) windows=\(wins.count)")
        return ["path": url.path, "windows": wins]
    }

    // MARK: debug probe

    static func debugInfo() -> [String: Any] {
        var out: [String: Any] = ["ax_trusted": ax.isTrusted, "locator_source": ax.locatorSource]
        guard let app = ax.runningTeams() else { out["teams_running"] = false; return out }
        out["teams_running"] = true
        out["teams_version"] = app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "?"
        guard ax.isTrusted, let pair = try? ax.teamsApp() else { return out }
        let el = pair.0
        let main = ax.mainWindow(el)
        let meeting = ax.meetingWindows(el)
        out["windows"] = ax.windows(el).map { w -> [String: Any] in
            [
                "title_len": ax.title(w).count,
                "main": main.map { CFEqual($0, w) } ?? false,
                "meeting_candidate": meeting.contains { CFEqual($0, w) },
                "floating": ax.isFloating(w),
                "has_webarea": ax.webArea(of: w) != nil,
            ]
        }
        return out
    }

    /// Tìm chữ trong cây AX của cửa sổ chính (có giới hạn). Trả về role + chữ rút gọn.
    static func find(query: String) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app) else { throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams.") }
        let m = AXMatch(text: TextMatch(contains: query, ignoreCase: true))
        let r = ax.search(from: win, match: m, limits: AXLimits(maxDepth: 40, maxNodes: 4000, maxSeconds: 4))
        return [
            "visited": r.visited,
            "hit_limit": r.hitLimit,
            "hits": r.hits.prefix(30).map { h -> [String: Any] in
                ["role": h.attrs.role, "subrole": h.attrs.subrole, "identifier": h.attrs.identifier,
                 "dom_id": h.attrs.domId, "dom_classes": h.attrs.domClasses,
                 "text": String(h.attrs.text.prefix(80)), "depth": h.ancestors.count]
            },
        ]
    }
}
