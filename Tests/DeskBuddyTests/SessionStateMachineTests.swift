import XCTest
@testable import DeskBuddy

final class SessionStateMachineTests: XCTestCase {
    private let now: Double = 1_000_000_000_000  // ms epoch cố định

    func testIdleStatus() {
        let s = SessionStateMachine.state(rawStatus: "idle", hookWaiting: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .idle)
    }

    func testBusyStatusIsWorking() {
        let s = SessionStateMachine.state(rawStatus: "busy", hookWaiting: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .working)
    }

    func testUnknownStatusFallsBackToIdle() {
        let s = SessionStateMachine.state(rawStatus: "something", hookWaiting: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .idle)
    }

    func testNilStatusFallsBackToIdle() {
        let s = SessionStateMachine.state(rawStatus: nil, hookWaiting: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .idle)
    }

    // Nguồn chính = status của Claude Code. "waiting" → chờ user.
    func testWaitingStatusIsWaitingForUser() {
        let s = SessionStateMachine.state(rawStatus: "waiting", hookWaiting: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .waitingForUser)
    }

    // Hook báo chờ user SỚM hơn status (vd idle_prompt khi status còn idle) → vẫn chờ user.
    func testHookWaitingWhileIdleIsWaiting() {
        let s = SessionStateMachine.state(rawStatus: "idle", hookWaiting: true, updatedAt: now, now: now)
        XCTAssertEqual(s, .waitingForUser)
    }

    // busy LUÔN thắng cờ hook — session đang chạy thật, không treo như bug TTL cũ.
    func testBusyBeatsHookWaiting() {
        let s = SessionStateMachine.state(rawStatus: "busy", hookWaiting: true, updatedAt: now, now: now)
        XCTAssertEqual(s, .working)
    }

    // Lý do chờ: hook phân biệt permission/input; không hook thì suy từ waitingFor.
    func testWaitingReasonFromHook() {
        XCTAssertEqual(SessionStateMachine.waitingReason(hookKind: .permission, waitingFor: nil),
                       "needs your permission")
        XCTAssertEqual(SessionStateMachine.waitingReason(hookKind: .input, waitingFor: nil),
                       "waiting for your input")
    }

    func testWaitingReasonFromSessionFileWhenNoHook() {
        // waitingFor="input needed" (giá trị thật Claude ghi) → chờ input.
        XCTAssertEqual(SessionStateMachine.waitingReason(hookKind: nil, waitingFor: "input needed"),
                       "waiting for your input")
        // waitingFor nhắc permission → xin quyền.
        XCTAssertEqual(SessionStateMachine.waitingReason(hookKind: nil, waitingFor: "permission to run"),
                       "needs your permission")
        // thiếu cả hai → mặc định input.
        XCTAssertEqual(SessionStateMachine.waitingReason(hookKind: nil, waitingFor: nil),
                       "waiting for your input")
    }

    func testBusyBecomesStaleAfterThreshold() {
        let old = now - (SessionStateMachine.staleThreshold * 1000) - 60_000  // quá ngưỡng 1 phút
        let s = SessionStateMachine.state(rawStatus: "busy", hookWaiting: false, updatedAt: old, now: now)
        XCTAssertEqual(s, .stale)
    }

    func testBusyNotStaleWithinThreshold() {
        let recent = now - 60_000  // 1 phút trước
        let s = SessionStateMachine.state(rawStatus: "busy", hookWaiting: false, updatedAt: recent, now: now)
        XCTAssertEqual(s, .working)
    }

    func testIdleNeverStale() {
        let old = now - (SessionStateMachine.staleThreshold * 1000) - 999_999
        let s = SessionStateMachine.state(rawStatus: "idle", hookWaiting: false, updatedAt: old, now: now)
        XCTAssertEqual(s, .idle)
    }

    // MARK: - mood gộp

    private func session(_ state: SessionState) -> SessionInfo {
        SessionInfo(sessionId: UUID().uuidString, pid: 1, name: "x", state: state,
                    cwd: "/a/b", entrypoint: "cli", title: nil,
                    updatedAt: now, startedAt: now, messagingSocketPath: nil, waitingMessage: nil)
    }

    func testMoodEmpty() {
        XCTAssertEqual(SessionStateMachine.mood(for: []), .noSession)
    }

    func testMoodAttentionBeatsEverything() {
        let m = SessionStateMachine.mood(for: [session(.working), session(.waitingForUser), session(.idle)])
        XCTAssertEqual(m, .attention)
    }

    func testMoodErrorWhenStaleNoWaiting() {
        let m = SessionStateMachine.mood(for: [session(.idle), session(.stale)])
        XCTAssertEqual(m, .error)
    }

    func testMoodWorking() {
        let m = SessionStateMachine.mood(for: [session(.idle), session(.working)])
        XCTAssertEqual(m, .working)
    }

    func testMoodIdleWhenAllIdle() {
        let m = SessionStateMachine.mood(for: [session(.idle), session(.idle)])
        XCTAssertEqual(m, .idle)
    }
}

/// Phiên của bộ não (cwd = ~/.deskbuddy/workspace) không được đếm như một session thường.
final class BrainExclusionTests: XCTestCase {
    func testExcludedCwd() {
        let ws = "/Users/me/.deskbuddy/workspace"
        XCTAssertTrue(StatusMonitor.isExcludedCwd(ws, excluded: [ws]))
        XCTAssertTrue(StatusMonitor.isExcludedCwd(ws + "/", excluded: [ws]))
        XCTAssertFalse(StatusMonitor.isExcludedCwd("/Users/me/sdf/crs_review", excluded: [ws]))
        XCTAssertFalse(StatusMonitor.isExcludedCwd(nil, excluded: [ws]))
        XCTAssertFalse(StatusMonitor.isExcludedCwd(ws, excluded: []))
    }
}
