import Foundation
import GRDB

/// Why the store couldn't open. The app shows it on the recovery screen; it never falls back to
/// an in-memory database, or the user's data would silently vanish on the next write.
public enum StoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case cannotCreateDirectory(path: String, reason: String)
    case cannotOpen(path: String, reason: String)
    case migrationFailed(reason: String)

    public var description: String {
        switch self {
        case .cannotCreateDirectory(let path, let reason): "Couldn't create \(path): \(reason)"
        case .cannotOpen(let path, let reason): "Couldn't open the database at \(path): \(reason)"
        case .migrationFailed(let reason): "Couldn't update the database: \(reason)"
        }
    }
}

/// Badger's SQLite store: the Mac app's schema for tasks, reminders, handovers and settings, plus
/// the iCloud Sync bookkeeping and the triggers that keep it current (`src-tauri/src/db.rs`).
public struct BadgerDatabase: Sendable {
    public let writer: any DatabaseWriter

    /// `badger.db` in Application Support.
    public static func defaultURL() throws -> URL {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return directory.appendingPathComponent("badger.db")
    }

    /// Opens (creating if needed) the WAL-mode database at `url` with foreign keys on.
    public static func open(at url: URL) throws(StoreError) -> BadgerDatabase {
        let directory = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw .cannotCreateDirectory(path: directory.path, reason: error.localizedDescription)
        }
        let pool: DatabasePool
        do {
            pool = try DatabasePool(path: url.path, configuration: configuration())
        } catch {
            throw .cannotOpen(path: url.path, reason: "\(error)")
        }
        return try BadgerDatabase(migrating: pool)
    }

    /// An in-memory database, for unit tests only.
    public static func inMemory() throws(StoreError) -> BadgerDatabase {
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(configuration: configuration())
        } catch {
            throw .cannotOpen(path: ":memory:", reason: "\(error)")
        }
        return try BadgerDatabase(migrating: queue)
    }

    private static func configuration() -> Configuration {
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "Badger"
        return config
    }

    private init(migrating writer: any DatabaseWriter) throws(StoreError) {
        do {
            try Self.migrator.migrate(writer)
            // Written only inside a sync pass's transaction, but a stale one must never silence
            // the triggers.
            try writer.write { db in
                try db.execute(sql: "DELETE FROM sync_meta WHERE Key = ?", arguments: [SyncMeta.applyingRemote])
            }
        } catch {
            throw .migrationFailed(reason: "\(error)")
        }
        self.writer = writer
    }

    /// The SQLite journal mode (`wal` for a file database).
    public func journalMode() throws -> String {
        try writer.read { db in try String.fetchOne(db, sql: "PRAGMA journal_mode") ?? "" }
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: schemaSQL)
            for table in SyncedTable.all {
                try db.execute(sql: table.triggersSQL)
            }
            try db.execute(sql: settingsTriggersSQL)
        }
        return migrator
    }
}

/// `sync_meta` keys.
enum SyncMeta {
    /// Present only inside a sync pass's transaction: the triggers ignore its writes.
    static let applyingRemote = "applying_remote"
    static let settingsUpdatedAt = "settings_updated_at_utc"
    static let state = "ck_state"
    static let initialDone = "initial_sync_done"
    static let lastSync = "last_sync_at_utc"
    static let lastError = "last_error"
}

/// SQL for the current time as RFC 3339 UTC with milliseconds, like `UpdatedAtUtc`.
let sqlNowUTC = "strftime('%Y-%m-%dT%H:%M:%fZ', 'now')"

/// A random (version 4) UUID in SQL, for rows inserted without a `SyncId`.
private let sqlUUIDv4 = """
    lower(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' || \
    substr(hex(randomblob(2)), 2) || '-' || substr('89ab', 1 + (abs(random()) % 4), 1) || \
    substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))
    """

/// SQL condition: not inside a sync pass's own writes.
private let notApplying = "NOT EXISTS (SELECT 1 FROM sync_meta WHERE Key = 'applying_remote')"

