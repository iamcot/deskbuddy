import XCTest
@testable import DeskBuddy

final class BuddyRoutineTests: XCTestCase {
    func testUpcomingWindowAndCancellation() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func event(_ offset: Double, _ status: String? = nil) -> SavedCalendarEvent {
            SavedCalendarEvent(dateISO: "2027-01-15", weekday: "Fri", start: "09:00", end: "10:00",
                               startAt: now.addingTimeInterval(offset), endAt: nil, title: "Review",
                               organizer: nil, status: status, flags: [])
        }
        let events = [event(-10), event(0), event(30, "Declined"), event(60, "Cancelled"), event(900), event(901)]
        XCTAssertEqual(BuddyRoutine.upcoming(events, now: now), [event(900)])
    }

    func testProposalMatchAndDeadline() {
        let row = MeetingProposal(id: 1, meeting: 4, title: "Prepare demo", due: "Friday")
        XCTAssertTrue(row.matches(TaskItem.new(title: "prepare demo")))
        XCTAssertFalse(row.matches(TaskItem.new(title: "Review demo")))
        XCTAssertTrue(row.note.contains("Friday"))
    }
}
