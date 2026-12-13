import XCTest
import SQLite3
@testable import DeskBuddy

final class ConversationTests: XCTestCase {
    private func fixture(conflict: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("inbox.db")
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let schema = "CREATE TABLE schema_version(version INTEGER PRIMARY KEY); INSERT INTO schema_version VALUES(4);"
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        if conflict {
            XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE chat_messages(old TEXT)", nil, nil, nil), SQLITE_OK)
        }
        return url
    }

    private func version(_ url: URL) -> Int32 {
        var db: OpaquePointer?
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close_v2(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT max(version) FROM schema_version", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else {
            XCTFail("Cannot read schema version: " + String(cString: sqlite3_errmsg(db)))
            return -1
        }
        return sqlite3_column_int(stmt, 0)
    }

    func testUpgradeBackupAndResume() throws {
        let url = try fixture()
        let call = ToolCall(name: "list_tasks", argSummary: "", status: .done, detail: .code("demo"))
        var reply = ChatMessage(role: .assistant, text: "Đã đọc", toolCalls: [call])
        reply.localModel = "qwen3:30b"
        let messages = [ChatMessage(role: .user, text: "Xin chào", imagePaths: ["a.png"]), reply]
        do {
            let store = MeetingStore(databaseURL: url)
            XCTAssertTrue(store.chatReady)
            XCTAssertTrue(store.saveChat([messages[0]], session: "chat", native: "abc"))
            XCTAssertTrue(store.saveChat([messages[1]], session: "chat", offset: 1))
            XCTAssertTrue(store.saveChat(messages, session: "chat", native: "abc"))
            XCTAssertEqual(store.chatHistory("chat"), messages)
            XCTAssertFalse(store.saveChat([ChatMessage(role: .user, text: "conflict")], session: "chat"))
            XCTAssertEqual(store.chatHistory("chat"), messages)
        }
        let reopened = MeetingStore(databaseURL: url)
        XCTAssertEqual(reopened.chatHistory("chat"), messages)
        XCTAssertNil(reopened.chatHistory("other"))
        reopened.deleteChat("chat")
        XCTAssertNil(reopened.chatHistory("chat"))
        let files = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: nil)
        let backups = files.filter { $0.lastPathComponent.hasPrefix("inbox-before-v5-") && $0.pathExtension == "db" }
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(version(backup), 4)
        let standalone = url.deletingLastPathComponent().appendingPathComponent("standalone.db")
        try FileManager.default.copyItem(at: backup, to: standalone)
        XCTAssertEqual(version(standalone), 4)
        XCTAssertEqual(Array(try Data(contentsOf: standalone)[18...19]), [1, 1])
        XCTAssertEqual(Array(try Data(contentsOf: url)[18...19]), [2, 2])
        XCTAssertEqual(version(url), 5)
    }

    func testRollbackOnTableConflict() throws {
        let url = try fixture(conflict: true)
        let store = MeetingStore(databaseURL: url)
        XCTAssertFalse(store.chatReady)
        XCTAssertEqual(version(url), 4)
    }

    func testContextKeepsWholeRecentPairs() throws {
        var failed = ChatMessage(role: .assistant, text: "error")
        failed.failed = true
        let messages = [ChatMessage(role: .user, text: "old"), ChatMessage(role: .assistant, text: "old"),
                        ChatMessage(role: .user, text: "bad"), failed,
                        ChatMessage(role: .user, text: "Lan"), ChatMessage(role: .assistant, text: "Thứ Sáu")]
        let history = LocalContext.history(messages, prompt: "?", budget: 160)
        XCTAssertEqual(history.compactMap { $0["content"] }, ["Lan", "Thứ Sáu"])
        XCTAssertTrue(LocalContext.history(messages, prompt: "?", budget: 30).isEmpty)
        let req = try OllamaClient(model: "qwen3:30b").request("?", streaming: true, history: history)
        let json = try JSONSerialization.jsonObject(with: XCTUnwrap(req.httpBody)) as? [String: Any]
        let sent = try XCTUnwrap(json?["messages"] as? [[String: String]])
        XCTAssertEqual(sent.compactMap { $0["role"] }, ["user", "assistant", "user"])
    }
}
