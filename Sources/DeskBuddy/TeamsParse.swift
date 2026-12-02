import Foundation

// MARK: - Parser Teams thuần trên AXNode (test được bằng fixture JSON, không cần Teams)
//
// DECISIONS §4: tên người trong Teams có dạng "Họ, Tên" → KHÔNG tách sender/text
// bằng ", ". Sender, thời gian, nội dung lấy từ các node con riêng. Danh sách
// trong Teams ảo hoá → kết quả luôn `partial`.

enum TeamsParse {

    // MARK: Chat messages

    struct Message: Equatable {
        var sender: String
        var text: String
        var time: String
        var dateHeader: String
    }

    /// Đọc tin nhắn từ container chat. `dateFilter`: nil = tất cả, "today", hoặc chuỗi con của tiêu đề ngày.
    static func chatMessages(_ container: AXNode, dateFilter: String? = nil) -> [Message] {
        var out: [Message] = []
        var header = ""
        container.walk { n, path in
            if path.isEmpty { return true }
            let a = n.attrs
            if a.role == "AXHeading", a.subrole != "AXApplicationGroup" {
                let t = a.text
                if let m = messageFromByHeading(t) {
                    out.append(Message(sender: m.sender, text: m.text, time: "", dateHeader: header))
                } else if !t.isEmpty, t.count <= 60 {
                    header = t
                }
                return false
            }
            if a.subrole == "AXApplicationGroup" {
                if let m = messageFromGroup(n) {
                    out.append(Message(sender: m.sender, text: m.text, time: m.time, dateHeader: header))
                }
                return false
            }
            return true
        }
        return filter(out, dateFilter: dateFilter)
    }

    static func filter(_ out: [Message], dateFilter: String?) -> [Message] {
        guard let f = dateFilter?.lowercased(), !f.isEmpty else { return out }
        return out.filter { m in
            let h = m.dateHeader.lowercased()
            if f == "today" { return h.isEmpty || h == "today" || h == "hôm nay" }
            return h.contains(f)
        }
    }

    /// Kiểu chat 1-1/nhóm: heading "nội dung… by Họ, Tên". Tách theo " by " CUỐI.
    static func messageFromByHeading(_ t: String) -> (sender: String, text: String)? {
        guard let r = t.range(of: " by ", options: .backwards) else { return nil }
        let text = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        let sender = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !sender.isEmpty, sender.count <= 80 else { return nil }
        return (sender, text.hasSuffix("...") ? String(text.dropLast(3)) + "…" : text)
    }

