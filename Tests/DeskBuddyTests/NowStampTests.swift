import XCTest
@testable import DeskBuddy

/// Bộ não cần giờ địa phương + offset trong mỗi tin để đặt deadline đúng múi giờ.
final class NowStampTests: XCTestCase {
    func testStampHasLocalOffsetAndZone() {
        let tz = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let d = ISO8601DateFormatter().date(from: "2026-12-01T14:54:00Z")!
        XCTAssertEqual(BrainSession.nowStamp(d, tz: tz), "[now 2026-12-01T21:54:00+07:00 Tue Asia/Ho_Chi_Minh]")
    }

    func testStripStamp() {
        XCTAssertEqual(BrainSession.stripNowStamp("[now 2026-12-01T21:54:00+07:00 Tue Asia/Ho_Chi_Minh]\nnhắc tôi 5h chiều mai"),
                       "nhắc tôi 5h chiều mai")
        XCTAssertEqual(BrainSession.stripNowStamp("[not a stamp] hi"), "[not a stamp] hi")
    }

    func testToolHint() {
        XCTAssertTrue(BrainSession.toolHint(for: "hôm nay có chat gì tôi cần quan tâm ko ?")?.contains("read_teams_today(since: \"today\")") ?? false)
        XCTAssertTrue(BrainSession.toolHint(for: "tuần này có meeting nào quan trọng ko")?.contains("list_teams_calendar") ?? false)
        XCTAssertTrue(BrainSession.toolHint(for: "đọc chat với Vy giúp")?.contains("read_teams_chat") ?? false)
        XCTAssertNil(BrainSession.toolHint(for: "viết giúp tôi một hàm swift"))
        // Lệnh app tự sinh không được gợi ý lịch (bộ não từng gọi list_teams_calendar khi bấm Catch up).
        XCTAssertNil(BrainSession.toolHint(for: BrainSession.catchupPrompt(meetingId: 32)))
        XCTAssertNil(BrainSession.toolHint(for: "[meeting-summary] Cuộc họp #32 vừa kết thúc."))
        XCTAssertTrue(BrainSession.catchupPrompt(meetingId: 32).contains("get_transcript(meeting_id: 32"))
        let s = BrainSession.nowStamp(hint: "x")
        XCTAssertEqual(BrainSession.stripNowStamp(s + "\nhello"), "hello")
    }
}
