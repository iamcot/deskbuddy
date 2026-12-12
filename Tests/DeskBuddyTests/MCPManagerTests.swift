import XCTest
@testable import DeskBuddy

final class MCPManagerTests: XCTestCase {
    private func item(_ name: String) -> [String: Any] {
        ["name":name, "description":"sample",
         "inputSchema":["type":"object","properties":["limit":["type":"integer"]]] as [String: Any]]
    }

    func testSplitFramesAndNotifications() throws {
        var frames = MCPFrames()
        try frames.append(Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\"}\n{\"jsonrpc\":".utf8))
        XCTAssertNil(try frames.take(id: 1))
        try frames.append(Data("\"2.0\",\"id\":1,\"result\":{\"ok\":true}}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}\n".utf8))
        XCTAssertEqual(try frames.take(id: 1)?["ok"] as? Bool, true)
        XCTAssertNotNil(try frames.take(id: 2))
    }

    func testRejectBadFrameOrWrongID() throws {
        for line in ["not json", #"{"jsonrpc":"2.0","id":9,"result":{}}"#,
                     #"{"jsonrpc":"2.0","id":1,"error":{"code":-1}}"#] {
            var frames = MCPFrames()
            try frames.append(Data((line + "\n").utf8))
            XCTAssertThrowsError(try frames.take(id: 1))
        }
    }

    func testPagesAndServerIsolation() throws {
        let first = try MCPManager.catalog("deskbuddy") { cursor in
            if cursor == nil { return ["tools":[item("balance")], "nextCursor":"p2"] }
            XCTAssertEqual(cursor, "p2")
            return ["tools":[item("calendar")]]
        }
        let second = try MCPManager.catalog("myfin") { _ in ["tools":[item("balance")]] }
        var registry = MCPToolRegistry()
        try registry.replace(server: "deskbuddy", with: first)
        try registry.replace(server: "myfin", with: second)
        XCTAssertEqual(registry.tools.count, 3)
        XCTAssertThrowsError(try registry.replace(server: "myfin", with: first))
        XCTAssertEqual(registry.tools.count, 3)
        try registry.replace(server: "deskbuddy", with: [])
        let tool = try XCTUnwrap(registry.tools[MCPToolID(server: "myfin", name: "balance")])
        XCTAssertTrue(String(decoding: tool.inputSchema, as: UTF8.self).contains("integer"))
    }

    func testInvalidCatalog() {
        XCTAssertThrowsError(try MCPManager.catalog("test") { _ in ["tools":[item("a"), item("a")]] })
        XCTAssertThrowsError(try MCPManager.catalog("test") { _ in ["tools":[["name":"missing-schema"]]] })
        XCTAssertThrowsError(try MCPManager.catalog("test") { _ in ["tools":[], "nextCursor":"same"] })
    }

    func testConfiguredServer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("example")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = #"{"mcpServers":{"sample":{"command":"/bin/echo","args":["--stdio"],"env":{"EXAMPLE":"yes"}},"web":{"url":"https://example.org"},"deskbuddy":{"command":"/bin/echo"}}}"#
        try config.write(to: dir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)
        let server = try MCPManager.configured("sample", root: root)
        XCTAssertEqual(server.arguments, ["--stdio"])
        XCTAssertEqual(server.environment["EXAMPLE"], "yes")
        XCTAssertThrowsError(try MCPManager.configured("web", root: root))
        XCTAssertEqual(try MCPManager.configured("deskbuddy", root: root).executable.lastPathComponent, "DeskBuddyMCP")
    }

    func testBuiltServerDiscovery() async throws {
        let url = Bundle(for: MCPManagerTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DeskBuddyMCP")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw XCTSkip("Build DeskBuddyMCP first") }
        let server = MCPManager.Server(name: "deskbuddy", executable: url, arguments: [], environment: [:])
        let tools = try await MCPManager.discover(server)
        let names = Set(tools.map { $0.id.name })
        for skill in LocalSkill.allCases { XCTAssertTrue(names.contains(skill.rawValue)) }
    }
}