    /// Kiểu message group: sender = AXStaticText đầu tiên, time = node subrole AXTimeGroup,
    /// text = phần còn lại (từ chữ của group bỏ sender/time, hoặc ghép các text con).
    static func messageFromGroup(_ g: AXNode) -> (sender: String, text: String, time: String)? {
        var texts: [String] = []
        var time = ""
        g.walk { n, path in
            if path.isEmpty { return true }
            if n.attrs.subrole == "AXTimeGroup" {
                if time.isEmpty { time = n.attrs.desc.isEmpty ? n.attrs.text : n.attrs.desc }
                return false
            }
            if n.attrs.role == "AXStaticText" {
                let t = n.attrs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { texts.append(t) }
                return false
            }
            return true
        }
        guard let sender = texts.first else { return nil }
        var body = g.attrs.text
        if !body.isEmpty {
            if body.hasPrefix(sender) { body = String(body.dropFirst(sender.count)) }
            body = cleanTrailing(body)
        }
        if body.isEmpty {
            body = texts.dropFirst().filter { $0 != time }.joined(separator: " ")
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        return (sender, body, time)
    }

    static func cleanTrailing(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("Guest ") { t = String(t.dropFirst(6)) }
        for p in [#" Today at \d{1,2}:\d{2}( [AP]M)?\.?.*$"#,
                  #" \d{1,2} \w+ \d{4} \d{1,2}:\d{2}\.?.*$"#,
                  #" \d+ \w+ reactions?\..*$"#] {
            if let r = t.range(of: p, options: .regularExpression) { t = String(t[..<r.lowerBound]) }
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Chat list

    struct ChatListItem: Equatable {
        var type: String
        var title: String
        var time: String
        var flags: [String]
        var presence: String?
    }

    static let chatTypes = ["Meeting chat", "Group chat", "Chat"]
    static let chatFlags = ["Muted", "Has pinned messages", "Unread message", "Everyone at mention",
                            "Meeting in progress", "Draft"]
    /// Tiền tố đứng TRƯỚC loại chat: Teams mới ghi "Unread message Group chat X 16:00",
    /// dòng trong mục Favorites ghi "Favorites Channel X …".
    static let chatRowPrefixes = ["Unread message", "Favorites"]
    static let presenceWords = ["Available", "Away", "Offline", "In a meeting", "Busy",
                                "Do not disturb", "Be right back", "Presenting"]

    static func chatList(_ container: AXNode, filter: String? = nil, limit: Int? = nil) -> [ChatListItem] {
        var rows: [String] = []
        container.walk { n, _ in
            if n.attrs.role == "AXRow" || n.attrs.subrole == "AXOutlineRow" {
                // Dòng mục ("Chats", "Favorites", …) chứa các dòng chat bên trong → đi tiếp vào trong.
                let t = n.attrs.text
                if parseChatRow(t) != nil { rows.append(t); return false }
                return true
            }
            return true
        }
        var out: [ChatListItem] = []
        for r in rows {
            guard var item = parseChatRow(r) else { continue }
            if let f = filter, !f.isEmpty, item.type.lowercased() != f.lowercased() { continue }
            item.title = item.title.trimmingCharacters(in: .whitespaces)
            out.append(item)
            if let l = limit, out.count >= l { break }
        }
        return out
    }

    /// "{type} {title} {flags…} {presence?} {time}" — không tách title theo dấu phẩy.
    static func parseChatRow(_ s: String) -> ChatListItem? {
        guard s != "See more" else { return nil }
        var rest = s
        var leadFlags: [String] = []
        var stripped = true
        while stripped {
            stripped = false
            for p in chatRowPrefixes where rest.hasPrefix(p + " ") {
                if p == "Unread message" { leadFlags.append(p) }
                rest = String(rest.dropFirst(p.count + 1)); stripped = true
            }
        }
        var type = ""
        for t in chatTypes where rest.hasPrefix(t + " ") {
            type = t; rest = String(rest.dropFirst(t.count + 1)); break
        }
        guard !type.isEmpty else { return nil }
        var time = ""
        if let r = rest.range(of: #" (\d{1,2}:\d{2}( [AP]M)?|\d{1,2}/\d{1,2}(/\d{2,4})?|Yesterday|Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)$"#,
                              options: .regularExpression) {
            time = String(rest[r]).trimmingCharacters(in: .whitespaces)
            rest = String(rest[..<r.lowerBound])
        }
        var flags: [String] = leadFlags
        for f in chatFlags where !flags.contains(f) && rest.contains(" " + f) {
            flags.append(f)
            rest = rest.replacingOccurrences(of: " " + f, with: "")
        }
        var presence: String?
        for p in presenceWords where rest.hasSuffix(" " + p) {
            presence = p; rest = String(rest.dropLast(p.count + 1)); break
        }
        let title = rest.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return ChatListItem(type: type, title: title, time: time, flags: flags, presence: presence)
    }

    // MARK: Calendar

    struct CalendarEvent: Equatable {
        var title: String
        var start: String
        var end: String
        var date: String
        var organizer: String?
        var status: String?
        var flags: [String]
    }

    static let calendarStatuses = ["Tentative", "Accepted", "Declined", "None", "Busy", "Free",
                                   "Working elsewhere", "Out of office", "Organizer", "Not responded"]

    /// "Title, 14:30 to 15:30, Monday, November 30, 2026, By La, Vy, Tentative, Exception to recurring event"
    /// Neo theo cụm "giờ to giờ, Thứ, Tháng ngày, năm" → title có dấu phẩy vẫn đúng,
    /// organizer "La, Vy" không bị tách (lấy tới trạng thái/flag đầu tiên).
    static func parseCalendarButton(_ s: String) -> CalendarEvent? {
        let time = #"\d{1,2}[:.]\d{2}(?: ?[AaPp][Mm])?"#
        let pattern = "^(.+?), (\(time)) to (\(time)), (\\w+), (\\w+ \\d{1,2}), (\\d{4})(?:, (.*))?$"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func g(_ i: Int) -> String {
            guard let r = Range(m.range(at: i), in: s) else { return "" }
            return String(s[r])
        }
        var ev = CalendarEvent(title: g(1), start: g(2), end: g(3), date: "\(g(5)), \(g(6))",
                               organizer: nil, status: nil, flags: [])
        let rest = g(7)
        guard !rest.isEmpty else { return ev }
        let parts = rest.components(separatedBy: ", ")
        var i = 0
        while i < parts.count {
            let p = parts[i]
            if p.hasPrefix("By ") {
                var name = [String(p.dropFirst(3))]
                var j = i + 1
                while j < parts.count, !calendarStatuses.contains(parts[j]), !isCalendarFlag(parts[j]) {
                    name.append(parts[j]); j += 1
                }
                ev.organizer = name.joined(separator: ", ")
                i = j
                continue
            }
            if calendarStatuses.contains(p) { ev.status = p } else if !p.isEmpty { ev.flags.append(p) }
            i += 1
        }
        return ev
    }

    /// "November 30, 2026" → ngày (giờ địa phương). Bộ não hay tự tính thứ sai, nên tool
    /// trả sẵn ngày ISO + thứ.
    static func calendarDay(_ date: String, tz: TimeZone = .current) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "MMMM d, yyyy"
        return f.date(from: date)
    }

    static func isoDay(_ d: Date, tz: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// Thứ kiểu Việt: "Thứ 2"…"Thứ 7", "Chủ nhật".
    static func weekdayVi(_ d: Date, tz: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let w = cal.component(.weekday, from: d)   // 1 = CN
        return w == 1 ? "Chủ nhật" : "Thứ \(w)"
    }

    /// Ngày + "14:30" / "14.30" / "9:00 AM" → thời điểm (giờ địa phương).
    static func eventTime(day: Date, time: String, tz: TimeZone = .current) -> Date? {
        let t = time.trimmingCharacters(in: .whitespaces).uppercased().replacingOccurrences(of: ".", with: ":")
        guard let m = t.range(of: #"^(\d{1,2}):(\d{2}) ?(AM|PM)?$"#, options: .regularExpression) else { return nil }
        let s = String(t[m])
        let digits = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard digits.count >= 2 else { return nil }
        var h = digits[0]
        if s.hasSuffix("PM"), h < 12 { h += 12 }
        if s.hasSuffix("AM"), h == 12 { h = 0 }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.date(bySettingHour: h, minute: digits[1], second: 0, of: day)
    }

    /// Sự kiện không cần nhắc: đã từ chối / huỷ.
    static func isSkippableEvent(title: String, status: String?, flags: [String]) -> Bool {
        if status == "Declined" { return true }
        let l = (title + " " + flags.joined(separator: " ")).lowercased()
        return l.hasPrefix("canceled") || l.hasPrefix("cancelled") || l.contains(" canceled") || l.contains(" cancelled")
    }

    /// Tiêu đề ngày trong chat ("Today", "Yesterday", "Hôm nay", "") → yyyy-MM-dd; khác giữ nguyên
    /// (ví dụ "November 30"). Để tin lưu hôm nay không thành "Today" sai vào ngày mai.
    /// Ngày (đầu ngày) của tiêu đề ngày trong khung tin: "" / "Today" = hôm nay, "Yesterday",
    /// thứ trong tuần, "30/11", "November 30", "Sunday, November 30", "November 30, 2025". nil = không hiểu.
    static func headerDay(_ h: String, now: Date = Date(), tz: TimeZone = .current) -> Date? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let today = cal.startOfDay(for: now)
        let s = h.trimmingCharacters(in: .whitespaces)
        let l = s.lowercased()
        if l.isEmpty || l == "today" || l == "hôm nay" { return today }
        if l == "hôm qua" { return cal.date(byAdding: .day, value: -1, to: today) }
        if let d = chatRowDay(s, now: now, tz: tz) { return d }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
        var body = s
        if let c = body.firstIndex(of: ","), ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
            .contains(body[..<c].lowercased()) {
            body = String(body[body.index(after: c)...]).trimmingCharacters(in: .whitespaces)
        }
        for fmt in ["MMMM d, yyyy", "MMMM d yyyy", "d MMMM yyyy"] {
            f.dateFormat = fmt
            if let d = f.date(from: body) { return cal.startOfDay(for: d) }
        }
        for fmt in ["MMMM d", "d MMMM"] {
            f.dateFormat = fmt
            if let d = f.date(from: body) {
                var c = cal.dateComponents([.month, .day], from: d); c.year = cal.component(.year, from: today)
                guard var date = cal.date(from: c) else { continue }
                if date > today, let prev = cal.date(byAdding: .year, value: -1, to: date) { date = prev }
                return date
            }
        }
        return nil
    }

    static func resolveDayHeader(_ h: String, now: Date = Date(), tz: TimeZone = .current) -> String {
        let l = h.trimmingCharacters(in: .whitespaces).lowercased()
        if l.isEmpty || l == "today" || l == "hôm nay" { return isoDay(now, tz: tz) }
        if l == "yesterday" || l == "hôm qua" { return isoDay(now.addingTimeInterval(-86_400), tz: tz) }
        return h
    }

    /// Giờ ở sidebar chat: "15:51" / "3:51 PM" = hôm nay; "Yesterday", "30/11", "Monday" = ngày khác.
    static func isTodayChatTime(_ t: String) -> Bool {
        t.range(of: #"^\d{1,2}:\d{2}( [AP]M)?$"#, options: .regularExpression) != nil
    }

    /// Ngày (đầu ngày) của tin cuối theo chữ ở sidebar. Thứ trong tuần = lần gần nhất trong 7 ngày qua.
    /// "d/M" hay "M/d" theo thứ tự ngày/tháng của locale máy. nil = không hiểu.
    static func chatRowDay(_ t: String, now: Date = Date(), tz: TimeZone = .current, locale: Locale = .current) -> Date? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let today = cal.startOfDay(for: now)
        let s = t.trimmingCharacters(in: .whitespaces)
        if isTodayChatTime(s) { return today }
        if s.lowercased() == "yesterday" { return cal.date(byAdding: .day, value: -1, to: today) }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let w = names.firstIndex(of: s.lowercased()) {
            let cur = cal.component(.weekday, from: today) - 1
            var back = (cur - w + 7) % 7
            if back == 0 { back = 7 }
            return cal.date(byAdding: .day, value: -back, to: today)
        }
        let parts = s.split(separator: "/").compactMap { Int($0) }
        if parts.count >= 2 {
            let fmt = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: locale) ?? "d/M"
            let dayFirst = (fmt.firstIndex(of: "d") ?? fmt.startIndex) < (fmt.firstIndex(of: "M") ?? fmt.endIndex)
            let (d, m) = dayFirst ? (parts[0], parts[1]) : (parts[1], parts[0])
            var y = parts.count >= 3 ? parts[2] : cal.component(.year, from: today)
            if y < 100 { y += 2000 }
            guard var date = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
            if parts.count < 3, date > today, let prev = cal.date(byAdding: .year, value: -1, to: date) { date = prev }
            return date
        }
        return nil
    }

    /// since: nil/"today", "yesterday", "week" (7 ngày), "yyyy-MM-dd" → đầu ngày.
    static func sinceDay(_ since: String?, now: Date = Date(), tz: TimeZone = .current) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let today = cal.startOfDay(for: now)
        switch since?.lowercased().trimmingCharacters(in: .whitespaces) ?? "today" {
        case "", "today": return today
        case "yesterday": return cal.date(byAdding: .day, value: -1, to: today) ?? today
        case "week": return cal.date(byAdding: .day, value: -6, to: today) ?? today
        case let s:
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyy-MM-dd"
            return f.date(from: s).map { cal.startOfDay(for: $0) } ?? today
        }
    }

    static func isCalendarFlag(_ p: String) -> Bool {
        let l = p.lowercased()
        return l.contains("recurring") || l.contains("meeting") || l.contains("event")
            || l.contains("teams") || l.contains("online") || l.contains("canceled") || l.contains("cancelled")
    }

    // MARK: Captions

    struct CaptionRow: Equatable {
        var speaker: String?
        var text: String
        /// path tới phần tử dòng trong container (để lấy AXUIElement làm id).
        var path: [Int]
    }

    /// Vai trò nút bấm trong khung phụ đề (menu "Closed captions overflow menu", "Hide live captions"):
    /// không phải chữ phụ đề.
    static let captionControlRoles: Set<String> = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton"]

    /// Đọc các dòng phụ đề đang hiện.
    /// Lớp chứa dòng = nút (sâu ≤ 4 dưới container, trong ảnh chụp đã giới hạn) có nhiều con nhất
    /// là nhóm (không phải lá) có chữ. Teams 26304: container "Live Captions" có 2 con
    /// (vùng phụ đề + thanh nút), dòng nằm sâu 3 lớp (`fui-ChatMessageCompact__body`, mỗi dòng
    /// 2 StaticText tên + chữ). Bản cũ chỉ bóc lớp một con nên gộp cả khung thành 1 dòng.
    /// Không tìm được lớp nào → bóc lớp một con như cũ. Dòng không có tên kế thừa dòng trên.
    static func captionRows(_ container: AXNode) -> [CaptionRow] {
        func hasText(_ n: AXNode) -> Bool {
            var found = false
            n.walk { c, _ in
                if found || captionControlRoles.contains(c.attrs.role) { return false }
                if !c.attrs.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   c.attrs.role == "AXStaticText" || c.children.isEmpty { found = true; return false }
                return true
            }
            return found
        }
        func score(_ n: AXNode) -> Int {
            n.children.filter { !$0.children.isEmpty && !captionControlRoles.contains($0.attrs.role) && hasText($0) }.count
        }
        var level = container
        var levelPath: [Int] = []
        var best = (score: 0, path: [Int]())
        container.walk { n, path in
            if captionControlRoles.contains(n.attrs.role) { return false }
            let sc = score(n)
            if sc > best.score { best = (sc, path) }   // bằng điểm → giữ lớp nông hơn (pre-order)
            return path.count < 4
        }
        if best.score > 0, let n = container.node(at: best.path) {
            level = n; levelPath = best.path
        } else {
            for _ in 0..<3 {
                guard level.children.count == 1, !level.children[0].children.isEmpty else { break }
                level = level.children[0]; levelPath.append(0)
            }
        }
        var out: [CaptionRow] = []
        var lastSpeaker: String?
        for (i, row) in level.children.enumerated() {
            var texts: [String] = []
            if captionControlRoles.contains(row.attrs.role) { continue }
            row.walk { n, path in
                if path.isEmpty { return true }
                if captionControlRoles.contains(n.attrs.role) { return false }
                let t = n.attrs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if n.attrs.role == "AXStaticText" || (n.children.isEmpty && !t.isEmpty) {
                    if !t.isEmpty, texts.last != t { texts.append(t) }
                    return false
                }
                return true
            }
            if texts.isEmpty {
                let t = row.attrs.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { texts = [t] }
            }
            guard !texts.isEmpty else { continue }
            let speaker: String?
            let text: String
            if texts.count >= 2, texts[0].count <= 80 {
                speaker = texts[0]
                text = texts.dropFirst().joined(separator: " ")
            } else {
                speaker = lastSpeaker
                text = texts.joined(separator: " ")
            }
            lastSpeaker = speaker
            out.append(CaptionRow(speaker: speaker, text: text, path: levelPath + [i]))
        }
        return out
    }

    // MARK: Window title

    /// "Chat | Họ, Tên | Microsoft Teams" → "Họ, Tên".
    /// "Chat | X | Microsoft Teams" (bản cũ) hoặc "Chat | X" (Teams 26304+) → "X".
    static func chatTitle(fromWindowTitle t: String) -> String {
        var parts = t.components(separatedBy: " | ")
        if parts.count >= 2, parts.last?.contains("Microsoft Teams") == true { parts.removeLast() }
        if parts.count >= 2 { parts.removeFirst() }   // tên tab: "Chat"
        return parts.joined(separator: " | ").trimmingCharacters(in: .whitespaces)
    }

    /// Tên cuộc họp từ tiêu đề cửa sổ: bỏ hậu tố " | Microsoft Teams".
    static func meetingTitle(fromWindowTitle t: String) -> String {
        var s = t
        for suffix in [" | Microsoft Teams", " - Microsoft Teams"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count))
        }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Teams Meeting" : s
    }
}
