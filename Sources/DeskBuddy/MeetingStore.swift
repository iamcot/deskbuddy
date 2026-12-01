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
    private let dbURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".deskbuddy/inbox.db")
    private let queue = DispatchQueue(label: "vn.deskbuddy.meetingstore", qos: .utility)

    private init() {
        queue.sync { self.openAndMigrate() }
    }

    // MARK: - Open + Migrate

    private func openAndMigrate() {
        guard sqlite3_open(dbURL.path, &db) == SQLITE_OK else {
            NSLog("[MeetingStore] Cannot open DB: %s", String(cString: sqlite3_errmsg(db)))
            return
        }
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
        queue.sync {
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
