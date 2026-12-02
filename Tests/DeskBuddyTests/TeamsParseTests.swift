import XCTest
@testable import DeskBuddy

/// Parser Teams trên AXNode. Fixture dựng theo định dạng quan sát từ ax-dump thật;
/// khi có snapshot thật (Chẩn đoán > Developer > Snapshot Teams AX) thì thêm vào đây.
final class TeamsParseTests: XCTestCase {
    func testByHeadingKeepsCommaInName() {
        let c = AXNode.make("AXGroup", children: [
            .make("AXHeading", title: "Today"),
            .make("AXHeading", title: "Ok, mai mình gửi by Nguyen, Van An"),
            .make("AXHeading", title: "Nhớ review PR by La, Vy"),
        ])
        let m = TeamsParse.chatMessages(c)
        XCTAssertEqual(m.count, 2)
        XCTAssertEqual(m[0].sender, "Nguyen, Van An")
        XCTAssertEqual(m[0].text, "Ok, mai mình gửi")
        XCTAssertEqual(m[1].sender, "La, Vy")
        XCTAssertEqual(m[1].dateHeader, "Today")
    }

    func testGroupMessageUsesChildNodes() {
        let g = AXNode.make("AXGroup", subrole: "AXApplicationGroup",
                            title: "La, Vy Deploy xong rồi nha Today at 10:42.",
                            children: [
                                .make("AXStaticText", value: "La, Vy"),
                                .make("AXGroup", subrole: "AXTimeGroup", desc: "10:42"),
                                .make("AXStaticText", value: "Deploy xong rồi nha"),
                            ])
        let m = TeamsParse.chatMessages(.make("AXGroup", children: [g]))
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0].sender, "La, Vy")
        XCTAssertEqual(m[0].text, "Deploy xong rồi nha")
        XCTAssertEqual(m[0].time, "10:42")
    }

    func testDateFilter() {
        let c = AXNode.make("AXGroup", children: [
            .make("AXHeading", title: "November 30"),
            .make("AXHeading", title: "cũ by A, B"),
            .make("AXHeading", title: "Today"),
            .make("AXHeading", title: "mới by A, B"),
        ])
        XCTAssertEqual(TeamsParse.chatMessages(c, dateFilter: "today").map { $0.text }, ["mới"])
        XCTAssertEqual(TeamsParse.chatMessages(c, dateFilter: "november").map { $0.text }, ["cũ"])
    }

    func testChatRowParse() {
        let r = TeamsParse.parseChatRow("Chat Nguyen, Van An Unread message Available 15:51")
        XCTAssertEqual(r?.type, "Chat")
        XCTAssertEqual(r?.title, "Nguyen, Van An")
        XCTAssertEqual(r?.flags, ["Unread message"])
        XCTAssertEqual(r?.presence, "Available")
        XCTAssertEqual(r?.time, "15:51")
        XCTAssertEqual(TeamsParse.parseChatRow("Meeting chat Team Bún - Backlog Refinement Muted 30/11")?.title,
                       "Team Bún - Backlog Refinement")
        XCTAssertNil(TeamsParse.parseChatRow("See more"))
        // Teams mới: "Unread message" đứng trước loại chat; dòng mục không phải chat.
        let u = TeamsParse.parseChatRow("Unread message Group chat Dirk & SDF-VN 17:32")
        XCTAssertEqual(u?.type, "Group chat")
        XCTAssertEqual(u?.title, "Dirk & SDF-VN")
        XCTAssertEqual(u?.flags, ["Unread message"])
        XCTAssertEqual(u?.time, "17:32")
        XCTAssertEqual(TeamsParse.parseChatRow("Unread message Meeting chat UoM MGMT - regular sync Has pinned messages 23:00")?.title,
                       "UoM MGMT - regular sync")
        XCTAssertEqual(TeamsParse.parseChatRow("Group chat SDF team chat Draft 30/11")?.title, "SDF team chat")
        XCTAssertNil(TeamsParse.parseChatRow("Chats"))
        XCTAssertNil(TeamsParse.parseChatRow("Favorites Channel SCT Development 27/11"))
    }

    func testCalendarOrganizerNotSplit() {
        let e = TeamsParse.parseCalendarButton(
            "Team Bún - Backlog Refinement, 14:30 to 15:30, Monday, November 30, 2026, By La, Vy, Tentative, Exception to recurring event")
        XCTAssertEqual(e?.title, "Team Bún - Backlog Refinement")
        XCTAssertEqual(e?.start, "14:30")
        XCTAssertEqual(e?.end, "15:30")
        XCTAssertEqual(e?.date, "November 30, 2026")
        XCTAssertEqual(e?.organizer, "La, Vy")
        XCTAssertEqual(e?.status, "Tentative")
        XCTAssertEqual(e?.flags, ["Exception to recurring event"])
    }

    func testCalendarTitleWithCommaAndAMPM() {
        let e = TeamsParse.parseCalendarButton("Sync, weekly, 9:00 AM to 9:30 AM, Tuesday, December 1, 2026, Accepted")
        XCTAssertEqual(e?.title, "Sync, weekly")
        XCTAssertEqual(e?.start, "9:00 AM")
        XCTAssertEqual(e?.status, "Accepted")
        XCTAssertNil(e?.organizer)
    }

    func testCaptionRowsUnwrapAndInheritSpeaker() {
        let rows = AXNode.make("AXGroup", children: [
            .make("AXGroup", children: [.make("AXStaticText", value: "La, Vy"), .make("AXStaticText", value: "Hello everyone")]),
            .make("AXGroup", children: [.make("AXStaticText", value: "and welcome")]),
            .make("AXGroup", children: [.make("AXStaticText", value: "Tran, Binh"), .make("AXStaticText", value: "Yes.")]),
        ])
        let wrapped = AXNode.make("AXGroup", desc: "Live Captions", children: [rows])
        let r = TeamsParse.captionRows(wrapped)
        XCTAssertEqual(r.map { $0.speaker }, ["La, Vy", "La, Vy", "Tran, Binh"])
        XCTAssertEqual(r.map { $0.text }, ["Hello everyone", "and welcome", "Yes."])
        XCTAssertEqual(r[2].path, [0, 2])
    }

    /// Teams 26304 (gói chẩn đoán 2026-12-02): "Live Captions" có 2 con (vùng phụ đề + thanh nút),
    /// dòng nằm sâu 3 lớp, xen nhóm rỗng. Trước đây gộp cả khung thành 1 dòng + 1 dòng nút menu.
    func testCaptionRowsTeams26304Layout() {
        func row(_ who: String, _ say: String) -> AXNode {
            .make("AXGroup", domClasses: ["fui-ChatMessageCompact__body"], children: [
                .make("AXStaticText", value: who), .make("AXStaticText", value: say)])
        }
        let empty = AXNode.make("AXGroup", subrole: "AXEmptyGroup")
        let list = AXNode.make("AXGroup", children: [empty, empty, row("MR Room (Video)", "Câu một."),
                                                       empty, row("MR Room (Video)", "Câu hai."),
                                                       empty, row("Le, Long", "Câu ba.")])
        let pane = AXNode.make("AXGroup", children: [.make("AXGroup", children: [list])])
        let toolbar = AXNode.make("AXGroup", children: [
            .make("AXPopUpButton", title: "Closed captions overflow menu", desc: "Closed captions overflow menu"),
            .make("AXButton", title: "Hide live captions", desc: "Hide live captions")])
        let container = AXNode.make("AXGroup", title: "Live Captions", desc: "Live Captions", children: [pane, toolbar])
        let r = TeamsParse.captionRows(container)
        XCTAssertEqual(r.map { $0.speaker }, ["MR Room (Video)", "MR Room (Video)", "Le, Long"])
        XCTAssertEqual(r.map { $0.text }, ["Câu một.", "Câu hai.", "Câu ba."])
        XCTAssertEqual(r.map { $0.path }, [[0, 0, 0, 2], [0, 0, 0, 4], [0, 0, 0, 6]])
    }

    func testWindowTitles() {
        XCTAssertEqual(TeamsParse.chatTitle(fromWindowTitle: "Chat | La, Vy | Microsoft Teams"), "La, Vy")
        // Teams 26304+: không còn hậu tố "| Microsoft Teams"
        XCTAssertEqual(TeamsParse.chatTitle(fromWindowTitle: "Chat | Team Bún Sprint Daily"), "Team Bún Sprint Daily")
        XCTAssertEqual(TeamsParse.chatTitle(fromWindowTitle: "Chat | A | B | Microsoft Teams"), "A | B")
        XCTAssertEqual(TeamsParse.meetingTitle(fromWindowTitle: "Sprint review | Microsoft Teams"), "Sprint review")
    }

    func testCalendarWeekday() {
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let d = TeamsParse.calendarDay("December 3, 2026", tz: tz)!
        XCTAssertEqual(TeamsParse.isoDay(d, tz: tz), "2026-12-03")
        XCTAssertEqual(TeamsParse.weekdayVi(d, tz: tz), "Thứ 5")
        XCTAssertEqual(TeamsParse.weekdayVi(TeamsParse.calendarDay("December 1, 2026", tz: tz)!, tz: tz), "Thứ 3")
        XCTAssertEqual(TeamsParse.weekdayVi(TeamsParse.calendarDay("December 6, 2026", tz: tz)!, tz: tz), "Chủ nhật")
    }

    func testEventTime() {
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let day = TeamsParse.calendarDay("December 3, 2026", tz: tz)!
        let f = ISO8601DateFormatter(); f.timeZone = tz
        XCTAssertEqual(TeamsParse.eventTime(day: day, time: "14:30", tz: tz).map(f.string), "2026-12-03T14:30:00+07:00")
        XCTAssertEqual(TeamsParse.eventTime(day: day, time: "9:05 PM", tz: tz).map(f.string), "2026-12-03T21:05:00+07:00")
        XCTAssertEqual(TeamsParse.eventTime(day: day, time: "12:00 AM", tz: tz).map(f.string), "2026-12-03T00:00:00+07:00")
        XCTAssertNil(TeamsParse.eventTime(day: day, time: "all day", tz: tz))
    }

    func testSkippableEvents() {
        XCTAssertTrue(TeamsParse.isSkippableEvent(title: "Sync", status: "Declined", flags: []))
        XCTAssertTrue(TeamsParse.isSkippableEvent(title: "Canceled: Sync", status: nil, flags: []))
        XCTAssertFalse(TeamsParse.isSkippableEvent(title: "Team Bún Sprint Retro", status: "Tentative", flags: []))
    }

    func testResolveDayHeader() {
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let now = ISO8601DateFormatter().date(from: "2026-12-01T15:00:00Z")!   // 22:00 giờ VN
        XCTAssertEqual(TeamsParse.resolveDayHeader("Today", now: now, tz: tz), "2026-12-01")
        XCTAssertEqual(TeamsParse.resolveDayHeader("", now: now, tz: tz), "2026-12-01")
        XCTAssertEqual(TeamsParse.resolveDayHeader("Yesterday", now: now, tz: tz), "2026-11-30")
        XCTAssertEqual(TeamsParse.resolveDayHeader("November 28", now: now, tz: tz), "November 28")
    }

    func testChatRowDayAndSince() {
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let vi = Locale(identifier: "vi_VN")
        let now = ISO8601DateFormatter().date(from: "2026-12-01T15:00:00Z")!   // Thứ 3, 22:00 VN
        func day(_ t: String) -> String? { TeamsParse.chatRowDay(t, now: now, tz: tz, locale: vi).map { TeamsParse.isoDay($0, tz: tz) } }
        XCTAssertEqual(day("15:51"), "2026-12-01")
        XCTAssertEqual(day("Yesterday"), "2026-11-30")
        XCTAssertEqual(day("Saturday"), "2026-11-28")
        XCTAssertEqual(day("Tuesday"), "2026-11-24")
        XCTAssertEqual(day("28/11"), "2026-11-28")
        XCTAssertEqual(day("25/12"), "2025-12-25")
        XCTAssertNil(day("See more"))
        XCTAssertEqual(TeamsParse.isoDay(TeamsParse.sinceDay("yesterday", now: now, tz: tz), tz: tz), "2026-11-30")
        XCTAssertEqual(TeamsParse.isoDay(TeamsParse.sinceDay(nil, now: now, tz: tz), tz: tz), "2026-12-01")
    }

    func testTodayChatTime() {
        XCTAssertTrue(TeamsParse.isTodayChatTime("15:51"))
        XCTAssertTrue(TeamsParse.isTodayChatTime("3:51 PM"))
        XCTAssertFalse(TeamsParse.isTodayChatTime("Yesterday"))
        XCTAssertFalse(TeamsParse.isTodayChatTime("30/11"))
        XCTAssertFalse(TeamsParse.isTodayChatTime(""))
    }

    func testHeaderDay() {
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23))!
        func iso(_ d: Date?) -> String? { d.map { TeamsParse.isoDay($0, tz: tz) } }
        XCTAssertEqual(iso(TeamsParse.headerDay("", now: now, tz: tz)), "2026-12-01")
        XCTAssertEqual(iso(TeamsParse.headerDay("Today", now: now, tz: tz)), "2026-12-01")
        XCTAssertEqual(iso(TeamsParse.headerDay("Yesterday", now: now, tz: tz)), "2026-11-30")
        XCTAssertEqual(iso(TeamsParse.headerDay("November 28", now: now, tz: tz)), "2026-11-28")
        XCTAssertEqual(iso(TeamsParse.headerDay("Friday, November 28", now: now, tz: tz)), "2026-11-28")
        XCTAssertEqual(iso(TeamsParse.headerDay("December 25, 2025", now: now, tz: tz)), "2025-12-25")
        XCTAssertNil(TeamsParse.headerDay("Hello world", now: now, tz: tz))
    }
}
