import Foundation
import SQLite3

// MARK: - Models

enum MeetingStatus: String { case recording, ended, summarized, failed }

struct Meeting {
    var id: Int64
    var title: String
    var startedAt: Date
    var endedAt: Date?
    var status: MeetingStatus
    var calendarEventId: String?
}

struct MeetingLine {
    var meetingId: Int64
    var startTs: Date
    var endTs: Date
    var speaker: String?
    var text: String
}

/// Sự kiện lịch đã đọc từ Teams, lưu lại để nhắc / trả lời mà không cần mở Teams Calendar.
struct SavedCalendarEvent: Equatable {
    var dateISO: String       // 2026-12-03 (giờ địa phương)
    var weekday: String       // Thứ 5
    var start: String         // như Teams hiện: "10:00" / "9:00 AM"
    var end: String
    var startAt: Date?
    var endAt: Date?
    var title: String
    var organizer: String?
    var status: String?
    var flags: [String]
    var key: String { "\(dateISO)|\(start)|\(title)" }
}

// MARK: - MeetingStore

final class MeetingStore: @unchecked Sendable {
    static let shared = MeetingStore()

    private var db: OpaquePointer?
    /// Database SQLite duy nhất của app (DECISIONS §1).
    static let dbPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/inbox.db").path
    private let dbURL: URL
    private(set) var chatReady = false
    /// Số ngày giữ transcript (MEETINGS: mặc định 30). Tóm tắt (file .md) vẫn giữ.
    static let retentionDaysKey = "deskbuddy.transcriptRetentionDays"
    private(set) var openError: String?
    private let queue = DispatchQueue(label: "vn.deskbuddy.meetingstore", qos: .utility)

    private convenience init() { self.init(databaseURL: URL(fileURLWithPath: Self.dbPath)) }

