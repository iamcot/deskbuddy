import AppKit
import ApplicationServices

// MARK: - Diagnostics: tự kiểm tra + gói chẩn đoán cho đồng nghiệp gửi lại
//
// Không tự gửi gì ra mạng (DECISIONS §2): gói chẩn đoán là file zip trên Desktop,
// người dùng tự gửi. Mặc định KHÔNG chứa nội dung chat/phụ đề (chỉ cấu trúc AX + log sự kiện).

struct DiagCheck: Sendable {
    enum Status: String, Sendable { case ok, warn, fail, info }
    let name: String
    let status: Status
    let detail: String
    var fix: String = ""

    var icon: String {
        switch status { case .ok: return "✅"; case .warn: return "⚠️"; case .fail: return "❌"; case .info: return "ℹ️" }
    }
    var asDict: [String: Any] { ["name": name, "status": status.rawValue, "detail": detail, "fix": fix] }
    var line: String { "\(icon) \(name): \(detail)" + (fix.isEmpty ? "" : "\n     → \(fix)") }
}

enum Diagnostics {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    // MARK: Versions

    static func versions() -> [String: String] {
        let info = Bundle.main.infoDictionary ?? [:]
        var v: [String: String] = [
            "app": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "git": info["DeskBuddyGitSHA"] as? String ?? "dev",
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "brainModel": BrainSession.model,
        ]
        if let teams = AXService.shared.runningTeams()?.bundleURL.flatMap({ Bundle(url: $0) }) {
            v["teams"] = teams.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        }
        v["claude"] = claudeVersion() ?? "?"
        return v
    }

