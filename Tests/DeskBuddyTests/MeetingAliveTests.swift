import XCTest
@testable import DeskBuddy

/// Đang ghi mà mở chat Teams: cửa sổ họp đổi tiêu đề thành "Chat | <tên họp>" và
/// không còn khớp "cửa sổ cuộc họp" → trước đây dừng ghi sau 10s (diag 20261201-215617).
final class MeetingAliveTests: XCTestCase {
    func testMeetingWindowPresent() {
        XCTAssertTrue(MeetingMonitor.meetingAlive(recordingTitle: "Sprint Planning", meetingWindowCount: 1, windows: []))
    }

    func testChatOpenedInsideMeetingWindow() {
        let wins = [(title: "Chat | Teams meeting", floating: false)]
        XCTAssertTrue(MeetingMonitor.meetingAlive(recordingTitle: "Teams Meeting", meetingWindowCount: 0, windows: wins))
    }

    func testCompactMeetingViewFloating() {
        let wins = [(title: "Chat | Dirk & SDF-VN", floating: false), (title: "", floating: true)]
        XCTAssertTrue(MeetingMonitor.meetingAlive(recordingTitle: "Sprint Planning", meetingWindowCount: 0, windows: wins))
    }

    func testMeetingEnded() {
        let wins = [(title: "Chat | Dirk & SDF-VN", floating: false)]
        XCTAssertFalse(MeetingMonitor.meetingAlive(recordingTitle: "Sprint Planning", meetingWindowCount: 0, windows: wins))
        XCTAssertFalse(MeetingMonitor.meetingAlive(recordingTitle: "Sprint Planning", meetingWindowCount: 0, windows: []))
    }

    func testShortTitleIgnored() {
        let wins = [(title: "Calendar", floating: false)]
        XCTAssertFalse(MeetingMonitor.meetingAlive(recordingTitle: "a", meetingWindowCount: 0, windows: wins))
    }
}
