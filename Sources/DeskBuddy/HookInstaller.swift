import Foundation

/// Cài/gỡ hook phát hiện "phiên chờ user" vào ~/.claude/settings.json.
/// Logic merge thuần được tách ra `HookMerge` để unit-test không chạm filesystem.
///
/// Ta cài 2 event, cùng trỏ về một script:
///  - `PermissionRequest` (không matcher): bắn khi tool call cần duyệt quyền — chính xác, không delay.
///  - `Notification` với matcher `agent_needs_input`: background agent thật sự chờ input.
/// KHÔNG nhận `idle_prompt` (nó chỉ là session nhàn rỗi >60s = idle, không phải chờ user);
/// nguồn "chờ user" chính là `status: "waiting"` trong session file.
enum HookMerge {
    /// Các event + matcher mà ta cài. matcher == nil nghĩa là group không có khoá "matcher".
    static let targets: [(event: String, matcher: String?)] = [
        ("PermissionRequest", nil),
        ("Notification", "agent_needs_input"),
    ]

    /// Trả về settings mới sau khi cài hook cho mọi target, trỏ tới `command`.
    /// Idempotent: chạy nhiều lần không nhân đôi cùng một (event, command).
    static func install(into settings: [String: Any], command: String) -> [String: Any] {
        var out = settings
        var hooks = (out["hooks"] as? [String: Any]) ?? [:]
        for t in targets {
            var groups = (hooks[t.event] as? [[String: Any]]) ?? []
            if !containsCommand(groups, command: command) {
                var group: [String: Any] = ["hooks": [["type": "command", "command": command]]]
                if let m = t.matcher { group["matcher"] = m }
                groups.append(group)
            }
            hooks[t.event] = groups
        }
        out["hooks"] = hooks
        return out
    }

    /// Gỡ mọi matcher-group có chứa đúng `command` khỏi tất cả target event.
    /// Dọn luôn event rỗng và hooks rỗng để trả settings về gần như cũ.
    static func uninstall(from settings: [String: Any], command: String) -> [String: Any] {
        var out = settings
        guard var hooks = out["hooks"] as? [String: Any] else { return out }

        for t in targets {
            guard var groups = hooks[t.event] as? [[String: Any]] else { continue }
            groups = groups.filter { group in
                let inner = (group["hooks"] as? [[String: Any]]) ?? []
                let remaining = inner.filter { ($0["command"] as? String) != command }
                // bỏ group nếu sau khi lọc không còn command nào
                return !remaining.isEmpty && remaining.count == inner.count
            }
            if groups.isEmpty {
                hooks.removeValue(forKey: t.event)
            } else {
                hooks[t.event] = groups
            }
        }

        if hooks.isEmpty {
            out.removeValue(forKey: "hooks")
        } else {
            out["hooks"] = hooks
        }
        return out
    }

    static func containsCommand(_ groups: [[String: Any]], command: String) -> Bool {
        for g in groups {
            let inner = (g["hooks"] as? [[String: Any]]) ?? []
            if inner.contains(where: { ($0["command"] as? String) == command }) { return true }
        }
        return false
    }
}

enum HookInstaller {
    static var settingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    /// Đường dẫn tới script hook đi kèm (nằm cạnh executable hoặc trong Resources).
    /// Trả về path tuyệt đối tới một script `deskbuddy-hook` đã có quyền thực thi.
    static func hookScriptPath() -> String {
        // Ghi script ra ~/.deskbuddy/deskbuddy-hook để ổn định đường dẫn, không phụ thuộc
        // vị trí .app (tránh đường dẫn có khoảng trắng trong settings.json).
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".deskbuddy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("deskbuddy-hook")
        let body = Self.hookScriptBody
        // Chỉ ghi lại nếu khác, để không đổi mtime vô ích.
        let existing = try? String(contentsOf: script, encoding: .utf8)
        if existing != body {
            try? body.write(to: script, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script.path
    }

    static let hookScriptBody = """
    #!/bin/sh
    # deskbuddy-hook — ghi payload hook (PermissionRequest/Notification) thành 1 file JSON / event.
    # stdin đã chứa sẵn hook_event_name + notification_type nên không cần biến đổi gì thêm.
    # Luôn exit 0, chạy nhanh, không bao giờ làm chậm Claude Code.
    dir="$HOME/.deskbuddy/events"
    mkdir -p "$dir"
    ts=$(perl -MTime::HiRes=time -e 'printf "%d", time*1000' 2>/dev/null || date +%s)
    tmp="$dir/.$$.tmp"
    { printf '{"payload":'; cat; printf '}'; } > "$tmp" 2>/dev/null && mv "$tmp" "$dir/${ts}-$$.json" 2>/dev/null
    exit 0
    """

    enum InstallError: Error { case readFailed, writeFailed }

    /// Cài hook: backup settings cũ, gỡ sạch bản cũ của ta rồi merge bản mới.
    @discardableResult
    static func install() throws -> String {
        let command = hookScriptPath()
        let url = settingsURL
        var settings: [String: Any] = [:]
        if let data = try? Data(contentsOf: url) {
            settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            // backup
            let backup = url.deletingPathExtension()
                .appendingPathExtension("json.deskbuddy-backup")
            try? data.write(to: backup)
        }
        // Gỡ mọi group cũ của ta trước (vd hook Notification không-matcher đời trước),
        // rồi cài lại đúng dạng mới — tránh để lại rác / trùng lặp.
        let cleaned = HookMerge.uninstall(from: settings, command: command)
        let merged = HookMerge.install(into: cleaned, command: command)
        try writeSettings(merged, to: url)
        return command
    }

    static func uninstall() throws {
        let command = hookScriptPath()
        let url = settingsURL
        guard let data = try? Data(contentsOf: url),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return }
        let cleaned = HookMerge.uninstall(from: settings, command: command)
        try writeSettings(cleaned, to: url)
    }

    /// Hook đã cài chưa? (đủ khi mọi target event đều có command của ta)
    static func isInstalled() -> Bool {
        let command = hookScriptPath()
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hooks = settings["hooks"] as? [String: Any]
        else { return false }
        return HookMerge.targets.allSatisfy { t in
            let groups = (hooks[t.event] as? [[String: Any]]) ?? []
            return HookMerge.containsCommand(groups, command: command)
        }
    }

    private static func writeSettings(_ dict: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys]
        )
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
