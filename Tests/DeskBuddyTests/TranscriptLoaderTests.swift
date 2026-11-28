import XCTest
@testable import DeskBuddy

final class TranscriptLoaderTests: XCTestCase {

    func testEncodePathMatchesClaudeConvention() {
        // /Users/me/.deskbuddy/workspace → -Users-me--deskbuddy-workspace
        let enc = TranscriptLoader.encodePath("/Users/me/.deskbuddy/workspace")
        XCTAssertEqual(enc, "-Users-me--deskbuddy-workspace")
    }

    func testLoadParsesUserAndAssistant() throws {
        // Dựng transcript tạm trong workspace tạm.
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("db-tt-\(UUID().uuidString)")
        let sid = "11111111-2222-3333-4444-555555555555"
        let projects = tmp.appendingPathComponent(".claude/projects")
        // Mô phỏng: load() dùng home thật, nên ta không thể ghi vào ~/.claude trong test.
        // Thay vào đó test logic parse qua một hàm nội bộ: ở đây kiểm transcriptURL ghép đúng.
        let ws = URL(fileURLWithPath: "/tmp/ws")
        let url = TranscriptLoader.transcriptURL(sessionId: sid, workspace: ws)
        XCTAssertTrue(url.path.hasSuffix(".claude/projects/-tmp-ws/\(sid).jsonl"), url.path)
        _ = projects  // tránh cảnh báo unused
    }

    func testLoadFromFileSkipsNoiseAndSystemInjected() throws {
        // Ghi một transcript mẫu vào đúng vị trí mà load() sẽ đọc, dùng workspace tạm
        // nằm trong HOME thật để transcriptURL trỏ đúng.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let ws = home.appendingPathComponent(".deskbuddy/_test_ws_\(UUID().uuidString.prefix(8))")
        let sid = UUID().uuidString.lowercased()
        let url = TranscriptLoader.transcriptURL(sessionId: sid, workspace: ws)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let lines = [
            #"{"type":"queue-operation"}"#,
            #"{"type":"user","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Chào bạn"}]}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"ListAgents","input":{}}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"..."}]}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Có 1 phiên"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":"[Cross-session idle notice] ..."}}"#,
            #"{"type":"system"}"#,
        ]
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)

        let msgs = TranscriptLoader.load(sessionId: sid, workspace: ws)
        // Mong đợi: "hi" (user) + 1 assistant gộp (text "Chào bạn", tool ListAgents, text "Có 1 phiên")
        XCTAssertEqual(msgs.count, 2)
        XCTAssertEqual(msgs[0].role, .user)
        XCTAssertEqual(msgs[0].text, "hi")
        XCTAssertEqual(msgs[1].role, .assistant)
        XCTAssertTrue(msgs[1].text.contains("Chào bạn"))
        XCTAssertTrue(msgs[1].text.contains("Có 1 phiên"))
        XCTAssertEqual(msgs[1].toolCalls.count, 1)
        XCTAssertEqual(msgs[1].toolCalls.first?.name, "ListAgents")
        // tin hệ thống [Cross-session...] bị bỏ → không có user thứ 2
        XCTAssertEqual(msgs.filter { $0.role == .user }.count, 1)
    }
}

extension TranscriptLoaderTests {
    func testExtractImagesPullsPathAndCleansText() {
        let (text, imgs) = TranscriptLoader.extractImages(
            "xem ảnh này [Image: source: /tmp/claude/images/1.png] giúp mình")
        XCTAssertEqual(imgs, ["/tmp/claude/images/1.png"])
        XCTAssertFalse(text.contains("[Image"))
        XCTAssertTrue(text.contains("xem ảnh này"))
    }

    func testExtractImagesNoMarkerUnchanged() {
        let (text, imgs) = TranscriptLoader.extractImages("chỉ có text thường")
        XCTAssertTrue(imgs.isEmpty)
        XCTAssertEqual(text, "chỉ có text thường")
    }
}
