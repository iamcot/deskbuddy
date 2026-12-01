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
    private let dbURL = URL(fileURLWithPath: MeetingStore.dbPath)
    /// Số ngày giữ transcript (MEETINGS: mặc định 30). Tóm tắt (file .md) vẫn giữ.
    static let retentionDaysKey = "deskbuddy.transcriptRetentionDays"
    private(set) var openError: String?
    private let queue = DispatchQueue(label: "vn.deskbuddy.meetingstore", qos: .utility)

    private init() {
        queue.sync { self.openAndMigrate() }
    }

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