    static func claudeVersion() -> String? {
        let path = BrainSession.findClaude()
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["--version"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if p.isRunning { p.terminate(); return "timeout" }
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Cloud-sync check (DECISIONS §2)

    /// Trả tên dịch vụ đồng bộ nếu đường dẫn (đã resolve symlink) nằm trong thư mục cloud.
    static func cloudSyncProvider(for path: String) -> String? {
        let p = (path as NSString).resolvingSymlinksInPath
        let markers: [(String, String)] = [
            ("/Library/Mobile Documents/", "iCloud Drive"),
            ("/Library/CloudStorage/", "CloudStorage (OneDrive/Google Drive/Dropbox)"),
            ("/Dropbox/", "Dropbox"),
            ("/OneDrive", "OneDrive"),
            ("/Google Drive/", "Google Drive"),
            ("/Box/", "Box"),
        ]
        return markers.first { p.contains($0.0) }?.1
    }

    // MARK: Checks

    /// Chạy mọi kiểm tra. KHÔNG gọi từ AXService.queue (dùng queue.sync bên trong).
    static func runChecks() -> [DiagCheck] {
        var out: [DiagCheck] = []
        let fm = FileManager.default

        // 1. claude CLI
        let claude = BrainSession.findClaude()
        if fm.isExecutableFile(atPath: claude) {
            out.append(DiagCheck(name: "Claude CLI", status: .ok, detail: "\(claude) (\(claudeVersion() ?? "?"))"))
        } else {
            out.append(DiagCheck(name: "Claude CLI", status: .fail, detail: "không thấy claude ở ~/.local/bin, /opt/homebrew/bin, /usr/local/bin",
                                 fix: "Cài Claude Code CLI rồi mở lại DeskBuddy."))
        }

        // 2. Bộ não: lần spawn cuối có thoát không
        let brainLog = DiagLog.tail("brain", lines: 200)
        let lastSpawn = brainLog.lastIndex { $0.contains(" spawn ") }
        let lastExit = brainLog.lastIndex { $0.contains(" exit ") || $0.contains("spawn FAILED") }
        if let s = lastSpawn, lastExit == nil || lastExit! < s {
            // claude -p (stream-json) chỉ gửi system/init sau tin nhắn đầu tiên, nên khi chưa có
            // init thì xem mcp.log: MCP đã trả tools/list sau lần spawn này chưa.
            let initLine = brainLog[s...].last { $0.contains(" init ") }
            let spawnTs = String(brainLog[s].prefix(20))
            let mcpListed = DiagLog.tail("mcp", lines: 200).contains {
                $0.contains("tools/list ok") && String($0.prefix(20)) >= spawnTs
            }
            if let initLine {
                let ok = !initLine.contains("deskbuddyTools=0")
                out.append(DiagCheck(name: "Bộ não", status: ok ? .ok : .fail,
                                     detail: ok ? "đang chạy, MCP deskbuddy đã nạp" : "đang chạy nhưng không có tool deskbuddy",
                                     fix: ok ? "" : "Khởi động lại bộ não (menu hoặc /restart). Nếu vẫn lỗi, gửi gói chẩn đoán."))
            } else if mcpListed {
                out.append(DiagCheck(name: "Bộ não", status: .ok, detail: "đang chạy, MCP deskbuddy đã trả danh sách tool"))
            } else {
                out.append(DiagCheck(name: "Bộ não", status: .info,
                                     detail: "đang chạy, chưa nhận tin nào nên chưa xác nhận được MCP",
                                     fix: "Gửi một tin bất kỳ trong chat rồi chạy lại kiểm tra."))
            }
        } else if lastExit != nil {
            out.append(DiagCheck(name: "Bộ não", status: .fail, detail: "đã dừng (xem logs/brain.log)",
                                 fix: "Chọn \"Khởi động lại bộ não\" trong menu."))
        } else {
            out.append(DiagCheck(name: "Bộ não", status: .info, detail: "chưa có log"))
        }

        // 3. Socket app ↔ MCP
        let sock = home.appendingPathComponent(".deskbuddy/run/app.sock").path
        let token = home.appendingPathComponent(".deskbuddy/run/token").path
        out.append(fm.fileExists(atPath: sock) && fm.fileExists(atPath: token)
                   ? DiagCheck(name: "Socket app", status: .ok, detail: "~/.deskbuddy/run/app.sock")
                   : DiagCheck(name: "Socket app", status: .fail, detail: "không có socket/token", fix: "Mở lại app DeskBuddy."))

        // 4. Database
        if let err = MeetingStore.shared.healthCheck() {
            out.append(DiagCheck(name: "Database", status: .fail, detail: err, fix: "Gửi gói chẩn đoán."))
        } else {
            out.append(DiagCheck(name: "Database", status: .ok, detail: "inbox.db schema ≥ 2"))
        }

        // 5. Thư mục dữ liệu không nằm trong cloud
        if let provider = cloudSyncProvider(for: home.appendingPathComponent(".deskbuddy").path) {
            out.append(DiagCheck(name: "Thư mục dữ liệu", status: .fail, detail: "~/.deskbuddy nằm trong \(provider)",
                                 fix: "Chuyển ~/.deskbuddy ra khỏi thư mục đồng bộ cloud (transcript là dữ liệu nhạy cảm)."))
        } else {
            out.append(DiagCheck(name: "Thư mục dữ liệu", status: .ok, detail: "~/.deskbuddy không nằm trong thư mục cloud"))
        }

        // 6. Hook phiên chờ duyệt
        out.append(DiagCheck(name: "Hook phiên chờ duyệt", status: HookInstaller.isInstalled() ? .ok : .info,
                             detail: HookInstaller.isInstalled() ? "đã cài" : "chưa cài (Cài đặt > Cài hook…)"))

        // 7–11. AX + Teams (trên AX queue)
        out.append(contentsOf: AXService.shared.queue.sync { axChecks() })
        return out
    }

    /// Chạy trên AXService.queue.
    private static func axChecks() -> [DiagCheck] {
        let ax = AXService.shared
        var out: [DiagCheck] = []
        guard ax.isTrusted else {
            out.append(DiagCheck(name: "Quyền Accessibility", status: .fail, detail: "chưa cấp",
                                 fix: "System Settings > Privacy & Security > Accessibility: bật DeskBuddy, rồi mở lại app."))
            return out
        }
        out.append(DiagCheck(name: "Quyền Accessibility", status: .ok, detail: "đã cấp"))
        out.append(DiagCheck(name: "Locator", status: .info, detail: ax.locatorSource))

        guard ax.runningTeams() != nil else {
            out.append(DiagCheck(name: "Teams", status: .warn, detail: "chưa mở", fix: "Mở Microsoft Teams (bản mới, com.microsoft.teams2)."))
            return out
        }
        guard let pair = try? ax.teamsApp() else {
            out.append(DiagCheck(name: "Teams", status: .fail, detail: "không truy cập được qua AX"))
            return out
        }
        let app = pair.0
        let wins = ax.windows(app)
        out.append(DiagCheck(name: "Teams", status: .ok, detail: "đang chạy, \(wins.count) cửa sổ"))

        if let main = ax.mainWindow(app), ax.webArea(of: main) != nil {
            out.append(DiagCheck(name: "Cửa sổ chính Teams", status: .ok, detail: "tìm thấy nội dung web"))
        } else {
            out.append(DiagCheck(name: "Cửa sổ chính Teams", status: .fail, detail: "không thấy WebArea",
                                 fix: "Mở cửa sổ Teams (không thu nhỏ) rồi chạy lại kiểm tra."))
        }

        // Đọc chat đang mở (không trả nội dung, chỉ số lượng)
        do {
            let r = try TeamsReader.readChat(date: nil, limit: nil)
            out.append(DiagCheck(name: "Đọc chat Teams", status: .ok, detail: "đọc được \(r["message_count"] ?? 0) tin đang hiện"))
        } catch let e as TeamsError {
            out.append(DiagCheck(name: "Đọc chat Teams", status: e.code == .noChatOpen || e.code == .wrongTab ? .warn : .fail,
                                 detail: e.code.rawValue, fix: e.hint))
        } catch {
            out.append(DiagCheck(name: "Đọc chat Teams", status: .fail, detail: error.localizedDescription))
        }

        // Cuộc họp + phụ đề
        let meetings = ax.meetingWindows(app)
        if meetings.isEmpty {
            out.append(DiagCheck(name: "Cuộc họp", status: .info, detail: "không có cửa sổ cuộc họp"))
        } else {
            out.append(DiagCheck(name: "Cuộc họp", status: .ok, detail: "\(meetings.count) cửa sổ cuộc họp"))
            var found = false
            for w in meetings {
                if let wa = ax.webArea(of: w), ax.locate("captionContainer", under: wa) != nil { found = true; break }
            }
            out.append(found
                ? DiagCheck(name: "Khung phụ đề", status: .ok, detail: "tìm thấy")
                : DiagCheck(name: "Khung phụ đề", status: .warn, detail: "không thấy",
                            fix: "Bật Live captions trong Teams (… > Language and speech > Turn on live captions). Đã bật mà vẫn không thấy: gửi gói chẩn đoán."))
        }
        return out
    }

    static func report(_ checks: [DiagCheck]) -> String {
        checks.map { $0.line }.joined(separator: "\n")
    }

    // MARK: Bundle

    /// Tạo ~/Desktop/deskbuddy-diag-<time>.zip. Chạy nền; trả URL hoặc lỗi.
    /// File cấu hình đưa vào gói chẩn đoán. Cố ý KHÔNG có `~/.deskbuddy/extensions/`
    /// (cấu hình/dữ liệu của extension là của riêng người dùng, không gửi đi).
    static var configFilesForBundle: [URL] {
        [home.appendingPathComponent(".deskbuddy/permissions.json"), AXService.overrideURL]
    }

    static func makeBundle(includeText: Bool) throws -> URL {
        let fm = FileManager.default
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        let work = fm.temporaryDirectory.appendingPathComponent("deskbuddy-diag-\(stamp)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        // system.json: phiên bản + kết quả kiểm tra
        let checks = runChecks()
        let sys: [String: Any] = ["created": ISO8601DateFormatter().string(from: Date()),
                                  "versions": versions(),
                                  "includeText": includeText,
                                  "checks": checks.map { $0.asDict }]
        let sysData = try JSONSerialization.data(withJSONObject: sys, options: [.prettyPrinted, .sortedKeys])
        try sysData.write(to: work.appendingPathComponent("system.json"))
        try report(checks).write(to: work.appendingPathComponent("checks.txt"), atomically: true, encoding: .utf8)

        // logs
        let logsOut = work.appendingPathComponent("logs")
        try fm.createDirectory(at: logsOut, withIntermediateDirectories: true)
        for file in (try? fm.contentsOfDirectory(at: DiagLog.logsDir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.copyItem(at: file, to: logsOut.appendingPathComponent(file.lastPathComponent))
        }

        // cấu hình: quyền đã lưu, locator override
        let cfg = work.appendingPathComponent("config")
        try fm.createDirectory(at: cfg, withIntermediateDirectories: true)
        for src in configFilesForBundle where fm.fileExists(atPath: src.path) {
            try? fm.copyItem(at: src, to: cfg.appendingPathComponent(src.lastPathComponent))
        }

        // cây AX của Teams (mặc định chỉ cấu trúc)
        if let snap = try? AXService.shared.queue.sync(execute: { try TeamsReader.snapshot(includeText: includeText) }),
           let path = snap["path"] as? String {
            try? fm.copyItem(at: URL(fileURLWithPath: path), to: work.appendingPathComponent("teams-ax.json"))
        }

        // Chat với bot (chỉ khi người dùng tick "kèm nội dung"): ~300 dòng cuối transcript của
        // phiên hiện tại, gồm cả tool call/kết quả. Dòng quá dài (ảnh base64) bị cắt.
        if includeText, let sid = UserDefaults.standard.string(forKey: "deskbuddy.brain.sessionId") {
            let ws = home.appendingPathComponent(".deskbuddy/workspace")
            let url = TranscriptLoader.transcriptURL(sessionId: sid, workspace: ws)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let lines: [String] = text.split(separator: "\n", omittingEmptySubsequences: true).suffix(300).map { sub in
                    let line = String(sub)
                    guard line.count > 20_000 else { return line }
                    let head = String(line.prefix(2_000))
                    return head + "…[cắt \(line.count) ký tự]"
                }
                try? lines.joined(separator: "\n").write(to: work.appendingPathComponent("chat-transcript.jsonl"),
                                                         atomically: true, encoding: .utf8)
            }
        }

        let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? home
        let zip = desktop.appendingPathComponent("deskbuddy-diag-\(stamp).zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", work.path, zip.path]
        try p.run()
        p.waitUntilExit()
        try? fm.removeItem(at: work)
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "vn.deskbuddy", code: 1, userInfo: [NSLocalizedDescriptionKey: "ditto failed (\(p.terminationStatus))"])
        }
        DiagLog.write("app", "diag bundle created \(zip.lastPathComponent) includeText=\(includeText)")
        return zip
    }
}
