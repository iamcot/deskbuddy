import XCTest
@testable import DeskBuddy

final class LocalTurnTraceTests: XCTestCase {
    @MainActor
    func testTraceSeparatesSelectionFromFilter() async throws {
        let trace = LocalTurnTrace(model: "qwen3:30b-instruct", skills: [.tasks], historyCount: 2)
        let proposal = LocalCall(name: "list_tasks", arguments: [:])
        trace.advance(.selection)
        trace.call(proposal, effective: false)
        trace.advance(.validation)
        let call = proposal.normalized()
        trace.call(call, effective: true)
        let result = #"[{"title":"secret1","status":"skipped"},{"title":"secret2","status":"active"}]"#
        trace.taskRows(result)
        let rows = try LocalAgent.activeRows(result)
        XCTAssertEqual(rows.count, 1)
        trace.finish(.success)
        XCTAssertTrue(trace.report.contains("Đề xuất · list_tasks · mặc định"))
        XCTAssertTrue(trace.report.contains("Sau kiểm tra · list_tasks · active"))
        XCTAssertTrue(trace.report.contains("active=1, skipped=1, done=0"))
        XCTAssertFalse(trace.report.contains("secret"))
    }

    @MainActor
    func testNoRawArgumentsAndFinalStateIsStable() async {
        let trace = LocalTurnTrace(model: "secret", skills: [.reminder], historyCount: 0)
        trace.call(LocalCall(name: "add_task", arguments: ["title":"secret"]), effective: true)
        trace.call(LocalCall(name: "secret", arguments: [:]), effective: false)
        trace.call(LocalCall(name: "list_tasks", arguments: ["status":"secret"]), effective: false)
        trace.advance(.approval)
        trace.finish(.declined)
        let snapshot = trace.report
        trace.finish(.success)
        XCTAssertEqual(snapshot, trace.report)
        XCTAssertTrue(snapshot.contains("Không duyệt"))
        XCTAssertFalse(snapshot.contains("secret"))
    }
}

extension LocalTurnTraceTests {
    @MainActor
    func testHistoryUpdatesInPlaceAndRetainsRecentTurns() async {
        let history = LocalTraceHistory(limit: 2)
        var latest = ""
        history.onChange = { [weak history] in latest = history?.text ?? "" }
        let first = LocalTurnTrace(model: "secret", skills: [], historyCount: 1)
        history.add(first)
        XCTAssertTrue(latest.contains("Lượt 1 ·"))
        first.advance(.selection)
        XCTAssertTrue(latest.contains("Đang chạy · Model chọn tool"))
        first.catalog(49)
        XCTAssertTrue(latest.contains("Danh sách MCP · 49 tool"))
        first.finish(.success)
        XCTAssertFalse(latest.contains("Đang chạy"))
        XCTAssertFalse(latest.contains("secret"))
        let completed = latest
        let second = LocalTurnTrace(model: "secret", skills: [], historyCount: 2)
        history.add(second)
        second.finish(.cancelled)
        XCTAssertTrue(latest.hasPrefix(completed + "\n\n"))
        XCTAssertTrue(latest.contains("Đã hủy"))
        XCTAssertEqual(latest.components(separatedBy: "Lượt 2 ·").count, 2)
        history.onChange = nil
        history.add(LocalTurnTrace(model: "secret", skills: [], historyCount: 3))
        XCTAssertFalse(history.text.contains("Lượt 1 ·"))
        XCTAssertTrue(history.text.contains("Lượt 2 ·"))
        XCTAssertTrue(history.text.contains("Lượt 3 ·"))
    }
}
