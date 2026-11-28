import XCTest
@testable import DeskBuddy

/// Lọc tín hiệu "chờ user" từ payload hook — chỉ nhận đúng loại, bỏ dương tính giả.
final class PermissionClassifyTests: XCTestCase {
    func testPermissionRequestIsPermission() {
        XCTAssertEqual(
            PermissionWatcher.classify(hookEvent: "PermissionRequest", notificationType: nil),
            .permission)
    }

    func testIdlePromptIsIgnored() {
        // idle_prompt = session nhàn rỗi >60s (idle thường), KHÔNG phải chờ user → bỏ.
        XCTAssertNil(
            PermissionWatcher.classify(hookEvent: "Notification", notificationType: "idle_prompt"))
    }

    func testAgentNeedsInputIsInput() {
        XCTAssertEqual(
            PermissionWatcher.classify(hookEvent: "Notification", notificationType: "agent_needs_input"),
            .input)
    }

    // Các notification type KHÔNG phải "chờ user" đều bị bỏ qua (hết dương tính giả).
    func testNonWaitingNotificationsIgnored() {
        for t in ["auth_success", "auth_storage_failure", "quota_auto_resume_fired",
                  "elicitation_complete", "plugin_notification", "agent_completed"] {
            XCTAssertNil(
                PermissionWatcher.classify(hookEvent: "Notification", notificationType: t),
                "type \(t) phải bị bỏ qua")
        }
    }

    // permission_prompt của Notification bị bỏ (PermissionRequest đã lo), tránh trùng.
    func testNotificationPermissionPromptIgnored() {
        XCTAssertNil(
            PermissionWatcher.classify(hookEvent: "Notification", notificationType: "permission_prompt"))
    }

    func testUnknownHookIgnored() {
        XCTAssertNil(PermissionWatcher.classify(hookEvent: "PreToolUse", notificationType: nil))
        XCTAssertNil(PermissionWatcher.classify(hookEvent: nil, notificationType: nil))
    }
}
