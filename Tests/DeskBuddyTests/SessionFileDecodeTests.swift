import XCTest
@testable import DeskBuddy

final class SessionFileDecodeTests: XCTestCase {
    /// Dữ liệu thật quan sát từ ~/.claude/sessions/<pid>.json (Claude Code 2.1.332).
    func testDecodeRealSessionFile() throws {
        let json = """
        {
          "pid": 97711,
          "sessionId": "6fba3c63-beed-4c92-b94f-f77a8eb76f43",
          "cwd": "/Users/me/projects/cotlet",
          "startedAt": 1795765713763,
          "version": "2.1.332",
          "peerFeatures": ["notify_idle", "reply_across_default_dirs"],
          "kind": "interactive",
          "entrypoint": "cli",
          "name": "cotlet-32",
          "status": "busy",
          "updatedAt": 1795766408539,
          "messagingSocketPath": "/tmp/cc-socks/97711.sock"
        }
        """.data(using: .utf8)!
        let f = try JSONDecoder().decode(SessionFile.self, from: json)
        XCTAssertEqual(f.pid, 97711)
        XCTAssertEqual(f.status, "busy")
        XCTAssertEqual(f.name, "cotlet-32")
        XCTAssertEqual(f.cwd, "/Users/me/projects/cotlet")
        XCTAssertEqual(f.messagingSocketPath, "/tmp/cc-socks/97711.sock")
    }

    /// Session đang chờ user — Claude Code ghi status="waiting" + waitingFor (thật, 2.1.332).
    func testDecodeWaitingSession() throws {
        let json = #"{"pid": 95867, "status": "waiting", "waitingFor": "input needed", "sessionId": "a29421b6-f6f5-4935-9b8b-eacf7010c527"}"#.data(using: .utf8)!
        let f = try JSONDecoder().decode(SessionFile.self, from: json)
        XCTAssertEqual(f.status, "waiting")
        XCTAssertEqual(f.waitingFor, "input needed")
    }

    /// File thiếu nhiều field tuỳ chọn vẫn decode được.
    func testDecodeMinimal() throws {
        let json = #"{"pid": 42, "status": "idle"}"#.data(using: .utf8)!
        let f = try JSONDecoder().decode(SessionFile.self, from: json)
        XCTAssertEqual(f.pid, 42)
        XCTAssertEqual(f.status, "idle")
        XCTAssertNil(f.name)
        XCTAssertNil(f.waitingFor)
        XCTAssertNil(f.messagingSocketPath)
    }

    // MARK: - displayCwd

    func testDisplayCwdShortensToLastTwo() {
        let s = SessionInfo(sessionId: "x", pid: 1, name: "n", state: .idle,
                            cwd: "/a/b/c/d/e", entrypoint: "cli", title: nil,
                            updatedAt: 0, startedAt: 0, messagingSocketPath: nil, waitingMessage: nil)
        XCTAssertEqual(s.displayCwd, "…/d/e")
    }

    func testSessionKeyIsFirst8() {
        let s = SessionInfo(sessionId: "6fba3c63-beed-4c92", pid: 1, name: "n", state: .idle,
                            cwd: "/a", entrypoint: "cli", title: nil,
                            updatedAt: 0, startedAt: 0, messagingSocketPath: nil, waitingMessage: nil)
        XCTAssertEqual(s.sessionKey, "6fba3c63")
    }
}
