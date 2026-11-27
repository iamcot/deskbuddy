import XCTest

/// Bảo vệ nguyên tắc "không kết nối mạng ngoài proxy AI" (PLAN mục 7):
/// không được có URL http(s) nào trong source — không analytics, crash-report,
/// auto-updater, hay tải asset từ mạng.
final class NoNetworkTests: XCTestCase {
    func testNoHTTPURLsInSource() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        // Tests/DeskBuddyTests/ → lên 2 cấp = repo root
        let root = thisFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources")

        let fm = FileManager.default
        guard let en = fm.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return XCTFail("Không tìm thấy thư mục Sources tại \(sources.path)")
        }

        // Cho phép tài liệu docs.claude.com (chỉ trong comment, không phải request).
        let allowed = ["docs.claude.com", "docs.swift.org"]
        var offenders: [String] = []

        for case let url as URL in en where url.pathExtension == "swift" {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                guard line.range(of: #"https?://"#, options: .regularExpression) != nil else { continue }
                if allowed.contains(where: { line.contains($0) }) { continue }
                offenders.append("\(url.lastPathComponent):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }

        XCTAssertTrue(offenders.isEmpty, "Tìm thấy URL mạng trong source:\n" + offenders.joined(separator: "\n"))
    }
}
