import XCTest
@testable import DeskBuddy

final class ChatApprovalTests: XCTestCase {
    @MainActor
    private func waitForCard(_ approval: ChatApproval) async throws -> UUID {
        let deadline = ContinuousClock.now + .seconds(2)
        while approval.pending == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try XCTUnwrap(approval.pending?.id)
    }

    @MainActor
    func testOnlyCurrentCardCanApproveOnce() async throws {
        let approval = ChatApproval()
        let first = Task { await approval.ask("A", detail: "D", preview: "payload", action: "OK") }
        let id = try await waitForCard(approval)
        XCTAssertEqual(approval.pending?.preview, "payload")
        let concurrent = await approval.ask("B", detail: "", action: "OK")
        XCTAssertFalse(concurrent)
        approval.decide(id, allow: true)
        approval.decide(id, allow: false)
        let allowed = await first.value
        XCTAssertTrue(allowed)
        XCTAssertNil(approval.pending)
        let second = Task { await approval.ask("C", detail: "", action: "OK") }
        let next = try await waitForCard(approval)
        approval.decide(id, allow: true)
        XCTAssertEqual(approval.pending?.id, next)
        approval.cancel()
        let result = await second.value
        XCTAssertFalse(result)
        XCTAssertNil(approval.pending)
    }

    @MainActor
    func testCancelledTaskDismissesCard() async throws {
        let approval = ChatApproval()
        let task = Task { await approval.ask("A", detail: "", action: "OK") }
        _ = try await waitForCard(approval)
        task.cancel()
        let allowed = await task.value
        XCTAssertFalse(allowed)
        XCTAssertNil(approval.pending)
    }
}
