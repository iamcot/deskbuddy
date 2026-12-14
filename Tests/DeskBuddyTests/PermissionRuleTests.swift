import XCTest
@testable import DeskBuddy

/// Quy tắc quyền của bộ não: tool của app luôn được phép, "luôn cho phép" khớp đúng phạm vi.
final class PermissionRuleTests: XCTestCase {
    func testAllDeskBuddyToolsAllowedByServerRule() {
        // Cả server deskbuddy được phép → thêm tool MCP mới không bao giờ bị chặn (bug vòng lặp xin quyền).
        XCTAssertTrue(BrainPermissions.allowedTools.contains("mcp__deskbuddy"))
        XCTAssertTrue(BrainPermissions.promptTool.hasPrefix("mcp__deskbuddy__"))
    }

    func testNetworkToolsDisallowed() {
        XCTAssertTrue(BrainPermissions.disallowedTools.contains("WebFetch"))
        XCTAssertTrue(BrainPermissions.disallowedTools.contains("WebSearch"))
        XCTAssertTrue(BrainPermissions.disallowedTools.contains("CronCreate"))
        XCTAssertFalse(BrainPermissions.allowedTools.contains("WebFetch"))
    }

    func testBashRuleUsesFirstWord() {
        let r = PermissionRule.from(toolName: "Bash", input: ["command": "  git status --short"])
        XCTAssertEqual(r, PermissionRule(tool: "Bash", commandPrefix: "git"))
        XCTAssertTrue(r.matches(toolName: "Bash", input: ["command": "git log -5"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "gitx log"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "rm -rf x"]))
    }

    func testBashRuleNeverMatchesCompoundCommands() {
        let r = PermissionRule(tool: "Bash", commandPrefix: "git")
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "git status; rm -rf ~"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "git log | sh"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "git log && curl x"]))
        XCTAssertFalse(r.matches(toolName: "Bash", input: ["command": "git $(whoami)"]))
    }

    func testNonBashRuleMatchesToolOnly() {
        let r = PermissionRule.from(toolName: "NotebookEdit", input: ["notebook_path": "/a"])
        XCTAssertNil(r.commandPrefix)
        XCTAssertTrue(r.matches(toolName: "NotebookEdit", input: [:]))
        XCTAssertFalse(r.matches(toolName: "Write", input: [:]))
    }

    func testStorePersists() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("perm-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let s1 = PermissionRuleStore(url: url)
        s1.add(PermissionRule(tool: "Bash", commandPrefix: "ls"))
        s1.add(PermissionRule(tool: "Bash", commandPrefix: "ls"))  // trùng → bỏ
        let s2 = PermissionRuleStore(url: url)
        XCTAssertEqual(s2.all.count, 1)
        XCTAssertTrue(s2.isAllowed(toolName: "Bash", input: ["command": "ls -la"]))
        s2.remove(PermissionRule(tool: "Bash", commandPrefix: "ls"))
        XCTAssertEqual(PermissionRuleStore(url: url).all.count, 0)
    }
}
