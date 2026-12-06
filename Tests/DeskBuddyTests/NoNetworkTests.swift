import XCTest

/// DECISIONS mục 2: app được gọi mạng khi tính năng cần, nhưng không có analytics,
/// crash reporting hay auto-update. Test này chặn các SDK telemetry/updater quen thuộc
/// xuất hiện trong source hoặc Package.swift.
final class NoNetworkTests: XCTestCase {
    private let banned = ["Sentry", "Firebase", "Crashlytics", "Mixpanel", "Amplitude",
                          "AppCenter", "PostHog", "Bugsnag", "SUUpdater", "SPUUpdater"]

    func testNoTelemetryOrAutoUpdateSDKs() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        // Tests/DeskBuddyTests/ → lên 3 cấp = repo root
        let root = thisFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fm = FileManager.default
        var files = [root.appendingPathComponent("Package.swift")]
        if let en = fm.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil) {
            for case let url as URL in en where url.pathExtension == "swift" { files.append(url) }
        }
        var offenders: [String] = []
        for url in files {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                if let w = banned.first(where: { line.contains($0) }) {
                    offenders.append("\(url.lastPathComponent):\(i + 1): \(w)")
                }
            }
        }
        XCTAssertTrue(offenders.isEmpty, "Tìm thấy SDK telemetry/auto-update:\n" + offenders.joined(separator: "\n"))
    }
}
