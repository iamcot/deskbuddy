import XCTest
@testable import DeskBuddy

final class SessionStateMachineTests: XCTestCase {
    private let now: Double = 1_000_000_000_000  // ms epoch cố định

    func testIdleStatus() {
        let s = SessionStateMachine.state(rawStatus: "idle", isWaitingForPermission: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .idle)
    }

    func testBusyStatusIsWorking() {
        let s = SessionStateMachine.state(rawStatus: "busy", isWaitingForPermission: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .working)
    }

    func testUnknownStatusFallsBackToIdle() {
        let s = SessionStateMachine.state(rawStatus: "something", isWaitingForPermission: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .idle)
    }

    func testNilStatusFallsBackToIdle() {
        let s = SessionStateMachine.state(rawStatus: nil, isWaitingForPermission: false, updatedAt: now, now: now)
        XCTAssertEqual(s, .idle)
    }

    func testPermissionWaitingOverridesEverything() {
        let s = SessionStateMachine.state(rawStatus: "busy", isWaitingForPermission: true, updatedAt: now, now: now)
        XCTAssertEqual(s, .waitingForUser)
        let s2 = SessionStateMachine.state(rawStatus: "idle", isWaitingForPermission: true, updatedAt: now, now: now)
        XCTAssertEqual(s2, .waitingForUser)
    }

    func testBusyBecomesStaleAfterThreshold() {
        let old = now - (SessionStateMachine.staleThreshold * 1000) - 60_000  // quá ngưỡng 1 phút
        let s = SessionStateMachine.state(rawStatus: "busy", isWaitingForPermission: false, updatedAt: old, now: now)
        XCTAssertEqual(s, .stale)
    }

    func testBusyNotStaleWithinThreshold() {
        let recent = now - 60_000  // 1 phút trước
        let s = SessionStateMachine.state(rawStatus: "busy", isWaitingForPermission: false, updatedAt: recent, now: now)
        XCTAssertEqual(s, .working)
    }

    func testIdleNeverStale() {
        let old = now - (SessionStateMachine.staleThreshold * 1000) - 999_999
        let s = SessionStateMachine.state(rawStatus: "idle", isWaitingForPermission: false, updatedAt: old, now: now)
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