private let schemaSQL = """
    -- Times are naive local wall-clock strings, like the Mac app. NoteSyncId keeps a Mac task's
    -- link to a note (Stage 3 adds notes here) so editing the task on iPhone never drops it.
    CREATE TABLE tasks (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        Title        TEXT    NOT NULL,
        Notes        TEXT,
        Done         INTEGER NOT NULL DEFAULT 0 CHECK (Done IN (0, 1)),
        CompletedAt  TEXT,
        DueDate      TEXT,
        DueTime      TEXT,
        Repeat       TEXT    NOT NULL DEFAULT 'none'
                     CHECK (Repeat IN ('none', 'daily', 'weekdays', 'weekly', 'monthly')),
        Weekdays     TEXT    NOT NULL DEFAULT '',
        MonthDay     INTEGER CHECK (MonthDay IS NULL OR MonthDay BETWEEN 1 AND 31),
        NoteSyncId   TEXT,
        CreatedAt    TEXT    NOT NULL,
        UpdatedAt    TEXT    NOT NULL,
        SyncId       TEXT,
        UpdatedAtUtc TEXT,
        CHECK (DueTime IS NULL OR DueDate IS NOT NULL),
        CHECK (Repeat = 'none' OR DueDate IS NOT NULL)
    );
    CREATE UNIQUE INDEX idx_tasks_sync_id ON tasks(SyncId);

    CREATE TABLE task_reminders (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        TaskId        INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
        OffsetMinutes INTEGER CHECK (OffsetMinutes IS NULL OR OffsetMinutes >= 0),
        At            TEXT,
        State         TEXT    NOT NULL DEFAULT 'pending'
                      CHECK (State IN ('pending', 'sent', 'dismissed')),
        SnoozedUntil  TEXT,
        FiredFor      TEXT,
        CreatedAt     TEXT    NOT NULL,
        SyncId        TEXT,
        UpdatedAtUtc  TEXT,
        CHECK ((OffsetMinutes IS NULL) != (At IS NULL))
    );
    CREATE INDEX idx_task_reminders_task ON task_reminders(TaskId);
    CREATE UNIQUE INDEX idx_task_reminders_sync_id ON task_reminders(SyncId);

    CREATE TABLE handovers (
        Date         TEXT PRIMARY KEY,
        Body         TEXT NOT NULL,
        DismissedAt  TEXT,
        CreatedAt    TEXT NOT NULL,
        UpdatedAt    TEXT NOT NULL,
        UpdatedAtUtc TEXT
    );

    CREATE TABLE app_settings (
        Key   TEXT PRIMARY KEY,
        Value TEXT NOT NULL
    );

    CREATE TABLE sync_tombstones (
        RecordType   TEXT NOT NULL,
        SyncId       TEXT NOT NULL,
        DeletedAtUtc TEXT NOT NULL,
        PRIMARY KEY (RecordType, SyncId)
    );
    CREATE TABLE sync_outbox (
        RecordType TEXT    NOT NULL,
        SyncId     TEXT    NOT NULL,
        Rev        INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (RecordType, SyncId)
    );
    CREATE TABLE sync_meta (
        Key   TEXT PRIMARY KEY,
        Value TEXT NOT NULL
    );
    CREATE TABLE sync_pending_inbound (
        RecordType   TEXT NOT NULL,
        SyncId       TEXT NOT NULL,
        PayloadJson  TEXT NOT NULL,
        UpdatedAtUtc TEXT NOT NULL,
        PRIMARY KEY (RecordType, SyncId)
    );
    """

/// A synced table: its CloudKit record type, the expression for its record name, and the
/// columns whose change makes the row dirty.
private struct SyncedTable {
    let table: String
    let recordType: String
    /// Keyed by an integer `id` with a `SyncId` column.
    let hasSyncId: Bool
    /// Record name of a row, with `{row}` standing for `NEW` or `OLD`.
    let key: String
    let columns: [String]

    static let all = [
        SyncedTable(
            table: "tasks", recordType: "BadgerTask", hasSyncId: true, key: "{row}.SyncId",
            columns: [
                "Title", "Notes", "Done", "CompletedAt", "DueDate", "DueTime", "Repeat", "Weekdays", "MonthDay",
                "NoteSyncId", "CreatedAt", "UpdatedAt",
            ]),
        SyncedTable(
            table: "task_reminders", recordType: "BadgerTaskReminder", hasSyncId: true, key: "{row}.SyncId",
            columns: ["TaskId", "OffsetMinutes", "At", "State", "SnoozedUntil", "FiredFor", "CreatedAt"]),
        SyncedTable(
            table: "handovers", recordType: "BadgerHandover", hasSyncId: false, key: "{row}.Date",
            columns: ["Body", "DismissedAt", "CreatedAt", "UpdatedAt"]),
    ]

