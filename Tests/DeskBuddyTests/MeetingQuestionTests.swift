import XCTest
@testable import DeskBuddy

final class MeetingQuestionTests: XCTestCase {
    func testRecentLinesKeepsWindowInOrder() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MeetingStore(databaseURL: dir.appendingPathComponent("db"))
        let now = Date()
        let id = store.createMeeting(title: "Sync", startedAt: now.addingTimeInterval(-900), calendarEventId: nil)
        for (ago, who, text) in [(800.0, "Lan", "cũ quá"), (200.0, "Lan", "chào mọi người"), (60.0, "Minh", "CoT ơi, khi nào xong?")] {
            store.insertLine(MeetingLine(meetingId: id, startTs: now.addingTimeInterval(-ago),
                                         endTs: now.addingTimeInterval(-ago + 5), speaker: who, text: text))
        }
        let lines = store.recentLines(meetingId: id, since: now.addingTimeInterval(-300))
        XCTAssertEqual(lines.map { $0.text }, ["chào mọi người", "CoT ơi, khi nào xong?"])
        XCTAssertEqual(lines.last?.speaker, "Minh")
    }

    func testSideContextHiddenFromBubble() {
        let s = BrainSession.nowStamp() + "\n" + BrainSession.sideContextOpen + "\nCâu hỏi: abc\n"
            + BrainSession.sideContextClose + "\ntrả lời giùm anh"
        XCTAssertEqual(BrainSession.stripNowStamp(s), "trả lời giùm anh")
    }
}