    init(databaseURL: URL) {
        dbURL = databaseURL
        queue.sync { self.openAndMigrate() }
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: - Open + Migrate

    private func openAndMigrate() {
        try? FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else {
            openError = String(cString: sqlite3_errmsg(db))
            DiagLog.write("db", "cannot open DB: \(openError ?? "?")")
            return
        }
        sqlite3_busy_timeout(db, 2000)
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA foreign_keys=ON")

        exec("""
        CREATE TABLE IF NOT EXISTS schema_version (
            version INTEGER PRIMARY KEY
        )
        """)

        let version = queryInt("SELECT MAX(version) FROM schema_version") ?? 0

        if version < 1 {
            migrate1()
            exec("INSERT OR REPLACE INTO schema_version VALUES (1)")
        }
        if version < 2 {
            migrate2()
            exec("INSERT OR REPLACE INTO schema_version VALUES (2)")
            DiagLog.write("db", "migrated to schema 2 (tasks, inbox)")
        }
        if version < 3 {
            migrate3()
            exec("INSERT OR REPLACE INTO schema_version VALUES (3)")
            DiagLog.write("db", "migrated to schema 3 (calendar_events)")
        }
        if version < 4 {
            migrate4()
            exec("INSERT OR REPLACE INTO schema_version VALUES (4)")
            DiagLog.write("db", "migrated to schema 4 (teams_messages)")
        }
        if version == 5 {
            chatReady = true
        } else if version < 5 {
            chatReady = migrateChat(backup: version > 0)
        }
        if !chatReady { DiagLog.write("db", "chat unavailable; using CLI transcript") }
    }

    /// v2: bảng tasks (thay tasks.json) + bảng inbox (trước do MCP tự CREATE ngoài migration).
    private func migrate2() {
        exec("""
        CREATE TABLE IF NOT EXISTS tasks (
            id          TEXT PRIMARY KEY,
            json        TEXT NOT NULL,
            status      TEXT NOT NULL,
            updated_at  TEXT NOT NULL
        )
        """)
        exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS inbox USING fts5(
            id UNINDEXED,
            date UNINDEXED,
            category,
            topic,
            people,
            tags,
            action_items,
            links,
            content
        )
        """)
    }

    // MARK: - Retention + health

    /// Xoá transcript cũ hơn N ngày (mặc định 30). Dòng phụ đề và action xoá theo cascade.
    /// Tóm tắt nằm ở ~/.deskbuddy/meetings/<id>_summary.md nên vẫn còn.
    /// v3: lịch đã đọc từ Teams (một hàng một sự kiện, key = ngày|giờ|tiêu đề).
    private func migrate3() {
        exec("""
        CREATE TABLE IF NOT EXISTS calendar_events (
            key        TEXT PRIMARY KEY,
            date_iso   TEXT NOT NULL,
            weekday    TEXT,
            start      TEXT,
            end        TEXT,
            start_at   TEXT,
            end_at     TEXT,
            title      TEXT NOT NULL,
            organizer  TEXT,
            status     TEXT,
            flags      TEXT,
            seen_at    TEXT NOT NULL
        )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_calendar_start ON calendar_events(start_at)")
    }

    /// v4: tin nhắn Teams đã đọc, lưu lại để hỏi về chat không đang mở.
    private func migrate4() {
        exec("""
        CREATE TABLE IF NOT EXISTS teams_messages (
            chat        TEXT NOT NULL,
            key         TEXT NOT NULL,
            day         TEXT,
            time        TEXT,
            sender      TEXT,
            text        TEXT NOT NULL,
            ord         REAL NOT NULL,
            seen_at     TEXT NOT NULL,
            PRIMARY KEY (chat, key)
        )
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_teams_messages_chat ON teams_messages(chat, ord)")
    }

    /// Lưu tin vừa đọc của một chat. Tin đã có (cùng chat + ngày + giờ + người + chữ) giữ thứ tự cũ.
    func saveTeamsMessages(chat: String, _ msgs: [(day: String, time: String, sender: String, text: String)]) {
        guard !chat.isEmpty, !msgs.isEmpty else { return }
        queue.sync {
            let now = Date()
            let seen = iso(now)
            exec("BEGIN")
            let sql = """
            INSERT INTO teams_messages (chat, key, day, time, sender, text, ord, seen_at) VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(chat, key) DO UPDATE SET seen_at = excluded.seen_at
            """
            for (i, m) in msgs.enumerated() {
                var st: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { continue }
                let key = [m.day, m.time, m.sender, m.text].joined(separator: "\u{1F}")
                for (j, v) in [chat, key, m.day, m.time, m.sender, m.text].enumerated() { bind(st, Int32(j + 1), v) }
                sqlite3_bind_double(st, 7, now.timeIntervalSince1970 + Double(i) / 1000)
                bind(st, 8, seen)
                sqlite3_step(st)
                sqlite3_finalize(st)
            }
            exec("COMMIT")
        }
    }

    // MARK: - Calendar

    /// Lưu các sự kiện vừa đọc. Với mỗi ngày có trong lần đọc này, thay toàn bộ sự kiện của
    /// ngày đó (để sự kiện đã huỷ/dời biến mất). Ngày không có trong lần đọc giữ nguyên.
    func saveCalendar(_ events: [SavedCalendarEvent]) {
        guard !events.isEmpty else { return }
        queue.sync {
            let now = iso(Date())
            exec("BEGIN")
            for day in Set(events.map { $0.dateISO }) {
                var del: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM calendar_events WHERE date_iso = ?", -1, &del, nil) == SQLITE_OK {
                    bind(del, 1, day); sqlite3_step(del)
                }
                sqlite3_finalize(del)
            }
            let sql = """
            INSERT OR REPLACE INTO calendar_events
              (key, date_iso, weekday, start, end, start_at, end_at, title, organizer, status, flags, seen_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            """
            for e in events {
                var st: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { continue }
                let vals: [String?] = [e.key, e.dateISO, e.weekday, e.start, e.end,
                                       e.startAt.map(iso), e.endAt.map(iso), e.title, e.organizer, e.status,
                                       e.flags.isEmpty ? nil : e.flags.joined(separator: " | "), now]
                for (i, v) in vals.enumerated() { bind(st, Int32(i + 1), v) }
                sqlite3_step(st)
                sqlite3_finalize(st)
            }
            exec("COMMIT")
        }
        DiagLog.write("db", "calendar saved events=\(events.count) days=\(Set(events.map { $0.dateISO }).count)")
    }

    /// Sự kiện bắt đầu trong [from, to), sắp theo giờ.
    func calendarEvents(from: Date, to: Date) -> [SavedCalendarEvent] {
        queue.sync {
            var out: [SavedCalendarEvent] = []
            var st: OpaquePointer?
            let sql = """
            SELECT date_iso, weekday, start, end, start_at, end_at, title, organizer, status, flags
            FROM calendar_events WHERE start_at >= ? AND start_at < ? ORDER BY start_at
            """
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(st) }
            bind(st, 1, iso(from)); bind(st, 2, iso(to))
            let p = ISO8601DateFormatter(); p.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            func col(_ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
            while sqlite3_step(st) == SQLITE_ROW {
                out.append(SavedCalendarEvent(
                    dateISO: col(0) ?? "", weekday: col(1) ?? "", start: col(2) ?? "", end: col(3) ?? "",
                    startAt: col(4).flatMap { p.date(from: $0) }, endAt: col(5).flatMap { p.date(from: $0) },
                    title: col(6) ?? "", organizer: col(7), status: col(8),
                    flags: col(9)?.components(separatedBy: " | ") ?? []))
            }
            return out
        }
    }

    func purgeOldTranscripts() {
        let days = UserDefaults.standard.object(forKey: Self.retentionDaysKey) as? Int ?? 30
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        // The snapshot contains captions too. Bound its life by transcript retention.
        let backupCutoff = max(cutoff, Date().addingTimeInterval(-7 * 86400))
        let fm = FileManager.default
        let files = try? fm.contentsOfDirectory(at: dbURL.deletingLastPathComponent(),
                                                includingPropertiesForKeys: [.creationDateKey])
        for file in files ?? [] where file.lastPathComponent.hasPrefix("inbox-before-v5-") && file.pathExtension == "db" {
            let suffix = file.deletingPathExtension().lastPathComponent.dropFirst("inbox-before-v5-".count)
            if UUID(uuidString: String(suffix)) != nil,
               let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
               created < backupCutoff { try? fm.removeItem(at: file) }
        }
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM meetings WHERE started_at < ? AND status != 'recording'", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, iso(cutoff))
            if sqlite3_step(stmt) == SQLITE_DONE {
                let n = sqlite3_changes(db)
                if n > 0 { DiagLog.write("db", "purged \(n) meetings older than \(days) days") }
            }
            // Tin Teams đã lưu: cùng thời hạn.
            var st2: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM teams_messages WHERE seen_at < ?", -1, &st2, nil) == SQLITE_OK {
                bind(st2, 1, iso(cutoff)); sqlite3_step(st2)
            }
            sqlite3_finalize(st2)
        }
    }

    /// nil = ổn; chuỗi = mô tả lỗi (cho tự kiểm tra).
    func healthCheck() -> String? {
        if let e = openError { return "Không mở được database: \(e)" }
        return queue.sync {
            let v = queryInt("SELECT MAX(version) FROM schema_version") ?? 0
            if v < 2 { return "Database ở schema \(v), cần 2" }
            if queryInt("SELECT COUNT(*) FROM sqlite_master WHERE name IN ('meetings','meeting_lines','tasks','inbox')") != 4 {
                return "Thiếu bảng trong database"
            }
            return nil
        }
    }

    func countLines(meetingId: Int64) -> Int {
        queue.sync { queryInt("SELECT COUNT(*) FROM meeting_lines WHERE meeting_id=\(meetingId)") ?? 0 }
    }

    private func migrate1() {
        exec("""
        CREATE TABLE IF NOT EXISTS meetings (
            id                INTEGER PRIMARY KEY,
            title             TEXT NOT NULL,
            started_at        TEXT NOT NULL,
            ended_at          TEXT,
            status            TEXT NOT NULL,
            source            TEXT NOT NULL DEFAULT 'ax',
            calendar_event_id TEXT,
            summary_lang      TEXT DEFAULT 'en',
            summary_note_id   INTEGER,
            created_at        TEXT NOT NULL DEFAULT (datetime('now'))
        )
        """)

        exec("""
        CREATE TABLE IF NOT EXISTS meeting_lines (
            id          INTEGER PRIMARY KEY,
            meeting_id  INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
            start_ts    TEXT NOT NULL,
            end_ts      TEXT NOT NULL,
            speaker     TEXT,
            text        TEXT NOT NULL
        )
        """)

        exec("CREATE INDEX IF NOT EXISTS idx_meeting_lines_meeting ON meeting_lines(meeting_id, start_ts)")

        exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS meeting_lines_fts USING fts5(
            text, speaker,
            content='meeting_lines',
            content_rowid='id'
        )
        """)

        exec("""
        CREATE TRIGGER IF NOT EXISTS meeting_lines_fts_insert
        AFTER INSERT ON meeting_lines BEGIN
            INSERT INTO meeting_lines_fts(rowid, text, speaker) VALUES (new.id, new.text, new.speaker);
        END
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS meeting_lines_fts_delete
        AFTER DELETE ON meeting_lines BEGIN
            INSERT INTO meeting_lines_fts(meeting_lines_fts, rowid, text, speaker)
            VALUES ('delete', old.id, old.text, old.speaker);
        END
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS meeting_lines_fts_update
        AFTER UPDATE ON meeting_lines BEGIN
            INSERT INTO meeting_lines_fts(meeting_lines_fts, rowid, text, speaker)
            VALUES ('delete', old.id, old.text, old.speaker);
            INSERT INTO meeting_lines_fts(rowid, text, speaker) VALUES (new.id, new.text, new.speaker);
        END
        """)

        exec("""
        CREATE TABLE IF NOT EXISTS meeting_actions (
            id          INTEGER PRIMARY KEY,
            meeting_id  INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
            owner       TEXT,
            task        TEXT NOT NULL,
            due_text    TEXT,
            is_mine     INTEGER NOT NULL DEFAULT 0,
            status      TEXT NOT NULL DEFAULT 'open'
        )
        """)
    }

    // MARK: - Public API

    func createMeeting(title: String, startedAt: Date, calendarEventId: String?) -> Int64 {
        var result: Int64 = -1
        queue.sync {
            let sql = "INSERT INTO meetings (title, started_at, status, calendar_event_id) VALUES (?, ?, 'recording', ?)"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, title)
            bind(stmt, 2, iso(startedAt))
            bind(stmt, 3, calendarEventId)
            if sqlite3_step(stmt) == SQLITE_DONE {
                result = sqlite3_last_insert_rowid(db)
            }
        }
        return result
    }

    func insertLine(_ line: MeetingLine) {
        queue.sync {
            let sql = "INSERT INTO meeting_lines (meeting_id, start_ts, end_ts, speaker, text) VALUES (?,?,?,?,?)"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, line.meetingId)
            bind(stmt, 2, iso(line.startTs))
            bind(stmt, 3, iso(line.endTs))
            bind(stmt, 4, line.speaker)
            bind(stmt, 5, line.text)
            sqlite3_step(stmt)
        }
    }