    /// Insert, update and delete triggers, as on the Mac. With `recursive_triggers` off (the
    /// default), a trigger's own `UPDATE` doesn't fire it again.
    var triggersSQL: String {
        let newKey = key.replacingOccurrences(of: "{row}", with: "NEW")
        let oldKey = key.replacingOccurrences(of: "{row}", with: "OLD")
        let changed = columns.map { "OLD.\($0) IS NOT NEW.\($0)" }.joined(separator: " OR ")
        let fillIds: String
        let insertedKey: String
        if hasSyncId {
            fillIds = """
                UPDATE \(table) SET SyncId = COALESCE(SyncId, \(sqlUUIDv4)),
                    UpdatedAtUtc = COALESCE(UpdatedAtUtc, \(sqlNowUTC))
                WHERE id = NEW.id AND (SyncId IS NULL OR UpdatedAtUtc IS NULL);
                """
            insertedKey = "(SELECT SyncId FROM \(table) WHERE id = NEW.id)"
        } else {
            fillIds = """
                UPDATE \(table) SET UpdatedAtUtc = \(sqlNowUTC)
                WHERE rowid = NEW.rowid AND UpdatedAtUtc IS NULL;
                """
            insertedKey = newKey
        }
        return """
            CREATE TRIGGER \(table)_sync_insert AFTER INSERT ON \(table) BEGIN
                \(fillIds)
                INSERT INTO sync_outbox (RecordType, SyncId, Rev)
                    SELECT '\(recordType)', \(insertedKey), 1 WHERE \(notApplying)
                    ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1;
                DELETE FROM sync_tombstones WHERE RecordType = '\(recordType)' AND SyncId = \(insertedKey);
            END;
            CREATE TRIGGER \(table)_sync_update AFTER UPDATE ON \(table)
            WHEN (\(changed)) AND \(notApplying) BEGIN
                UPDATE \(table) SET UpdatedAtUtc = \(sqlNowUTC)
                    WHERE rowid = NEW.rowid AND NEW.UpdatedAtUtc IS OLD.UpdatedAtUtc;
                INSERT INTO sync_outbox (RecordType, SyncId, Rev) SELECT '\(recordType)', \(newKey), 1 WHERE true
                    ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1;
            END;
            CREATE TRIGGER \(table)_sync_delete AFTER DELETE ON \(table)
            WHEN \(oldKey) IS NOT NULL AND \(notApplying) BEGIN
                INSERT INTO sync_tombstones (RecordType, SyncId, DeletedAtUtc)
                    VALUES ('\(recordType)', \(oldKey), \(sqlNowUTC))
                    ON CONFLICT (RecordType, SyncId) DO UPDATE SET DeletedAtUtc = excluded.DeletedAtUtc;
                DELETE FROM sync_outbox WHERE RecordType = '\(recordType)' AND SyncId = \(oldKey);
            END;
            """
    }
}

/// Theme and daily target sync as one `BadgerSettings` record. Its change time lives in
/// `sync_meta`; never written means never pushed, so a fresh install can't overwrite the settings
/// already in iCloud.
private let settingsTriggersSQL: String = {
    let body = """
        INSERT INTO sync_meta (Key, Value) VALUES ('settings_updated_at_utc', \(sqlNowUTC))
            ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value;
        INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES ('BadgerSettings', 'singleton', 1)
            ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1;
        """
    return """
        CREATE TRIGGER app_settings_sync_insert AFTER INSERT ON app_settings
        WHEN NEW.Key IN ('theme', 'daily_target') AND \(notApplying) BEGIN \(body) END;
        CREATE TRIGGER app_settings_sync_update AFTER UPDATE ON app_settings
        WHEN NEW.Key IN ('theme', 'daily_target') AND OLD.Value IS NOT NEW.Value AND \(notApplying)
        BEGIN \(body) END;
        """
}()
