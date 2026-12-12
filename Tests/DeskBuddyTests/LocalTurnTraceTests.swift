import XCTest
@testable import DeskBuddy

final class LocalTurnTraceTests: XCTestCase {
    @MainActor
    func testTraceSeparatesSelectionFromFilter() async throws {
        let trace = LocalTurnTrace(model: "qwen3:30b-instruct", skills: [.tasks], historyCount: 2)
        let proposal = LocalCall(name: "list_tasks", arguments: ["status": "skipped"])
        trace.advance(.selection)
        trace.call(proposal, effective: false)
        trace.advance(.validation)
        let call = LocalAgent.taskFilter(proposal, prompt: "Task chưa hoàn thành")
        trace.call(call, effective: true)
        let result = #"[{"title":"secret1","status":"skipped"},{"title":"secret2","status":"active"}]"#
        trace.taskRows(result)
        let rows = try LocalAgent.activeRows(result)
        XCTAssertEqual(rows.count, 1)
        trace.finish(.success)
        XCTAssertTrue(trace.report.contains("Đề xuất · list_tasks · skipped"))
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
