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

    /// `scrollBackTo`: cuộn khung tin lên cho tới khi thấy tin trước ngày này (Teams ảo hoá danh sách,
    /// chỉ đưa ra AX phần gần khung nhìn). Mặc định: date == "today" → cuộn về đầu hôm nay.
    static func readChat(date: String?, limit: Int?, scrollBackTo: Date? = nil) throws -> [String: Any] {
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
        let visible = TeamsParse.chatMessages(node)
        if visible.isEmpty {
            ax.forget("chatMessages")
            throw TeamsError(code: .nothingVisible, hint: "Chat đang mở nhưng chưa đọc được tin nào. Thử lại; nếu vẫn lỗi, chạy diagnose.",
                             detail: "nodes=\(node.nodeCount)")
        }
        let chatName = TeamsParse.chatTitle(fromWindowTitle: winTitle)
        var all = visible
        var scrolls = 0
        var reachedTarget = false
        let target = scrollBackTo ?? (date?.lowercased() == "today" ? Calendar.current.startOfDay(for: Date()) : nil)
        if let target {
            (all, scrolls, reachedTarget) = scrollBack(container: container, initial: visible, to: target)
        }
        var msgs: [TeamsParse.Message]
        if let target, scrollBackTo != nil {
            msgs = all.filter { (TeamsParse.headerDay($0.dateHeader) ?? target) >= target }
        } else {
            msgs = TeamsParse.filter(all, dateFilter: date)
        }
        // Lưu mọi tin đã thấy (không theo bộ lọc) để sau này hỏi lại không cần mở chat.
        MeetingStore.shared.saveTeamsMessages(chat: chatName, all.map {
            (day: TeamsParse.resolveDayHeader($0.dateHeader), time: $0.time, sender: $0.sender, text: $0.text)
        })
        if let l = limit, l > 0, msgs.count > l { msgs = Array(msgs.suffix(l)) }
        return [
            "chat": chatName,
            "saved": true,
            "message_count": msgs.count,
            "partial": target == nil || !reachedTarget,
            "scrolled": scrolls,
            "note": target == nil
                ? "Chỉ đọc phần đang hiện. Muốn đọc cả ngày, gọi lại với date='today' (app tự cuộn lên)."
                : (reachedTarget ? "Đã tự cuộn lên tới tin trước mốc ngày cần đọc." : "Đã cuộn hết mức cho phép mà chưa tới mốc ngày; có thể còn tin cũ hơn."),
            "messages": msgs.map { ["sender": $0.sender, "text": $0.text, "time": $0.time, "date": $0.dateHeader] },
        ]
    }

    /// Cuộn khung tin lên (AXScrollToVisible trên tin trên cùng) và gom tin cũ dần. Teams có thể bỏ
    /// tin dưới cùng khỏi AX khi cuộn → gom cộng dồn, không chỉ lấy ảnh chụp cuối.
    private static func scrollBack(container: AXUIElement, initial: [TeamsParse.Message], to day: Date,
                                   budget: TimeInterval = 10) -> ([TeamsParse.Message], Int, Bool) {
        guard let t = ax.target("chatMessages"), let m = t.item else { return (initial, 0, false) }
        func key(_ x: TeamsParse.Message) -> String { x.dateHeader + "|" + x.sender + "|" + x.text }
        func older(_ ms: [TeamsParse.Message]) -> Bool {
            ms.contains { (TeamsParse.headerDay($0.dateHeader) ?? day) < day }
        }
        var acc = initial
        var seen = Set(initial.map(key))
        var scrolls = 0
        let end = Date().addingTimeInterval(budget)
        while !older(acc), Date() < end, scrolls < 20 {
            let hits = ax.search(from: container, match: m, limits: t.search ?? .search,
                                 prune: Set(t.prune ?? []), stopAfter: 1).hits
            guard let top = hits.first, ax.perform(top.element, "AXScrollToVisible") else { break }
            scrolls += 1
            Thread.sleep(forTimeInterval: 0.7)
            let (node, _) = ax.snapshot(container, limits: t.snapshot ?? .snapshot)
            let now = TeamsParse.chatMessages(node)
            // Tin mới thấy ở phía trên (trước tin đầu tiên đã biết) → thêm vào đầu danh sách.
            let fresh = now.prefix(while: { !seen.contains(key($0)) })
            if fresh.isEmpty { break }   // không tải thêm → đã tới đầu cuộc chat
            acc = Array(fresh) + acc
            fresh.forEach { seen.insert(key($0)) }
        }
        let back = scrolls > 0 ? scrollToBottom(container: container, newest: initial.last.map(key), key: key) : true
        DiagLog.write("teams", "scrollBack scrolls=\(scrolls) msgs=\(acc.count) reached=\(older(acc)) bottom=\(back)")
        return (acc, scrolls, older(acc))
    }

    /// Đọc xong thì cuộn về tin mới nhất như lúc đầu (người dùng muốn; và "Mark as unread" bấm trên tin cuối).
    /// Lặp AXScrollToVisible trên tin dưới cùng đang có cho tới khi tin mới nhất lúc đầu hiện lại.
    private static func scrollToBottom(container: AXUIElement, newest: String?,
                                       key: (TeamsParse.Message) -> String) -> Bool {
        guard let t = ax.target("chatMessages"), let m = t.item else { return false }
        for _ in 0..<25 {
            let (node, _) = ax.snapshot(container, limits: t.snapshot ?? .snapshot)
            if let n = newest, TeamsParse.chatMessages(node).last.map(key) == n { return true }
            let hits = ax.search(from: container, match: m, limits: t.search ?? .search,
                                 prune: Set(t.prune ?? [])).hits
            guard let bottom = hits.last, ax.perform(bottom.element, "AXScrollToVisible") else { return false }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    // MARK: Mở chat khác, đọc, trả lại trạng thái

    /// Người dùng đồng ý (2026-12-01) cho bot tự mở chat để đọc. Các bước:
    /// 1. Tìm dòng chat ở sidebar khớp `query` (chỉ các dòng đang hiện).
    /// 2. AXPress dòng đó (Teams ở nền vẫn được, không chiếm chuột/bàn phím), chờ tiêu đề cửa sổ đổi.
    /// 3. Đọc như readChat (tự lưu vào teams_messages).
    /// 4. Nếu chat đó đang unread: AXShowMenu trên tin cuối → menu item "Mark as unread".
    /// 5. Mở lại chat người dùng đang xem trước đó.
    /// Không gõ, không gửi, không xoá. Người gửi vẫn có thể thấy "Seen" (Teams gửi khi mở chat).
    // MARK: trả lại focus
    //
    // AXPress/AXShowMenu trên Teams (Chromium) làm Teams tự nhảy lên trước và lấy bàn phím.
    // Người dùng chọn (2026-12-01): để Teams ở trên suốt lúc đọc (kéo lên/hạ xuống mỗi chat
    // khó chịu hơn), chỉ trả lại app đang dùng một lần khi đọc xong.
    // Chỉ dùng trên hàng đợi AX tuần tự của socket server.
    nonisolated(unsafe) private static var userApp: NSRunningApplication?

    private static func rememberUserApp() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != ax.locators.bundleId { userApp = front }
    }

    private static func giveBackFocus() {
        guard let app = userApp, !app.isTerminated else { return }
        Thread.sleep(forTimeInterval: 0.15)   // Teams kích hoạt cửa sổ hơi trễ sau thao tác
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ax.locators.bundleId else { return }
        DispatchQueue.main.async {
            if app == NSRunningApplication.current { NSApp.activate(ignoringOtherApps: true) }
            else { app.activate(options: []) }
        }
    }

    static func openAndReadChat(_ query: String, date: String?, limit: Int?, keepUnread: Bool) throws -> [String: Any] {
        rememberUserApp()
        defer { giveBackFocus() }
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

    /// "Hôm nay / từ hôm qua có tin gì cần quan tâm": mở lần lượt MỌI chat có tin cuối từ ngày
    /// `since` trở đi (sidebar xếp theo tin mới nhất nên dừng ở dòng cũ hơn đầu tiên; hết dòng
    /// đang hiện mà vẫn trong khoảng thì cuộn danh sách để Teams vẽ thêm). Mỗi lượt gọi chạy tối
    /// đa ~30 s (giữ AX queue không quá lâu); còn chat chưa đọc thì trả `done: false` + `remaining`,
    /// bộ não gọi lại với `skip` = các chat đã đọc. Chỉ mở lại chat người dùng ở lượt cuối.
    static func readChatsSince(_ since: String?, skip: Set<String>, includeMuted: Bool) throws -> [String: Any] {
        // Lượt đầu (skip rỗng) ghi nhớ app đang dùng; chỉ trả lại khi đọc xong hết (out["done"]).
        if skip.isEmpty { rememberUserApp() }
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app), let wa = ax.webArea(of: win) else {
            throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams. Nhờ người dùng mở cửa sổ Teams (không thu nhỏ).")
        }
        let now = Date()
        let sinceDay = TeamsParse.sinceDay(since, now: now)
        // Chat người dùng đang xem: lượt đầu ghi nhớ, lượt sau lấy lại từ UserDefaults.
        let prevKey = "deskbuddy.readSince.prevChat"
        if skip.isEmpty { UserDefaults.standard.set(TeamsParse.chatTitle(fromWindowTitle: ax.title(win)), forKey: prevKey) }
        let prevChat = UserDefaults.standard.string(forKey: prevKey) ?? ""

        // 1. Gom các dòng trong khoảng thời gian (cuộn thêm nếu cần, tối đa 8 lần).
        var candidates: [(title: String, type: String, flags: [String], day: Date)] = []
        var seenTitles = Set<String>()
        var reachedOlder = false
        for _ in 0..<8 {
            let rows = chatRows(under: wa)
            if rows.isEmpty { break }
            var added = 0
            for r in rows where !seenTitles.contains(r.item.title) {
                seenTitles.insert(r.item.title)
                guard let d = TeamsParse.chatRowDay(r.item.time, now: now) else { continue }
                if d < sinceDay { reachedOlder = true; continue }
                if !includeMuted, r.item.flags.contains("Muted") { continue }
                candidates.append((r.item.title, r.item.type, r.item.flags, d)); added += 1
            }
            if reachedOlder || added == 0 { break }
            // Cuộn: đưa dòng cuối vào tầm nhìn để Teams vẽ thêm dòng.
            guard let last = rows.last else { break }
            ax.perform(last.element, "AXScrollToVisible")
            Thread.sleep(forTimeInterval: 0.4)
        }
        guard !seenTitles.isEmpty else {
            throw TeamsError(code: .wrongTab, hint: "Không thấy danh sách chat. Nhờ người dùng chọn tab Chat ở thanh bên trái Teams.")
        }
        let todo = candidates.filter { !skip.contains($0.title) }
        DiagLog.write("teams", "readSince candidates=\(candidates.count) todo=\(todo.count) skip=\(skip.count)")

        // 2. Đọc lần lượt trong ngân sách thời gian.
        var chats: [[String: Any]] = []
        let budgetEnd = Date().addingTimeInterval(30)
        var remaining: [String] = []
        for c in todo {
            if Date() > budgetEnd { remaining.append(c.title); continue }
            let wasUnread = c.flags.contains("Unread message")
            var entry: [String: Any] = ["chat": c.title, "type": c.type, "unread": wasUnread,
                                        "last_message_day": TeamsParse.isoDay(c.day)]
            if TeamsParse.chatTitle(fromWindowTitle: ax.title(win)) != c.title {
                guard let el = findRow(c.title, under: wa), press(el), waitForChat(c.title, win: win) else {
                    entry["error"] = "không mở được (có thể đã trôi khỏi danh sách)"; chats.append(entry); continue
                }
                ax.forget("chatMessages")
                Thread.sleep(forTimeInterval: 0.6)
            }
            var res = try? readChat(date: nil, limit: nil, scrollBackTo: sinceDay)
            if res == nil { Thread.sleep(forTimeInterval: 0.6); ax.forget("chatMessages"); res = try? readChat(date: nil, limit: nil, scrollBackTo: sinceDay) }
            entry["messages"] = res?["messages"] ?? [Any]()
            if wasUnread { entry["marked_unread"] = markLastMessageUnread(win: win, wa: wa) }
            chats.append(entry)
        }

        // 3. Lượt cuối: trả về chat người dùng đang xem.
        var out: [String: Any] = ["partial": true, "since": TeamsParse.isoDay(sinceDay),
                                  "chats_in_range": candidates.count, "read_this_call": chats.count, "chats": chats]
        if remaining.isEmpty {
            if !prevChat.isEmpty, TeamsParse.chatTitle(fromWindowTitle: ax.title(win)) != prevChat,
               let el = findRow(prevChat, under: wa) {
                out["restored_previous_chat"] = press(el) && waitForChat(prevChat, win: win)
                ax.forget("chatMessages")
            }
            out["done"] = true
            giveBackFocus()
        } else {
            out["done"] = false
            out["remaining"] = remaining
            out["next"] = "Gọi lại read_teams_today với cùng since và skip = mọi chat đã đọc (kể cả các lượt trước)."
        }
        if !reachedOlder { out["list_may_be_incomplete"] = "Đã cuộn hết mức cho phép mà vẫn chưa tới tin cũ hơn \(TeamsParse.isoDay(sinceDay))." }
        let nowRead = chats.filter { ($0["marked_unread"] as? Bool) == false }.compactMap { $0["chat"] as? String }
        if !nowRead.isEmpty { out["now_marked_read"] = nowRead }
        out["note"] = "Mỗi chat chỉ đọc phần tin đang hiện. Đã lưu vào get_saved_chat."
        return out
    }

    private static func findRow(_ title: String, under wa: AXUIElement) -> AXUIElement? {
        chatRows(under: wa).first(where: { $0.item.title == title })?.element
    }

    private static func chatRows(under wa: AXUIElement) -> [(item: TeamsParse.ChatListItem, element: AXUIElement)] {
        guard let t = ax.target("chatRow"), let m = t.item else { return [] }
        let root = ax.locate("chatList", under: wa) ?? wa
        // Dòng chat nằm trong dòng mục ("Favorites", "Chats", …) → đi vào dòng nào không phải chat.
        let r = ax.search(from: root, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? []),
                          descendInto: { TeamsParse.parseChatRow($0.text) == nil })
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
        var cur = ""
        while Date() < end {
            cur = TeamsParse.chatTitle(fromWindowTitle: ax.title(win))
            if cur == title { return true }
            // Tên dòng nhóm bị rút gọn ("Bui, An, +8") có thể khác tiêu đề cửa sổ một chút.
            if !cur.isEmpty, title.count >= 4, cur.contains(title) || title.contains(cur), cur.count >= 4 { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        // Không ghi tên chat vào log (bộ chẩn đoán mặc định không chứa nội dung).
        DiagLog.write("teams", "open chat timeout wantLen=\(title.count) gotLen=\(cur.count) winParts=\(ax.title(win).components(separatedBy: " | ").count)")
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

    // MARK: tự mở Calendar và đọc nhiều tuần
    //
    // Người dùng đồng ý (2026-12-01): hỏi lịch thì app tự bấm nút Calendar ở thanh bên trái,
    // xem theo tuần, bấm "Go to next/previous week" để đọc đủ khoảng ngày (hỏi cả tháng = 4–6 tuần,
    // không dùng Month vì Teams gom "+3 more"), rồi bấm "Go to today" và quay lại tab cũ.

    /// Đọc lịch trong [from, to]. Nếu tab Calendar đang mở và khoảng nằm trong tuần đang hiện thì
    /// chỉ đọc; ngược lại tự mở Calendar. Lịch đọc được đều lưu (get_saved_calendar, nhắc họp).
    static func calendar(date: String?, from: String?, to: String?) throws -> [String: Any] {
        let cal = isoCalendar()
        let today = cal.startOfDay(for: Date())
        func day(_ s: String?) -> Date? {
            guard let s = s?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
            if s == "today" { return today }
            if s == "tomorrow" { return cal.date(byAdding: .day, value: 1, to: today) }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            return f.date(from: s).map { cal.startOfDay(for: $0) }
        }
        var start = day(from) ?? day(date)
        var end = day(to) ?? (from == nil ? day(date) : nil)
        if start == nil && end == nil {
            // Không nói ngày → tuần này.
            start = cal.dateInterval(of: .weekOfYear, for: today)?.start
            end = start.flatMap { cal.date(byAdding: .day, value: 6, to: $0) }
        }
        let s = start ?? end!, e = max(end ?? start!, s)
        // Khoảng tối đa 8 tuần mỗi lần.
        let e2 = min(e, cal.date(byAdding: .day, value: 55, to: s) ?? e)
        return try readCalendarRange(from: s, to: e2, dateFilter: (from == nil && to == nil) ? date : nil)
    }

    private static func isoCalendar() -> Calendar {
        var c = Calendar(identifier: .iso8601); c.timeZone = .current; return c   // tuần bắt đầu thứ 2 như Teams
    }

    private static func readCalendarRange(from: Date, to: Date, dateFilter: String?) throws -> [String: Any] {
        let (app, _) = try ax.teamsApp()
        guard let win = ax.mainWindow(app), let wa = ax.webArea(of: win) else {
            throw TeamsError(code: .windowNotFound, hint: "Không thấy cửa sổ Teams. Nhờ người dùng mở cửa sổ Teams (không thu nhỏ).")
        }
        let cal = isoCalendar()
        let fromISO = TeamsParse.isoDay(from), toISO = TeamsParse.isoDay(to)
        var byKey: [String: [String: Any]] = [:]
        func visible() -> [[String: Any]] {
            (try? listCalendar(date: nil))?["events"] as? [[String: Any]] ?? []
        }
        func merge(_ evs: [[String: Any]]) {
            for e in evs {
                let k = [e["date_iso"], e["start"], e["title"]].map { "\($0 ?? "")" }.joined(separator: "|")
                byKey[k] = e
            }
        }
        func weekEnd(_ ws: Date) -> Date { cal.date(byAdding: .day, value: 6, to: ws) ?? ws }
        func inWeek(_ evs: [[String: Any]], _ ws: Date) -> Bool {
            let a = TeamsParse.isoDay(ws), b = TeamsParse.isoDay(weekEnd(ws))
            return evs.contains { ($0["date_iso"] as? String).map { $0 >= a && $0 <= b } ?? false }
        }
        /// Chờ Teams vẽ xong tuần `ws` (diag 233157: đọc ngay sau khi chuyển tuần chỉ thấy 1 sự kiện
        /// cũ, và bấm "Go to today"/"Chat" lúc đang tải bị bỏ qua). nil = hết giờ mà chưa thấy tuần đó.
        func waitWeek(_ ws: Date, timeout: TimeInterval = 6) -> [[String: Any]]? {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if inWeek(visible(), ws) {
                    Thread.sleep(forTimeInterval: 0.7)   // để các sự kiện còn lại kịp vẽ
                    return visible()
                }
                Thread.sleep(forTimeInterval: 0.4)
            }
            return nil
        }
        /// Bấm "today"/"next"/"previous" tới khi thấy tuần `ws` (thử lại một lần).
        func go(_ which: String, to ws: Date) -> [[String: Any]]? {
            for _ in 0..<2 {
                guard let b = navButton(which, under: wa) else { return nil }
                _ = pressAndWait(b, wa: wa)
                if let evs = waitWeek(ws) { return evs }
                if which != "today" { return nil }   // next/previous: không bấm lại kẻo nhảy quá tuần
            }
            return nil
        }

        let prevTab = ax.title(win).components(separatedBy: " | ").first ?? ""
        let farWeeks = abs(cal.dateComponents([.weekOfYear], from: Date(), to: from).weekOfYear ?? 0)
        if farWeeks > 12 {
            throw TeamsError(code: .nothingVisible, hint: "Khoảng ngày cách hôm nay hơn 12 tuần: dùng get_saved_calendar.")
        }
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: Date())?.start ?? from
        let fromWeek = cal.dateInterval(of: .weekOfYear, for: from)?.start ?? from
        let toWeek = cal.dateInterval(of: .weekOfYear, for: to)?.start ?? to
        var opened = false
        var weeksRead = 0
        var navFailed = false
        var emptyWeeks: [String] = []

        // 1. Tab Calendar đang mở đúng tuần cần đọc (một tuần) → chỉ đọc, không bấm gì.
        let shown = prevTab == "Calendar" ? visible() : []
        if fromWeek == toWeek, inWeek(shown, fromWeek) {
            merge(shown); weeksRead = 1
        } else {
            if prevTab != "Calendar" {
                guard let b = railButton("Calendar", under: wa), press(b) else {
                    throw TeamsError(code: .wrongTab, hint: "Không bấm được nút Calendar của Teams. Dùng get_saved_calendar.")
                }
                opened = true
                _ = waitUntil(8) { ax.title(win).hasPrefix("Calendar") && navButton("next", under: wa) != nil }
            }
            // 2. Neo về tuần hiện tại, rồi lùi/tiến tới tuần đầu.
            var current = go("today", to: thisWeek)
            var ws = thisWeek
            while !navFailed, ws != fromWeek {
                let forward = ws < fromWeek
                guard navButton(forward ? "next" : "previous", under: wa) != nil else { navFailed = true; break }
                ws = cal.date(byAdding: .weekOfYear, value: forward ? 1 : -1, to: ws) ?? fromWeek
                // nil cũng có thể là tuần trống (không sự kiện) → vẫn đi tiếp.
                current = go(forward ? "next" : "previous", to: ws)
            }
            // 3. Đọc từng tuần tới tuần cuối (tối đa 8).
            while weeksRead < 8 {
                let evs = current ?? waitWeek(ws, timeout: 2) ?? []
                if evs.isEmpty || !inWeek(evs, ws) { emptyWeeks.append(TeamsParse.isoDay(ws)) }
                merge(evs.filter { inWeek([$0], ws) || $0["date_iso"] == nil })
                weeksRead += 1
                if ws >= toWeek { break }
                ws = cal.date(byAdding: .weekOfYear, value: 1, to: ws) ?? toWeek
                guard navButton("next", under: wa) != nil else { navFailed = true; break }
                current = go("next", to: ws)
            }
            // 4. Trả lại: về hôm nay, rồi về tab cũ (kiểm tra, thử lại một lần).
            if fromWeek != thisWeek || toWeek != thisWeek || opened { _ = go("today", to: thisWeek) }
            if opened, !prevTab.isEmpty {
                for _ in 0..<2 {
                    guard let b = railButton(prevTab, under: wa) else { break }
                    _ = press(b)
                    if waitUntil(4, { ax.title(win).hasPrefix(prevTab) }) { break }
                }
            }
        }
        var events = byKey.values.filter {
            guard let d = $0["date_iso"] as? String else { return true }
            return d >= fromISO && d <= toISO
        }
        if let f = dateFilter, !f.isEmpty, f.lowercased() != "today", f.lowercased() != "tomorrow",
           f.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) == nil {
            events = events.filter { ($0["date"] as? String)?.contains(f) ?? false }
        }
        events.sort { a, b in
            let ka = "\(a["date_iso"] ?? "")\(a["start"] ?? "")", kb = "\(b["date_iso"] ?? "")\(b["start"] ?? "")"
            return ka < kb
        }
        if events.isEmpty && byKey.isEmpty {
            throw TeamsError(code: .wrongTab, hint: "Không đọc được lịch Teams. Dùng get_saved_calendar (báo kèm saved_at).")
        }
        DiagLog.write("teams", "calendar range weeks=\(weeksRead) opened=\(opened) navFailed=\(navFailed) empty=\(emptyWeeks.count) events=\(events.count) backTab=\(ax.title(win).hasPrefix(prevTab))")
        var out: [String: Any] = ["from": fromISO, "to": toISO, "count": events.count, "events": events,
                                  "saved": true, "partial": navFailed]
        if opened { out["note"] = "Đã tự mở tab Calendar của Teams, đọc xong và quay lại tab cũ." }
        if navFailed { out["warning"] = "Không chuyển tuần được hết; có thể thiếu một phần khoảng ngày." }
        if !emptyWeeks.isEmpty { out["weeks_without_events"] = emptyWeeks }
        return out
    }

    private static func railButton(_ name: String, under wa: AXUIElement) -> AXUIElement? {
        guard let t = ax.target("railButton"), let m = t.item else { return nil }
        return ax.search(from: wa, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? []))
            .hits.first(where: { $0.attrs.title == name || $0.attrs.desc == name })?.element
    }

    /// "next" / "previous" / "today" → nút "Go to … week/day" trên thanh công cụ Calendar.
    private static func navButton(_ which: String, under wa: AXUIElement) -> AXUIElement? {
        guard let t = ax.target("calendarNav"), let m = t.item else { return nil }
        return ax.search(from: wa, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? []))
            .hits.first(where: { ($0.attrs.title + " " + $0.attrs.desc).lowercased().contains("go to " + which) })?.element
    }

    private static func navLabel(_ wa: AXUIElement) -> String {
        guard let t = ax.target("calendarNav"), let m = t.item else { return "" }
        return ax.search(from: wa, match: m, limits: t.search ?? .search, prune: Set(t.prune ?? []))
            .hits.map { $0.attrs.title.isEmpty ? $0.attrs.desc : $0.attrs.title }.joined(separator: "|")
    }

    /// Bấm nút điều hướng và chờ nhãn tuần đổi (nhãn next/previous chứa khoảng ngày).
    private static func pressAndWait(_ el: AXUIElement, wa: AXUIElement) -> Bool {
        let before = navLabel(wa)
        guard press(el) else { return false }
        if waitUntil(3, { navLabel(wa) != before }) { Thread.sleep(forTimeInterval: 0.5); return true }
        // "Go to today" khi đang ở tuần này: nhãn không đổi, vẫn coi là được.
        return true
    }

    private static func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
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
