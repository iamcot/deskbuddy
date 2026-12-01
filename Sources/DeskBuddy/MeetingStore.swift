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
