import XCTest
@testable import DeskBuddy

final class LocalJobsTests: XCTestCase {
    func testPromiseDoesNotBecomeCompletion() throws {
        let response = #"{"items":[{"topic":"Lan đã gửi báo cáo","line":1}]}"#
        let line = "Lan nhận gửi báo cáo vào thứ Sáu."
        var seen = Set<String>()
        let output = try SummaryJob.render(response, lines: [line], seen: &seen)
        XCTAssertTrue(try XCTUnwrap(output.first).contains(line))
        XCTAssertFalse(output.joined().contains("đã gửi"))
    }

    func testRestartAndRetry() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("db")
        do {
            let store = MeetingStore(databaseURL: url)
            XCTAssertTrue(store.prepareJobs())
            for _ in 0..<2 { XCTAssertTrue(store.enqueueJob(kind: "day", source: "2026-12-01")) }
            XCTAssertNotNil(store.nextJob())
            XCTAssertNil(store.nextJob())
        }
        let store = MeetingStore(databaseURL: url)
        XCTAssertTrue(store.prepareJobs())
        let resumed = try XCTUnwrap(store.nextJob())
        XCTAssertTrue(store.finishJob(resumed, outcome: .pause))
        XCTAssertEqual(store.nextJob()?.id, resumed.id)
        XCTAssertTrue(store.finishJob(resumed, outcome: .failure))
        XCTAssertNil(store.nextJob())
    }

    func testLongInputAndReferences() throws {
        let input = String(repeating: "Họp 📋 ", count: 5000)
        let parts = SummaryJob.chunks([input])
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertEqual(parts.flatMap { $0 }.joined(), input)
        var seen = Set<String>()
        let response = #"{"items":[{"topic":"Gửi báo cáo","line":1,"owner":"Lan","deadline":"thứ Sáu"}]}"#
        let lines = ["10:01 Lan: Tôi sẽ gửi báo cáo"]
        let first = try SummaryJob.render(response, lines: lines, seen: &seen)
        XCTAssertTrue(first[0].contains(lines[0]))
        XCTAssertFalse(first[0].contains("thứ Sáu"))
        XCTAssertTrue(try SummaryJob.render(response, lines: lines, seen: &seen).isEmpty)
        XCTAssertThrowsError(try SummaryJob.render(response, lines: [], seen: &seen))
    }
}