    /// INSERT và trả về rowid — dùng bởi CaptionReader để UPDATE sau.
    func insertLineReturningId(_ line: MeetingLine) -> Int64 {
        var result: Int64 = -1
        queue.sync {
            let sql = "INSERT INTO meeting_lines (meeting_id, start_ts, end_ts, speaker, text) VALUES (?,?,?,?,?)"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, line.meetingId)
            bind(stmt, 2, iso(line.startTs))
            bind(stmt, 3, iso(line.endTs))
            bind(stmt, 4, line.speaker)
            bind(stmt, 5, line.text)
            if sqlite3_step(stmt) == SQLITE_DONE {
                result = sqlite3_last_insert_rowid(db)
            }
        }
        return result
    }

    /// UPDATE text và end_ts cho một row đã INSERT.
    func updateLine(rowId: Int64, text: String, endTs: Date) {
        queue.sync {
            let sql = "UPDATE meeting_lines SET text=?, end_ts=? WHERE id=?"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, text)
            bind(stmt, 2, iso(endTs))
            sqlite3_bind_int64(stmt, 3, rowId)
            sqlite3_step(stmt)
        }
    }

    func endMeeting(_ id: Int64, at: Date) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE meetings SET status='ended', ended_at=? WHERE id=?", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, iso(at))
            sqlite3_bind_int64(stmt, 2, id)
            sqlite3_step(stmt)
        }
    }

    func reopenStaleRecordings() {
        _ = queue.sync {
            exec("UPDATE meetings SET status='ended' WHERE status='recording'")
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func queryInt(_ sql: String) -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func bind(_ stmt: OpaquePointer?, _ idx: Int32, _ val: String?) {
        if let v = val {
            sqlite3_bind_text(stmt, idx, (v as NSString).utf8String, -1,
                              unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
}

// MARK: - Chat (all access serialized on MeetingStore.queue)
extension MeetingStore {
    private func migrateChat(backup: Bool) -> Bool {
        var snapshot: URL?
        if backup {
            let file = dbURL.deletingLastPathComponent()
                .appendingPathComponent("inbox-before-v5-\(UUID().uuidString).db")
            let fm = FileManager.default
            guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { return false }
            snapshot = file
            if !copyDatabase(to: file) || !readableSnapshot(file) {
                try? fm.removeItem(at: file)
                return false
            }
        }
        let ok = exec("""
        BEGIN IMMEDIATE;
        CREATE TABLE conversations (id TEXT PRIMARY KEY, created_at REAL NOT NULL);
        CREATE TABLE engine_sessions (
            conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            engine TEXT NOT NULL, native_id TEXT,
            PRIMARY KEY(conversation_id, engine), UNIQUE(engine, native_id)
        );
        CREATE TABLE chat_messages (
            id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, role TEXT NOT NULL, status TEXT NOT NULL,
            body TEXT NOT NULL, created_at REAL NOT NULL, UNIQUE(conversation_id,position)
        );
        INSERT INTO schema_version VALUES(5);
        COMMIT;
        """)
        if !ok {
            exec("ROLLBACK")
            if let snapshot, sqlite3_get_autocommit(db) != 0 {
                try? FileManager.default.removeItem(at: snapshot)
            }
        }
        return ok
    }

    private func copyDatabase(to url: URL) -> Bool {
        var target: OpaquePointer?
        defer { sqlite3_close_v2(target) }
        guard sqlite3_open(url.path, &target) == SQLITE_OK,
              let backup = sqlite3_backup_init(target, "main", db, "main") else { return false }
        let result = sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK, result == SQLITE_DONE else { return false }
        // The backup inherits the source WAL header. Make only the snapshot standalone.
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(target, "PRAGMA journal_mode=DELETE", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, let mode = sqlite3_column_text(stmt, 0) else { return false }
        return String(cString: mode).lowercased() == "delete"
    }

    private func readableSnapshot(_ url: URL) -> Bool {
        var snapshot: OpaquePointer?
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close_v2(snapshot) }
        let sql = "SELECT MAX(version) FROM schema_version"
        guard sqlite3_open_v2(url.path, &snapshot, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(snapshot, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, let current = queryInt(sql) else {
            DiagLog.write("db", "Pre-migration backup read failed · SQLite \(sqlite3_errcode(snapshot))")
            return false
        }
        return Int(sqlite3_column_int(stmt, 0)) == current
    }

    /// nil means absent or unreadable. Never merge a partial decode with a JSONL import.
    func chatHistory(_ id: String) -> [ChatMessage]? {
        queue.sync {
            guard chatReady else { return nil }
            var stmt: OpaquePointer?
            let sql = "SELECT body FROM chat_messages WHERE conversation_id=? ORDER BY position"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, 1, id)
            var messages: [ChatMessage] = []
            while true {
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { return messages.isEmpty ? nil : messages }
                guard result == SQLITE_ROW, let bytes = sqlite3_column_text(stmt, 0),
                      let msg = try? JSONDecoder().decode(ChatMessage.self, from:
                        Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))) else { return nil }
                messages.append(msg)
            }
        }
    }

    private func chatWrite(_ sql: String, _ values: [String]) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in values.enumerated() { bind(stmt, Int32(i + 1), value) }
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    @discardableResult
    func saveChat(_ messages: [ChatMessage], session: String, native: String? = nil, offset: Int = 0) -> Bool {
        queue.sync {
            guard chatReady, !messages.isEmpty, exec("BEGIN IMMEDIATE") else { return false }
            var success = false
            defer { if !success { exec("ROLLBACK") } }
            guard chatWrite("INSERT OR IGNORE INTO conversations VALUES(?,?)",
                            [session, String(messages[0].time.timeIntervalSince1970)]) else { return false }
            if let native,
               !chatWrite("INSERT INTO engine_sessions VALUES(?,'claude',?) ON CONFLICT(conversation_id,engine) DO UPDATE SET native_id=excluded.native_id", [session, native]) {
                return false
            }
            if messages.contains(where: { $0.localModel != nil }),
               !chatWrite("INSERT OR IGNORE INTO engine_sessions VALUES(?,'ollama',NULL)", [session]) {
                return false
            }
            let insert = """
            INSERT INTO chat_messages VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET body=excluded.body, status=excluded.status
            WHERE chat_messages.conversation_id=excluded.conversation_id
            """
            let encoder = JSONEncoder()
            for (index, msg) in messages.filter({ !$0.streaming }).enumerated() {
                guard let data = try? encoder.encode(msg),
                      let body = String(data: data, encoding: .utf8),
                      chatWrite(insert, [msg.id.uuidString, session, String(index + offset),
                          msg.role == .user ? "user" : "assistant",
                          msg.failed == true ? "failed" : "complete", body,
                          String(msg.time.timeIntervalSince1970)]) else { return false }
            }
            success = exec("COMMIT")
            return success
        }
    }

    func deleteChat(_ id: String) {
        queue.sync {
            if chatReady && !chatWrite("DELETE FROM conversations WHERE id=?", [id]) {
                DiagLog.write("db", "chat delete failed")
            }
        }
    }
}

// Single local worker. Keep references only, so deleting source rows also removes inputs.
extension MeetingStore {
    func prepareJobs() -> Bool {
        queue.sync {
            exec("""
            CREATE TABLE IF NOT EXISTS local_jobs(
                id INTEGER PRIMARY KEY, kind TEXT NOT NULL, source TEXT NOT NULL,
                revision INTEGER NOT NULL DEFAULT 1, state TEXT NOT NULL DEFAULT 'pending',
                attempts INTEGER NOT NULL DEFAULT 0, available INTEGER NOT NULL DEFAULT 0,
                UNIQUE(kind,source,revision)
            );
            UPDATE local_jobs SET state='pending' WHERE state='running';
            """)
        }
    }

    @discardableResult
    func enqueueJob(kind: String, source: String) -> Bool {
        queue.sync {
            chatWrite("INSERT OR IGNORE INTO local_jobs(kind,source) VALUES(?,?)", [kind, source])
        }
    }

    func nextJob() -> SummaryJob? {
        queue.sync {
            var st: OpaquePointer?
            let sql = """
            SELECT id,kind,source FROM local_jobs
            WHERE state='pending' AND available<=unixepoch() ORDER BY id LIMIT 1
            """
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW else { return nil }
            let job = SummaryJob(id: sqlite3_column_int64(st, 0),
                kind: String(cString: sqlite3_column_text(st, 1)), source: String(cString: sqlite3_column_text(st, 2)))
            guard chatWrite("UPDATE local_jobs SET state='running' WHERE id=? AND state='pending'", [String(job.id)]),
                  sqlite3_changes(db) == 1 else { return nil }
            return job
        }
    }

    @discardableResult
    func finishJob(_ job: SummaryJob, outcome: SummaryJob.Outcome) -> Bool {
        queue.sync {
            let id = String(job.id)
            switch outcome {
            case .pause:
                return chatWrite("UPDATE local_jobs SET state='pending' WHERE id=?", [id])
            case .failure:
                return chatWrite("""
                    UPDATE local_jobs SET attempts=attempts+1,available=unixepoch()+60*(attempts+1),
                    state=CASE WHEN attempts>=2 THEN 'failed' ELSE 'pending' END WHERE id=?
                    """, [id])
            case .success:
                guard exec("BEGIN IMMEDIATE") else { return false }
                defer { if sqlite3_get_autocommit(db) == 0 { exec("ROLLBACK") } }
                if job.kind == "meeting",
                   !chatWrite("UPDATE meetings SET status='summarized' WHERE id=?", [job.source]) { return false }
                return chatWrite("UPDATE local_jobs SET state='done' WHERE id=?", [id]) && exec("COMMIT")
            }
        }
    }

    func retryFailedJobs() {
        queue.sync { _ = exec("UPDATE local_jobs SET state='pending',attempts=0,available=0 WHERE state='failed'") }
    }

    func summaryLines(_ job: SummaryJob) -> [String]? {
        queue.sync {
            let meeting = job.kind == "meeting"
            let sql = meeting
                ? "SELECT start_ts,coalesce(speaker,''),text FROM meeting_lines WHERE meeting_id=? ORDER BY start_ts,id"
                : "SELECT created_at,role,body FROM chat_messages WHERE date(created_at,'unixepoch','localtime')=? AND status='complete' ORDER BY created_at,rowid"
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(st) }
            bind(st, 1, job.source)
            var lines: [String] = []
            while true {
                let code = sqlite3_step(st)
                if code == SQLITE_DONE { return lines }
                guard code == SQLITE_ROW else { return nil }
                func col(_ i: Int32) -> String { String(cString: sqlite3_column_text(st, i)) }
                if meeting {
                    lines.append("\(col(0)) \(col(1)): \(col(2))")
                } else {
                    guard let m = try? JSONDecoder().decode(ChatMessage.self, from: Data(col(2).utf8))
                    else { return nil }
                    if m.localModel != nil { lines.append("\(iso(m.time)) \(col(1)): \(m.text)") }
                }
            }
        }
    }
}

// MARK: - Phụ đề gần nhất (nút "Hỏi mình?")
extension MeetingStore {
    /// Phụ đề của cuộc họp từ `since` tới giờ, cũ trước mới sau, tối đa `limit` dòng mới nhất.
    func recentLines(meetingId: Int64, since: Date, limit: Int = 200) -> [(time: Date, speaker: String, text: String)] {
        queue.sync {
            let sql = """
            SELECT start_ts, speaker, text FROM (
                SELECT start_ts, coalesce(speaker,'') AS speaker, text, id FROM meeting_lines
                WHERE meeting_id=? AND end_ts>=? ORDER BY start_ts DESC, id DESC LIMIT ?
            ) ORDER BY start_ts, id
            """
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(st) }
            sqlite3_bind_int64(st, 1, meetingId)
            bind(st, 2, iso(since))
            sqlite3_bind_int(st, 3, Int32(limit))
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var out: [(time: Date, speaker: String, text: String)] = []
            while sqlite3_step(st) == SQLITE_ROW {
                func col(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
                let text = col(2).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                out.append((parser.date(from: col(0)) ?? since, col(1), text))
            }
            return out
        }
    }
}

extension MeetingStore {
    func proposals(for meeting: Int64) -> [MeetingProposal] {
        queue.sync {
            var st: OpaquePointer?
            let sql = "SELECT id,task,coalesce(due_text,'') FROM meeting_actions WHERE meeting_id=? AND is_mine=1 AND status='open' ORDER BY id"
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(st) }
            sqlite3_bind_int64(st, 1, meeting)
            var rows: [MeetingProposal] = []
            while sqlite3_step(st) == SQLITE_ROW {
                let title = String(cString: sqlite3_column_text(st, 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                rows.append(MeetingProposal(id: sqlite3_column_int64(st, 0), meeting: meeting,
                    title: title, due: String(cString: sqlite3_column_text(st, 2))))
            }
            return rows
        }
    }

    func resolveProposal(_ id: Int64, accepted: Bool) {
        queue.sync {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE meeting_actions SET status=? WHERE id=? AND status='open'", -1, &st, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(st) }
            bind(st, 1, accepted ? "linked" : "dismissed")
            sqlite3_bind_int64(st, 2, id)
            sqlite3_step(st)
        }
    }
}
