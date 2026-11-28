import XCTest
@testable import DeskBuddy

final class HookMergeTests: XCTestCase {
    let cmd = "/Users/me/.deskbuddy/deskbuddy-hook"

    func testInstallIntoEmpty() {
        let out = HookMerge.install(into: [:], command: cmd)
        let hooks = out["hooks"] as? [String: Any]
        // Cài vào CẢ hai event.
        let notif = hooks?["Notification"] as? [[String: Any]]
        let perm = hooks?["PermissionRequest"] as? [[String: Any]]
        XCTAssertEqual(notif?.count, 1)
        XCTAssertEqual(perm?.count, 1)
        XCTAssertTrue(HookMerge.containsCommand(notif ?? [], command: cmd))
        XCTAssertTrue(HookMerge.containsCommand(perm ?? [], command: cmd))
    }

    func testNotificationHasMatcherPermissionDoesNot() {
        let out = HookMerge.install(into: [:], command: cmd)
        let hooks = out["hooks"] as? [String: Any]
        let notifGroup = (hooks?["Notification"] as? [[String: Any]])?.first
        let permGroup = (hooks?["PermissionRequest"] as? [[String: Any]])?.first
        XCTAssertEqual(notifGroup?["matcher"] as? String, "idle_prompt|agent_needs_input")
        XCTAssertNil(permGroup?["matcher"])  // PermissionRequest không cần matcher
    }

    func testInstallIsIdempotent() {
        var out = HookMerge.install(into: [:], command: cmd)
        out = HookMerge.install(into: out, command: cmd)
        out = HookMerge.install(into: out, command: cmd)
        let notif = (out["hooks"] as? [String: Any])?["Notification"] as? [[String: Any]]
        // chạy 3 lần vẫn chỉ 1 group chứa command
        let matching = (notif ?? []).filter { group in
            let inner = (group["hooks"] as? [[String: Any]]) ?? []
            return inner.contains { ($0["command"] as? String) == cmd }
        }
        XCTAssertEqual(matching.count, 1)
    }

    func testInstallPreservesExistingHooks() {
        let existing: [String: Any] = [
            "hooks": [
                "Notification": [
                    ["hooks": [["type": "command", "command": "/other/hook"]]]
                ],
                "Stop": [
                    ["hooks": [["type": "command", "command": "/stop/hook"]]]
                ]
            ],
            "model": "opus"
        ]
        let out = HookMerge.install(into: existing, command: cmd)
        // giữ nguyên key khác
        XCTAssertEqual(out["model"] as? String, "opus")
        let hooks = out["hooks"] as? [String: Any]
        XCTAssertNotNil(hooks?["Stop"])
        let notif = hooks?["Notification"] as? [[String: Any]]
        XCTAssertEqual(notif?.count, 2)  // hook cũ + hook mới
        XCTAssertTrue(HookMerge.containsCommand(notif ?? [], command: cmd))
        XCTAssertTrue(HookMerge.containsCommand(notif ?? [], command: "/other/hook"))
    }

    func testUninstallRemovesOnlyOurCommand() {
        var out = HookMerge.install(into: [
            "hooks": ["Notification": [["hooks": [["type": "command", "command": "/other/hook"]]]]]
        ], command: cmd)
        out = HookMerge.uninstall(from: out, command: cmd)
        let notif = (out["hooks"] as? [String: Any])?["Notification"] as? [[String: Any]]
        XCTAssertEqual(notif?.count, 1)
        XCTAssertFalse(HookMerge.containsCommand(notif ?? [], command: cmd))
        XCTAssertTrue(HookMerge.containsCommand(notif ?? [], command: "/other/hook"))
    }

    func testUninstallCleansEmptyHooks() {
        var out = HookMerge.install(into: [:], command: cmd)
        out = HookMerge.uninstall(from: out, command: cmd)
        // gỡ hook duy nhất → không còn key hooks
        XCTAssertNil(out["hooks"])
    }

    func testInstallThenUninstallRoundTrip() {
        let original: [String: Any] = ["model": "sonnet"]
        var out = HookMerge.install(into: original, command: cmd)
        out = HookMerge.uninstall(from: out, command: cmd)
        XCTAssertEqual(out["model"] as? String, "sonnet")
        XCTAssertNil(out["hooks"])
    }
}
