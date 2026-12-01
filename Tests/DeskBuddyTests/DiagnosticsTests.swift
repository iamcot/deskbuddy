import XCTest
@testable import DeskBuddy

final class DiagnosticsTests: XCTestCase {
    func testCloudSyncDetection() {
        XCTAssertNotNil(Diagnostics.cloudSyncProvider(for: "/Users/a/Library/Mobile Documents/com~apple~CloudDocs/.deskbuddy"))
        XCTAssertNotNil(Diagnostics.cloudSyncProvider(for: "/Users/a/Library/CloudStorage/OneDrive-Corp/.deskbuddy"))
        XCTAssertNotNil(Diagnostics.cloudSyncProvider(for: "/Users/a/Dropbox/.deskbuddy"))
        XCTAssertNil(Diagnostics.cloudSyncProvider(for: "/Users/a/.deskbuddy"))
    }

    func testCheckLineFormat() {
        let c = DiagCheck(name: "Teams", status: .fail, detail: "chưa mở", fix: "Mở Teams")
        XCTAssertTrue(c.line.hasPrefix("❌ Teams: chưa mở"))
        XCTAssertEqual(c.asDict["status"] as? String, "fail")
    }
}
