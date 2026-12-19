// src-tauri/src/db.rs
use sqlx::{
    sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions},
    Pool, Sqlite, SqliteConnection,
};
use std::cmp::Ordering;
use std::path::Path;

/// Full schema DDL.  Uses PRAGMA lines so in-memory test pools also get FK enforcement.
/// Execute via `sqlx::raw_sql()` — `sqlx::query()` only runs the first statement in a
/// multi-statement string.
pub const SCHEMA_SQL: &str = "
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS customers (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    Name          TEXT    NOT NULL,
    UseAsDefault  INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS projects (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    CustomerId    INTEGER NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
    Name          TEXT    NOT NULL,
    UseAsDefault  INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS issues (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    ProjectId   INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
    Title       TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS time_entries (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    IssueId   INTEGER NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
    Date      TEXT    NOT NULL,
    Hours     REAL    NOT NULL,
    Notes     TEXT
);

CREATE TABLE IF NOT EXISTS travel (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    Date      TEXT    NOT NULL,
    FromPlace TEXT    NOT NULL,
    ToPlace   TEXT    NOT NULL,
    Km        REAL,
    Amount    REAL
);

CREATE TABLE IF NOT EXISTS app_settings (
    Key       TEXT    PRIMARY KEY,
    Value     TEXT    NOT NULL
);

CREATE TABLE IF NOT EXISTS folders (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    ParentId  INTEGER REFERENCES folders(id) ON DELETE SET NULL,
    Name      TEXT    NOT NULL,
    -- Manual order among siblings; shown as Position, id.
    Position  INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS notes (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    FolderId  INTEGER REFERENCES folders(id) ON DELETE SET NULL,
    Title     TEXT    NOT NULL,
    Body      TEXT    NOT NULL DEFAULT '',
    Pinned    INTEGER NOT NULL DEFAULT 0,
    CreatedAt TEXT    NOT NULL,
    UpdatedAt TEXT    NOT NULL,
    -- Manual order within the folder; shown as Pinned DESC, Position, id.
    Position  INTEGER NOT NULL DEFAULT 0,
    -- Editor mode: 'markdown' or 'json'. JSON notes are title-only in the derived indexes.
    Kind      TEXT    NOT NULL DEFAULT 'markdown' CHECK (Kind IN ('markdown', 'json'))
);

-- Tasks: open or done, an optional due date (and time), an optional repeat rule (needs a due
-- date), optional links to one issue and one note (deleting either
-- unlinks the task). Times are naive local wall-clock strings like everywhere else.
CREATE TABLE IF NOT EXISTS tasks (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    Title       TEXT    NOT NULL,
    Notes       TEXT,
    Done        INTEGER NOT NULL DEFAULT 0 CHECK (Done IN (0, 1)),
    CompletedAt TEXT,
    -- YYYY-MM-DD, and HH:MM only together with a date.
    DueDate     TEXT,
    DueTime     TEXT,
    Repeat      TEXT    NOT NULL DEFAULT 'none'
                CHECK (Repeat IN ('none', 'daily', 'weekdays', 'weekly', 'monthly')),
    Weekdays    TEXT    NOT NULL DEFAULT '',
    MonthDay    INTEGER CHECK (MonthDay IS NULL OR MonthDay BETWEEN 1 AND 31),
    IssueId     INTEGER REFERENCES issues(id) ON DELETE SET NULL,
    NoteId      INTEGER REFERENCES notes(id) ON DELETE SET NULL,
    CreatedAt   TEXT    NOT NULL,
    UpdatedAt   TEXT    NOT NULL,
    CHECK (DueTime IS NULL OR DueDate IS NOT NULL),
    CHECK (Repeat = 'none' OR DueDate IS NOT NULL)
);

-- A task's reminders: relative to its due (OffsetMinutes before it; a date-only due counts
-- from 09:00) or at a custom time (At). State is pending → sent (notified) → dismissed, and
-- applies to the fire time in FiredFor: when edits move that time, the row re-arms (future)
-- or is dismissed silently (past). SnoozedUntil moves only this reminder. State, snooze and
-- FiredFor sync with iCloud, so dismissing on one device clears the other.
CREATE TABLE IF NOT EXISTS task_reminders (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    TaskId        INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    OffsetMinutes INTEGER CHECK (OffsetMinutes IS NULL OR OffsetMinutes >= 0),
    At            TEXT,
    State         TEXT    NOT NULL DEFAULT 'pending'
                  CHECK (State IN ('pending', 'sent', 'dismissed')),
    SnoozedUntil  TEXT,
    FiredFor      TEXT,
    CreatedAt     TEXT    NOT NULL,
    CHECK ((OffsetMinutes IS NULL) != (At IS NULL))
);
-- A new table, so the index never meets an older shape.
CREATE INDEX IF NOT EXISTS idx_task_reminders_task ON task_reminders(TaskId);

-- The scratchpad: a single row (id 1), written on first save. Not a note: it stays out of
-- notes search, the link index and the semantic index.
CREATE TABLE IF NOT EXISTS scratchpad (
    id        INTEGER PRIMARY KEY CHECK (id = 1),
    Body      TEXT    NOT NULL DEFAULT '',
    UpdatedAt TEXT    NOT NULL,
    -- Editor mode: 'markdown' or 'json'.
    Kind      TEXT    NOT NULL DEFAULT 'markdown' CHECK (Kind IN ('markdown', 'json'))
);

-- Handovers: one end-of-day note per local date (YYYY-MM-DD, the day it was written),
-- shown on Today the next working day. Not a note: it stays out of notes search, the link
-- index and the semantic index. An emptied handover is deleted, not stored blank.
CREATE TABLE IF NOT EXISTS handovers (
    Date        TEXT    PRIMARY KEY,
    Body        TEXT    NOT NULL,
    DismissedAt TEXT,
    CreatedAt   TEXT    NOT NULL,
    UpdatedAt   TEXT    NOT NULL
);

-- Playground scripts: saved JavaScript snippets. Not notes: they stay out of notes search,
-- the link index and the semantic index. Titles are not unique.
CREATE TABLE IF NOT EXISTS scripts (
    id        INTEGER PRIMARY KEY AUTOINCREMENT,
    Title     TEXT    NOT NULL,
    Body      TEXT    NOT NULL DEFAULT '',
    CreatedAt TEXT    NOT NULL,
    UpdatedAt TEXT    NOT NULL
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_notes_title ON notes(Title COLLATE NOCASE);
CREATE INDEX IF NOT EXISTS idx_notes_folder ON notes(FolderId);
CREATE INDEX IF NOT EXISTS idx_folders_parent ON folders(ParentId);

-- Derived search index (rowid = notes.id, Body = plain text). Rust keeps it in sync;
-- not part of backups: restore rebuilds it.
CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(Title, Body, tokenize = 'trigram');

-- Derived link index: each note's #tags and [[wikilink]] targets, lowercased. Rust keeps
-- it in sync with bodies; not part of backups: restore rebuilds it.
CREATE TABLE IF NOT EXISTS note_refs (
    NoteId    INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    Kind      TEXT    NOT NULL CHECK (Kind IN ('tag', 'link')),
    Target    TEXT    NOT NULL,
    PRIMARY KEY (NoteId, Kind, Target)
);
CREATE INDEX IF NOT EXISTS idx_note_refs_target ON note_refs(Kind, Target);

-- Derived semantic index: one row per embedded chunk of a note (Vector = L2-normalised
-- little-endian f32). Rust keeps it in sync; not part of backups: restore re-embeds.
CREATE TABLE IF NOT EXISTS note_embeddings (
    NoteId      INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    ChunkIndex  INTEGER NOT NULL,
    ContentHash TEXT    NOT NULL,
    ModelId     TEXT    NOT NULL,
    ChunkText   TEXT    NOT NULL,
    Vector      BLOB    NOT NULL,
    PRIMARY KEY (NoteId, ChunkIndex)
);
";

/// Opens (or creates) the SQLite database at `db_path` with WAL mode and FK enforcement,
/// then runs `SCHEMA_SQL` to create all tables idempotently.
pub async fn init_db(db_path: &Path) -> Result<Pool<Sqlite>, sqlx::Error> {
    // Ensure ~/.badger/ directory exists
    if let Some(parent) = db_path.parent() {
        std::fs::create_dir_all(parent)?; // sqlx::Error::Io via From impl
    }

    let opts = SqliteConnectOptions::new()
        .filename(db_path)
        .create_if_missing(true)
        .journal_mode(SqliteJournalMode::Wal)
        .foreign_keys(true);

    let pool = SqlitePoolOptions::new()
        .max_connections(5)
        .connect_with(opts)
        .await?;

    // raw_sql handles multiple semicolon-separated statements (sqlx 0.8 feature)
    sqlx::raw_sql(SCHEMA_SQL).execute(&pool).await?;
    snapshot_before_sync_migration(&pool, db_path).await?;
    migrate_cloud_sync(&pool).await?;
    backfill_notes_fts(&pool).await?;
    backfill_note_refs(&pool).await?;

    Ok(pool)
}

/// Name of the one-time copy written beside `badger.db` before the iCloud Sync migration.
/// Never in the backup folder (which may be encrypted and synced): it is a plain SQLite file.
pub const PRE_SYNC_SNAPSHOT: &str = "badger-pre-sync-migration.db";

/// `app_settings` marker: the Apple Reminders tables and settings were removed once.
const APPLE_SYNC_REMOVED_KEY: &str = "apple_sync_removed";

/// `sync_meta` key: "true" after a restore until a pass has made iCloud match this Mac.
/// Written inside the restore transaction.
pub const RESTORE_PENDING_KEY: &str = "cloud_sync_restore_pending";

/// While this `sync_meta` key exists (only inside a sync pass's transaction), the sync
/// triggers ignore writes: inbound records must not bump, tombstone or re-queue themselves.
pub const APPLYING_REMOTE_KEY: &str = "applying_remote";

/// SQL for the current time as RFC 3339 UTC with milliseconds, like `UpdatedAtUtc`.
pub const SQL_NOW_UTC: &str = "strftime('%Y-%m-%dT%H:%M:%fZ', 'now')";

/// A random (version 4) UUID in SQL, for rows inserted without a `SyncId`.
const SQL_UUID_V4: &str = "lower(hex(randomblob(4)) || '-' || hex(randomblob(2)) || '-4' || \
    substr(hex(randomblob(2)), 2) || '-' || substr('89ab', 1 + (abs(random()) % 4), 1) || \
    substr(hex(randomblob(2)), 2) || '-' || hex(randomblob(6)))";

/// A synced table: its CloudKit record type, the expression for its record name, and the
/// columns whose change makes the row dirty.
struct SyncedTable {
    table: &'static str,
    record_type: &'static str,
    /// `true` for tables keyed by an integer `id` with a `SyncId` column.
    has_sync_id: bool,
    /// Record name of a row, with `{row}` standing for `NEW` or `OLD`.
    key: &'static str,
    columns: &'static [&'static str],
}

const SYNCED_TABLES: [SyncedTable; 5] = [
    SyncedTable {
        table: "folders",
        record_type: "BadgerFolder",
        has_sync_id: true,
        key: "{row}.SyncId",
        columns: &["ParentId", "Name", "Position"],
    },
    SyncedTable {
        table: "notes",
        record_type: "BadgerNote",
        has_sync_id: true,
        key: "{row}.SyncId",
        columns: &[
            "FolderId",
            "Title",
            "Body",
            "Pinned",
            "CreatedAt",
            "UpdatedAt",
            "Position",
            "Kind",
        ],
    },
    SyncedTable {
        table: "tasks",
        record_type: "BadgerTask",
        has_sync_id: true,
        key: "{row}.SyncId",
        columns: &[
            "Title",
            "Notes",
            "Done",
            "CompletedAt",
            "DueDate",
            "DueTime",
            "Repeat",
            "Weekdays",
            "MonthDay",
            "NoteId",
            "CreatedAt",
            "UpdatedAt",
        ],
    },
    SyncedTable {
        table: "task_reminders",
        record_type: "BadgerTaskReminder",
        has_sync_id: true,
        key: "{row}.SyncId",
        columns: &[
            "TaskId",
            "OffsetMinutes",
            "At",
            "State",
            "SnoozedUntil",
            "FiredFor",
            "CreatedAt",
        ],
    },
    SyncedTable {
        table: "handovers",
        record_type: "BadgerHandover",
        has_sync_id: false,
        key: "{row}.Date",
        columns: &["Body", "DismissedAt", "CreatedAt", "UpdatedAt"],
    },
];

/// Writes [`PRE_SYNC_SNAPSHOT`] beside the database file before the first sync migration
/// (`VACUUM INTO` reads through the WAL, so the copy is consistent). Skipped for a fresh
/// database, an already-migrated one, or when the snapshot already exists.
pub async fn snapshot_before_sync_migration(
    pool: &Pool<Sqlite>,
    db_path: &Path,
) -> Result<(), sqlx::Error> {
    let has_data: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM notes) OR EXISTS (SELECT 1 FROM tasks)
             OR EXISTS (SELECT 1 FROM folders) OR EXISTS (SELECT 1 FROM handovers)
             OR EXISTS (SELECT 1 FROM scratchpad) OR EXISTS (SELECT 1 FROM time_entries)",
    )
    .fetch_one(pool)
    .await?;
    if !has_data || has_column(pool, "notes", "SyncId").await? {
        return Ok(());
    }
    let snapshot = db_path.with_file_name(PRE_SYNC_SNAPSHOT);
    if snapshot.exists() {
        return Ok(());
    }
    let target = snapshot.to_string_lossy().into_owned();
    sqlx::query("VACUUM INTO ?")
        .bind(&target)
        .execute(pool)
        .await?;
    tracing::info!(
        "Database: wrote {} before the iCloud Sync migration",
        target
    );
    Ok(())
}

async fn has_column(pool: &Pool<Sqlite>, table: &str, column: &str) -> Result<bool, sqlx::Error> {
    let found: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM pragma_table_info(?) WHERE name = ?")
        .bind(table)
        .bind(column)
        .fetch_one(pool)
        .await?;
    Ok(found > 0)
}

/// Adds iCloud Sync bookkeeping to an existing or fresh database. Idempotent; runs after
/// `SCHEMA_SQL` on every start.
///
/// - `SyncId` (UUIDv4, the CloudKit record name) on folders, notes, tasks and reminders, and
///   `UpdatedAtUtc` (last change, RFC 3339 UTC, for last-write-wins) on every synced table,
///   backfilled for existing rows.
/// - `sync_tombstones` (deletes to send), `sync_outbox` (rows to send; `Rev` counts changes so
///   a send only clears what it sent), `sync_meta` (engine state, settings change time),
///   `sync_pending_inbound` (records waiting for a parent from a later batch).
/// - Triggers that keep those current for every write, cascades included (see
///   `docs/architecture.md`, iCloud Sync).
/// - Once (marker-guarded): drops the Apple Reminders pairing table and its settings.
pub async fn migrate_cloud_sync(pool: &Pool<Sqlite>) -> Result<(), sqlx::Error> {
    let mut tx = pool.begin().await?;
    sqlx::raw_sql(
        "CREATE TABLE IF NOT EXISTS sync_tombstones (
             RecordType   TEXT NOT NULL,
             SyncId       TEXT NOT NULL,
             DeletedAtUtc TEXT NOT NULL,
             PRIMARY KEY (RecordType, SyncId)
         );
         CREATE TABLE IF NOT EXISTS sync_outbox (
             RecordType TEXT    NOT NULL,
             SyncId     TEXT    NOT NULL,
             Rev        INTEGER NOT NULL DEFAULT 1,
             PRIMARY KEY (RecordType, SyncId)
         );
         CREATE TABLE IF NOT EXISTS sync_meta (
             Key   TEXT PRIMARY KEY,
             Value TEXT NOT NULL
         );
         CREATE TABLE IF NOT EXISTS sync_pending_inbound (
             RecordType   TEXT NOT NULL,
             SyncId       TEXT NOT NULL,
             PayloadJson  TEXT NOT NULL,
             UpdatedAtUtc TEXT NOT NULL,
             PRIMARY KEY (RecordType, SyncId)
         );",
    )
    .execute(&mut *tx)
    .await?;
    // A crashed pass can't have left this behind (it is written inside the pass's
    // transaction), but never let a stale one silence the triggers.
    sqlx::query("DELETE FROM sync_meta WHERE Key = ?")
        .bind(APPLYING_REMOTE_KEY)
        .execute(&mut *tx)
        .await?;

    // Clean up legacy BadgerScratchpad sync artifacts without touching local scratchpad data
    // or emitting a CloudKit delete for `singleton` (which BadgerSettings owns).
    sqlx::raw_sql(
        "DROP TRIGGER IF EXISTS scratchpad_sync_insert;
         DROP TRIGGER IF EXISTS scratchpad_sync_update;
         DROP TRIGGER IF EXISTS scratchpad_sync_delete;
         DELETE FROM sync_outbox WHERE RecordType = 'BadgerScratchpad';
         DELETE FROM sync_tombstones WHERE RecordType = 'BadgerScratchpad';
         DELETE FROM sync_pending_inbound WHERE RecordType = 'BadgerScratchpad';",
    )
    .execute(&mut *tx)
    .await?;

    let now = chrono::Utc::now()
        .format("%Y-%m-%dT%H:%M:%S%.3fZ")
        .to_string();
    for t in &SYNCED_TABLES {
        let columns: Vec<String> = sqlx::query_scalar("SELECT name FROM pragma_table_info(?)")
            .bind(t.table)
            .fetch_all(&mut *tx)
            .await?;
        if t.has_sync_id && !columns.iter().any(|c| c == "SyncId") {
            sqlx::raw_sql(sqlx::AssertSqlSafe(format!(
                "ALTER TABLE {} ADD COLUMN SyncId TEXT",
                t.table
            )))
            .execute(&mut *tx)
            .await?;
        }
        if !columns.iter().any(|c| c == "UpdatedAtUtc") {
            sqlx::raw_sql(sqlx::AssertSqlSafe(format!(
                "ALTER TABLE {} ADD COLUMN UpdatedAtUtc TEXT",
                t.table
            )))
            .execute(&mut *tx)
            .await?;
        }
        if t.has_sync_id {
            let ids: Vec<i64> = sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
                "SELECT id FROM {} WHERE SyncId IS NULL",
                t.table
            )))
            .fetch_all(&mut *tx)
            .await?;
            for id in ids {
                sqlx::query(sqlx::AssertSqlSafe(format!(
                    "UPDATE {} SET SyncId = ? WHERE id = ?",
                    t.table
                )))
                .bind(uuid::Uuid::new_v4().to_string())
                .bind(id)
                .execute(&mut *tx)
                .await?;
            }
            sqlx::raw_sql(sqlx::AssertSqlSafe(format!(
                "CREATE UNIQUE INDEX IF NOT EXISTS idx_{0}_sync_id ON {0}(SyncId)",
                t.table
            )))
            .execute(&mut *tx)
            .await?;
        }
        // Rows with a local `UpdatedAt` keep its moment; folders and reminders have none.
        let has_local = t.columns.contains(&"UpdatedAt");
        let rows: Vec<(String, Option<String>)> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
            "SELECT CAST(rowid AS TEXT), {} FROM {} WHERE UpdatedAtUtc IS NULL",
            if has_local { "UpdatedAt" } else { "NULL" },
            t.table
        )))
        .fetch_all(&mut *tx)
        .await?;
        for (rowid, local) in rows {
            let utc = match local {
                Some(local) => utc_from_local(&local, &chrono::Local, &now),
                None => now.clone(),
            };
            sqlx::query(sqlx::AssertSqlSafe(format!(
                "UPDATE {} SET UpdatedAtUtc = ? WHERE rowid = ?",
                t.table
            )))
            .bind(utc)
            .bind(rowid)
            .execute(&mut *tx)
            .await?;
        }
        sqlx::raw_sql(sqlx::AssertSqlSafe(sync_triggers(t)))
            .execute(&mut *tx)
            .await?;
    }
    sqlx::raw_sql(sqlx::AssertSqlSafe(settings_triggers()))
        .execute(&mut *tx)
        .await?;

    let removed: bool =
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM app_settings WHERE Key = ?)")
            .bind(APPLE_SYNC_REMOVED_KEY)
            .fetch_one(&mut *tx)
            .await?;
    if !removed {
        sqlx::raw_sql(
            "DROP TABLE IF EXISTS apple_sync_items;
             DELETE FROM app_settings WHERE Key LIKE 'apple\\_sync\\_%' ESCAPE '\\';",
        )
        .execute(&mut *tx)
        .await?;
        sqlx::query("INSERT INTO app_settings (Key, Value) VALUES (?, '1')")
            .bind(APPLE_SYNC_REMOVED_KEY)
            .execute(&mut *tx)
            .await?;
        // First run on this database: a theme or hours target set before sync existed is
        // a real choice, so it syncs. (A fresh install has neither and stays unsent.)
        sqlx::query(
            "INSERT INTO sync_meta (Key, Value) SELECT 'settings_updated_at_utc', ?
             WHERE EXISTS (SELECT 1 FROM app_settings WHERE Key IN ('theme', 'daily_target'))
             ON CONFLICT (Key) DO NOTHING",
        )
        .bind(&now)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await
}

/// SQL condition: not inside a sync pass's own writes.
const NOT_APPLYING: &str = "NOT EXISTS (SELECT 1 FROM sync_meta WHERE Key = 'applying_remote')";

/// Insert, update and delete triggers for one synced table. Recreated on every start so a
/// changed definition takes effect. With `recursive_triggers` off (the default), the
/// trigger's own `UPDATE` doesn't fire it again.
fn sync_triggers(t: &SyncedTable) -> String {
    let (table, record) = (t.table, t.record_type);
    let new_key = t.key.replace("{row}", "NEW");
    let old_key = t.key.replace("{row}", "OLD");
    let changed = t
        .columns
        .iter()
        .map(|c| format!("OLD.{c} IS NOT NEW.{c}"))
        .collect::<Vec<_>>()
        .join(" OR ");
    // Integer-keyed tables read the key back after the insert trigger filled `SyncId`.
    let (fill_ids, inserted_key) = if t.has_sync_id {
        (
            format!(
                "UPDATE {table} SET SyncId = COALESCE(SyncId, {SQL_UUID_V4}),
                     UpdatedAtUtc = COALESCE(UpdatedAtUtc, {SQL_NOW_UTC})
                 WHERE id = NEW.id AND (SyncId IS NULL OR UpdatedAtUtc IS NULL);"
            ),
            format!("(SELECT SyncId FROM {table} WHERE id = NEW.id)"),
        )
    } else {
        (
            format!(
                "UPDATE {table} SET UpdatedAtUtc = {SQL_NOW_UTC}
                 WHERE rowid = NEW.rowid AND UpdatedAtUtc IS NULL;"
            ),
            new_key.clone(),
        )
    };
    format!(
        "DROP TRIGGER IF EXISTS {table}_sync_insert;
         CREATE TRIGGER {table}_sync_insert AFTER INSERT ON {table} BEGIN
             {fill_ids}
             INSERT INTO sync_outbox (RecordType, SyncId, Rev)
                 SELECT '{record}', {inserted_key}, 1 WHERE {NOT_APPLYING}
                 ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1;
             DELETE FROM sync_tombstones WHERE RecordType = '{record}' AND SyncId = {inserted_key};
         END;
         DROP TRIGGER IF EXISTS {table}_sync_update;
         CREATE TRIGGER {table}_sync_update AFTER UPDATE ON {table}
         WHEN ({changed}) AND {NOT_APPLYING} BEGIN
             UPDATE {table} SET UpdatedAtUtc = {SQL_NOW_UTC}
                 WHERE rowid = NEW.rowid AND NEW.UpdatedAtUtc IS OLD.UpdatedAtUtc;
             INSERT INTO sync_outbox (RecordType, SyncId, Rev) SELECT '{record}', {new_key}, 1 WHERE true
                 ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1;
         END;
         DROP TRIGGER IF EXISTS {table}_sync_delete;
         CREATE TRIGGER {table}_sync_delete AFTER DELETE ON {table}
         WHEN {old_key} IS NOT NULL AND {NOT_APPLYING} BEGIN
             INSERT INTO sync_tombstones (RecordType, SyncId, DeletedAtUtc)
                 VALUES ('{record}', {old_key}, {SQL_NOW_UTC})
                 ON CONFLICT (RecordType, SyncId) DO UPDATE SET DeletedAtUtc = excluded.DeletedAtUtc;
             DELETE FROM sync_outbox WHERE RecordType = '{record}' AND SyncId = {old_key};
         END;"
    )
}

/// Theme and daily target sync as one `BadgerSettings` record. Its change time lives in
/// `sync_meta` (`settings_updated_at_utc`); never written means never pushed, so a fresh
/// install can't overwrite the settings already in iCloud.
fn settings_triggers() -> String {
    let body = format!(
        "INSERT INTO sync_meta (Key, Value) VALUES ('settings_updated_at_utc', {SQL_NOW_UTC})
             ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value;
         INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES ('BadgerSettings', 'singleton', 1)
             ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1;"
    );
    format!(
        "DROP TRIGGER IF EXISTS app_settings_sync_insert;
         CREATE TRIGGER app_settings_sync_insert AFTER INSERT ON app_settings
         WHEN NEW.Key IN ('theme', 'daily_target') AND {NOT_APPLYING} BEGIN {body} END;
         DROP TRIGGER IF EXISTS app_settings_sync_update;
         CREATE TRIGGER app_settings_sync_update AFTER UPDATE ON app_settings
         WHEN NEW.Key IN ('theme', 'daily_target') AND OLD.Value IS NOT NEW.Value AND {NOT_APPLYING}
         BEGIN {body} END;"
    )
}

/// `UpdatedAt` (naive local time) as RFC 3339 UTC with milliseconds; `fallback` when it
/// doesn't parse or falls in a DST gap or fold (never panics).
pub fn utc_from_local<Tz: chrono::TimeZone>(local: &str, tz: &Tz, fallback: &str) -> String {
    let parsed = chrono::NaiveDateTime::parse_from_str(local, "%Y-%m-%dT%H:%M:%S%.f");
    match parsed.map(|naive| tz.from_local_datetime(&naive)) {
        Ok(chrono::LocalResult::Single(at)) => at
            .with_timezone(&chrono::Utc)
            .format("%Y-%m-%dT%H:%M:%S%.3fZ")
            .to_string(),
        _ => fallback.to_string(),
    }
}

/// Numbers notes densely (0..n per folder) in the order the tree used before manual
/// sorting, for restoring older backups: pinned first, then most recently updated, then id.
pub async fn backfill_note_positions(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE notes SET Position = (
             SELECT r.Pos FROM (
                 SELECT id, ROW_NUMBER() OVER (
                     PARTITION BY FolderId ORDER BY Pinned DESC, UpdatedAt DESC, id
                 ) - 1 AS Pos
                 FROM notes
             ) r WHERE r.id = notes.id
         )",
    )
    .execute(conn)
    .await?;
    Ok(())
}

/// Folders per parent: A–Z by [`compare_folder_names`], then id.
pub async fn backfill_folder_positions(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    let mut folders: Vec<(i64, Option<i64>, String)> =
        sqlx::query_as("SELECT id, ParentId, Name FROM folders")
            .fetch_all(&mut *conn)
            .await?;
    folders.sort_by(|a, b| {
        a.1.cmp(&b.1)
            .then_with(|| compare_folder_names(&a.2, &b.2))
            .then_with(|| a.0.cmp(&b.0))
    });
    let mut parent: Option<Option<i64>> = None;
    let mut position = 0_i64;
    for (id, parent_id, _) in folders {
        if parent != Some(parent_id) {
            parent = Some(parent_id);
            position = 0;
        }
        sqlx::query("UPDATE folders SET Position = ? WHERE id = ?")
            .bind(position)
            .bind(id)
            .execute(&mut *conn)
            .await?;
        position += 1;
    }
    Ok(())
}

/// A token of a name for [`compare_folder_names`]: a run of digits or a single character.
enum NameToken<'a> {
    Number(&'a str),
    Char(char),
}

fn name_tokens(name: &str) -> Vec<NameToken<'_>> {
    let mut tokens = Vec::new();
    let mut rest = name;
    while let Some(c) = rest.chars().next() {
        if c.is_ascii_digit() {
            let end = rest
                .find(|ch: char| !ch.is_ascii_digit())
                .unwrap_or(rest.len());
            tokens.push(NameToken::Number(&rest[..end]));
            rest = &rest[end..];
        } else {
            tokens.push(NameToken::Char(c));
            rest = &rest[c.len_utf8()..];
        }
    }
    tokens
}

/// Sort key of a non-digit character: (class, weight). Spaces and punctuation (class 0)
/// sort before digits (class 1) and letters (class 2). Letters ignore case and most
/// accents; å, ä, ö (and æ, ø) follow z as in Swedish.
fn char_key(c: char) -> (u8, u32) {
    let lower = c.to_lowercase().next().unwrap_or(c);
    let folded = match lower {
        'à' | 'á' | 'â' | 'ã' | 'ā' => 'a',
        'ç' | 'č' => 'c',
        'è' | 'é' | 'ê' | 'ë' | 'ē' => 'e',
        'ì' | 'í' | 'î' | 'ï' => 'i',
        'ñ' | 'ń' => 'n',
        'ò' | 'ó' | 'ô' | 'õ' => 'o',
        'ù' | 'ú' | 'û' => 'u',
        'ü' | 'ý' | 'ÿ' => 'y',
        'š' => 's',
        'ž' => 'z',
        'æ' => 'ä',
        'ø' => 'ö',
        other => other,
    };
    match folded {
        'a'..='z' => (2, folded as u32 - 'a' as u32),
        'å' => (2, 26),
        'ä' => (2, 27),
        'ö' => (2, 28),
        other if other.is_alphabetic() => (2, 1000 + other as u32),
        other => (0, other as u32),
    }
}

/// Compares two runs of ASCII digits by value ("2" < "10"; "007" == "7").
fn compare_numbers(a: &str, b: &str) -> Ordering {
    let a = a.trim_start_matches('0');
    let b = b.trim_start_matches('0');
    a.len().cmp(&b.len()).then_with(|| a.cmp(b))
}

/// Folder-name order approximating the old A–Z tree in a Swedish locale: case-insensitive,
/// numbers compared by value ("Work 2" before "Work 10"), å < ä < ö after z.
pub fn compare_folder_names(a: &str, b: &str) -> Ordering {
    let (left, right) = (name_tokens(a), name_tokens(b));
    for (x, y) in left.iter().zip(&right) {
        let order = match (x, y) {
            (NameToken::Number(m), NameToken::Number(n)) => compare_numbers(m, n),
            (NameToken::Number(_), NameToken::Char(c)) => (1, 0).cmp(&char_key(*c)),
            (NameToken::Char(c), NameToken::Number(_)) => char_key(*c).cmp(&(1, 0)),
            (NameToken::Char(c), NameToken::Char(d)) => char_key(*c).cmp(&char_key(*d)),
        };
        if order != Ordering::Equal {
            return order;
        }
    }
    left.len().cmp(&right.len())
}

/// Rebuilds the search index when its row count differs from `notes`: the first start
/// after the index was added, or notes written by an older build. Idempotent.
pub async fn backfill_notes_fts(pool: &Pool<Sqlite>) -> Result<(), sqlx::Error> {
    let (indexed, notes): (i64, i64) =
        sqlx::query_as("SELECT (SELECT COUNT(*) FROM notes_fts), (SELECT COUNT(*) FROM notes)")
            .fetch_one(pool)
            .await?;
    if indexed == notes {
        return Ok(());
    }
    let mut tx = pool.begin().await?;
    crate::commands::notes::rebuild_index(&mut tx).await?;
    tx.commit().await?;
    Ok(())
}

/// Rebuilds the link and search indexes when the stored link-index version differs from
/// the code's: the first start after it was added, after the extraction rules changed, or
/// after an older build (which indexes JSON bodies as markdown) reset it. Idempotent.
pub async fn backfill_note_refs(pool: &Pool<Sqlite>) -> Result<(), sqlx::Error> {
    let stored: Option<String> = sqlx::query_scalar("SELECT Value FROM app_settings WHERE Key = ?")
        .bind(crate::commands::notes::NOTE_REFS_VERSION_KEY)
        .fetch_optional(pool)
        .await?;
    if stored.as_deref() == Some(crate::commands::notes::NOTE_REFS_VERSION) {
        return Ok(());
    }
    let mut tx = pool.begin().await?;
    crate::commands::notes::rebuild_index(&mut tx).await?;
    tx.commit().await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #[tokio::test]
    async fn test_schema_creates_all_tables() {
        let pool = crate::test_db().await;

        // sqlite_master lists all created objects; filter to tables
        let rows: Vec<(String,)> =
            sqlx::query_as("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
                .fetch_all(&pool)
                .await
                .expect("sqlite_master query failed");

        let names: Vec<&str> = rows.iter().map(|(n,)| n.as_str()).collect();
        assert!(names.contains(&"customers"), "customers table missing");
        assert!(names.contains(&"projects"), "projects table missing");
        assert!(names.contains(&"issues"), "issues table missing");
        assert!(
            names.contains(&"time_entries"),
            "time_entries table missing"
        );
        assert!(names.contains(&"tasks"), "tasks table missing");
        assert!(
            names.contains(&"task_reminders"),
            "task_reminders table missing"
        );
        assert!(!names.contains(&"todos"), "todos table is gone");
        assert!(!names.contains(&"reminders"), "reminders table is gone");
        assert!(
            names.contains(&"app_settings"),
            "app_settings table missing"
        );
        assert!(names.contains(&"folders"), "folders table missing");
        assert!(names.contains(&"notes"), "notes table missing");
        assert!(names.contains(&"note_refs"), "note_refs table missing");
        assert!(names.contains(&"scratchpad"), "scratchpad table missing");
        assert!(
            names.contains(&"note_embeddings"),
            "note_embeddings table missing"
        );
    }

    #[tokio::test]
    async fn test_task_checks_and_links() {
        let pool = crate::test_db().await;
        sqlx::raw_sql(
            "INSERT INTO customers (id, Name) VALUES (1, 'C');
             INSERT INTO projects (id, CustomerId, Name) VALUES (1, 1, 'P');
             INSERT INTO issues (id, ProjectId, Title) VALUES (1, 1, 'I');
             INSERT INTO notes (id, Title, CreatedAt, UpdatedAt) VALUES (1, 'N', 'x', 'x');
             INSERT INTO tasks (id, Title, IssueId, NoteId, CreatedAt, UpdatedAt)
                 VALUES (1, 'T', 1, 1, 'x', 'x');
             INSERT INTO task_reminders (TaskId, OffsetMinutes, CreatedAt) VALUES (1, 0, 'x');
             INSERT INTO task_reminders (TaskId, At, CreatedAt) VALUES (1, '2026-11-20T09:00:00.000', 'x');",
        )
        .execute(&pool)
        .await
        .unwrap();
        let bad = [
            "INSERT INTO tasks (Title, DueTime, CreatedAt, UpdatedAt) VALUES ('t', '09:00', 'x', 'x')",
            "INSERT INTO tasks (Title, Repeat, CreatedAt, UpdatedAt) VALUES ('t', 'daily', 'x', 'x')",
            "INSERT INTO tasks (Title, Done, CreatedAt, UpdatedAt) VALUES ('t', 2, 'x', 'x')",
            "INSERT INTO task_reminders (TaskId, CreatedAt) VALUES (1, 'x')",
            "INSERT INTO task_reminders (TaskId, OffsetMinutes, At, CreatedAt) VALUES (1, 0, 'y', 'x')",
            "INSERT INTO task_reminders (TaskId, OffsetMinutes, State, CreatedAt) VALUES (1, 0, 'fired', 'x')",
            "INSERT INTO task_reminders (TaskId, OffsetMinutes, CreatedAt) VALUES (1, -5, 'x')",
            "INSERT INTO task_reminders (TaskId, OffsetMinutes, CreatedAt) VALUES (42, 0, 'x')",
        ];
        for sql in bad {
            assert!(sqlx::query(sql).execute(&pool).await.is_err(), "{sql}");
        }

        // Deleting the issue or the note unlinks the task; deleting the task deletes its
        // reminders.
        sqlx::raw_sql("DELETE FROM customers; DELETE FROM notes;")
            .execute(&pool)
            .await
            .unwrap();
        let links: (Option<i64>, Option<i64>) =
            sqlx::query_as("SELECT IssueId, NoteId FROM tasks WHERE id = 1")
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(links, (None, None));
        sqlx::query("DELETE FROM tasks")
            .execute(&pool)
            .await
            .unwrap();
        let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM task_reminders")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(left, 0);
    }

    async fn object_names(pool: &sqlx::SqlitePool, kind: &str) -> Vec<String> {
        sqlx::query_as::<_, (String,)>(
            "SELECT name FROM sqlite_master WHERE type = ? AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .bind(kind)
        .fetch_all(pool)
        .await
        .unwrap()
        .into_iter()
        .map(|(n,)| n)
        .collect()
    }

    /// Unique DB file under the OS temp dir; removed (with WAL/SHM siblings) on drop.
    struct TempDb(std::path::PathBuf);

    impl TempDb {
        fn new(tag: &str) -> Self {
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let name = format!("badger-{tag}-{}-{nanos}.db", std::process::id());
            TempDb(std::env::temp_dir().join(name))
        }
    }

    impl Drop for TempDb {
        fn drop(&mut self) {
            for suffix in ["", "-wal", "-shm"] {
                let mut p = self.0.clone().into_os_string();
                p.push(suffix);
                let _ = std::fs::remove_file(p);
            }
        }
    }

    async fn assert_notes_schema(pool: &sqlx::SqlitePool) {
        let tables = object_names(pool, "table").await;
        assert!(tables.contains(&"folders".to_string()), "folders missing");
        assert!(tables.contains(&"notes".to_string()), "notes missing");
        let indexes = object_names(pool, "index").await;
        for idx in ["idx_folders_parent", "idx_notes_folder", "idx_notes_title"] {
            assert!(indexes.contains(&idx.to_string()), "{idx} missing");
        }
    }

    #[tokio::test]
    async fn test_init_db_creates_notes_schema_on_fresh_file_and_is_idempotent() {
        let db = TempDb::new("fresh");
        let pool = super::init_db(&db.0).await.unwrap();
        assert_notes_schema(&pool).await;
        let before = (
            object_names(&pool, "table").await,
            object_names(&pool, "index").await,
        );
        pool.close().await;

        let pool = super::init_db(&db.0).await.unwrap(); // second run is a no-op
        let after = (
            object_names(&pool, "table").await,
            object_names(&pool, "index").await,
        );
        assert_eq!(before, after);
        pool.close().await;
    }

    #[tokio::test]
    async fn test_init_db_adds_notes_schema_to_pre_notes_file() {
        let db = TempDb::new("pre-notes");
        {
            use sqlx::sqlite::{SqliteConnectOptions, SqlitePoolOptions};
            let opts = SqliteConnectOptions::new()
                .filename(&db.0)
                .create_if_missing(true);
            let pool = SqlitePoolOptions::new().connect_with(opts).await.unwrap();
            // Pre-notes shape: everything in SCHEMA_SQL before `folders`.
            let old_schema = super::SCHEMA_SQL
                .split("CREATE TABLE IF NOT EXISTS folders")
                .next()
                .unwrap();
            sqlx::raw_sql(old_schema).execute(&pool).await.unwrap();
            sqlx::query("INSERT INTO customers (Name) VALUES ('Kept')")
                .execute(&pool)
                .await
                .unwrap();
            assert!(!object_names(&pool, "table")
                .await
                .contains(&"notes".to_string()));
            pool.close().await;
        }

        let pool = super::init_db(&db.0).await.unwrap();
        assert_notes_schema(&pool).await;
        let kept: (String,) = sqlx::query_as("SELECT Name FROM customers")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(kept.0, "Kept");
        pool.close().await;
        let pool = super::init_db(&db.0).await.unwrap();
        assert_notes_schema(&pool).await;
        pool.close().await;
    }

    #[tokio::test]
    async fn test_init_db_backfills_search_index_for_existing_notes() {
        let db = TempDb::new("pre-fts");
        {
            use sqlx::sqlite::{SqliteConnectOptions, SqlitePoolOptions};
            let opts = SqliteConnectOptions::new()
                .filename(&db.0)
                .create_if_missing(true);
            let pool = SqlitePoolOptions::new().connect_with(opts).await.unwrap();
            // Pre-search shape: everything in SCHEMA_SQL before the FTS table.
            let old_schema = super::SCHEMA_SQL
                .split("-- Derived search index")
                .next()
                .unwrap();
            sqlx::raw_sql(old_schema).execute(&pool).await.unwrap();
            sqlx::query(
                "INSERT INTO notes (Title, Body, CreatedAt, UpdatedAt) \
                 VALUES ('Old note', 'remember the **quarterly** numbers', 'x', 'x')",
            )
            .execute(&pool)
            .await
            .unwrap();
            pool.close().await;
        }

        for _ in 0..2 {
            // second run: populated index is left alone
            let pool = super::init_db(&db.0).await.unwrap();
            let hits = crate::commands::notes::inner_search_notes("quarterly", None, &pool)
                .await
                .unwrap();
            assert_eq!(hits.len(), 1);
            assert_eq!(hits[0].note.title, "Old note");
            let stats = crate::commands::notes::inner_search_index_stats(&pool)
                .await
                .unwrap();
            assert_eq!(stats.notes, 1);
            pool.close().await;
        }

        // A partly stale index (a note written by a build without the index) is repaired.
        let pool = super::init_db(&db.0).await.unwrap();
        sqlx::query(
            "INSERT INTO notes (Title, Body, CreatedAt, UpdatedAt) VALUES ('Unindexed', 'x', 'x', 'x')",
        )
        .execute(&pool)
        .await
        .unwrap();
        pool.close().await;
        let pool = super::init_db(&db.0).await.unwrap();
        let hits = crate::commands::notes::inner_search_notes("unindexed", None, &pool)
            .await
            .unwrap();
        assert_eq!(hits.len(), 1);
        pool.close().await;
    }

    async fn ref_rows(pool: &sqlx::SqlitePool) -> Vec<(String, String)> {
        sqlx::query_as("SELECT Kind, Target FROM note_refs ORDER BY Kind, Target")
            .fetch_all(pool)
            .await
            .unwrap()
    }

    async fn refs_version(pool: &sqlx::SqlitePool) -> Option<String> {
        sqlx::query_scalar("SELECT Value FROM app_settings WHERE Key = 'note_refs_version'")
            .fetch_optional(pool)
            .await
            .unwrap()
    }

    #[tokio::test]
    async fn test_init_db_builds_link_index_only_when_its_version_changes() {
        let db = TempDb::new("pre-refs");
        {
            use sqlx::sqlite::{SqliteConnectOptions, SqlitePoolOptions};
            let opts = SqliteConnectOptions::new()
                .filename(&db.0)
                .create_if_missing(true);
            let pool = SqlitePoolOptions::new().connect_with(opts).await.unwrap();
            // Pre-links shape: everything in SCHEMA_SQL before `note_refs`; the search
            // index is complete, so only the version can trigger the build.
            let old_schema = super::SCHEMA_SQL
                .split("-- Derived link index")
                .next()
                .unwrap();
            sqlx::raw_sql(old_schema).execute(&pool).await.unwrap();
            sqlx::query(
                "INSERT INTO notes (Title, Body, CreatedAt, UpdatedAt) \
                 VALUES ('Old note', 'see #Acme and [[Plan]] `#code`', 'x', 'x')",
            )
            .execute(&pool)
            .await
            .unwrap();
            let mut conn = pool.acquire().await.unwrap();
            sqlx::query("INSERT INTO notes_fts (rowid, Title, Body) VALUES (1, 'Old note', 'x')")
                .execute(&mut *conn)
                .await
                .unwrap();
            drop(conn);
            pool.close().await;
        }

        let pool = super::init_db(&db.0).await.unwrap();
        let expected = vec![
            ("link".to_string(), "plan".to_string()),
            ("tag".to_string(), "acme".to_string()),
        ];
        assert_eq!(ref_rows(&pool).await, expected);
        assert_eq!(
            refs_version(&pool).await.as_deref(),
            Some(crate::commands::notes::NOTE_REFS_VERSION)
        );
        // Same version: a drifted index is left alone (Settings › Rebuild repairs it).
        sqlx::query("DELETE FROM note_refs")
            .execute(&pool)
            .await
            .unwrap();
        pool.close().await;
        let pool = super::init_db(&db.0).await.unwrap();
        assert!(ref_rows(&pool).await.is_empty());

        // An old version rebuilds it.
        sqlx::query("UPDATE app_settings SET Value = '0' WHERE Key = 'note_refs_version'")
            .execute(&pool)
            .await
            .unwrap();
        pool.close().await;
        let pool = super::init_db(&db.0).await.unwrap();
        assert_eq!(ref_rows(&pool).await, expected);
        pool.close().await;
    }

    #[tokio::test]
    async fn test_init_db_clears_json_bodies_from_indexes_after_a_downgrade() {
        let db = TempDb::new("downgrade");
        let pool = super::init_db(&db.0).await.unwrap();
        assert_eq!(
            refs_version(&pool).await.as_deref(),
            Some(crate::commands::notes::NOTE_REFS_VERSION)
        );
        // An older build ran: it indexed a JSON note's body as markdown and reset the
        // version to its own.
        sqlx::raw_sql(
            "INSERT INTO notes (id, Title, Body, CreatedAt, UpdatedAt, Kind)
                 VALUES (1, 'Data', '{\"k\": \"zebracorn #tag [[Plan]]\"}', 'x', 'x', 'json');
             INSERT INTO notes_fts (rowid, Title, Body) VALUES (1, 'Data', 'zebracorn');
             INSERT INTO note_refs (NoteId, Kind, Target) VALUES (1, 'tag', 'tag');
             UPDATE app_settings SET Value = '1' WHERE Key = 'note_refs_version';",
        )
        .execute(&pool)
        .await
        .unwrap();
        pool.close().await;

        let pool = super::init_db(&db.0).await.unwrap();
        assert!(ref_rows(&pool).await.is_empty());
        let body: String = sqlx::query_scalar("SELECT Body FROM notes_fts WHERE rowid = 1")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(body, "");
        let hits = crate::commands::notes::inner_search_notes("data", None, &pool)
            .await
            .unwrap();
        assert_eq!(hits.len(), 1, "title still searchable");
        assert_eq!(
            refs_version(&pool).await.as_deref(),
            Some(crate::commands::notes::NOTE_REFS_VERSION)
        );
        pool.close().await;
    }

    #[tokio::test]
    async fn test_deleting_note_cascades_to_its_embeddings() {
        let pool = crate::test_db().await;
        sqlx::raw_sql(
            "INSERT INTO notes (id, Title, CreatedAt, UpdatedAt) VALUES (1, 'A', 'x', 'x'), (2, 'B', 'x', 'x');
             INSERT INTO note_embeddings (NoteId, ChunkIndex, ContentHash, ModelId, ChunkText, Vector)
                 VALUES (1, 0, 'h', 'm', '', x''), (1, 1, 'h', 'm', '', x''), (2, 0, 'h', 'm', '', x'');",
        )
        .execute(&pool)
        .await
        .unwrap();
        sqlx::query("DELETE FROM notes WHERE id = 1")
            .execute(&pool)
            .await
            .unwrap();
        let left: Vec<(i64,)> = sqlx::query_as("SELECT NoteId FROM note_embeddings")
            .fetch_all(&pool)
            .await
            .unwrap();
        assert_eq!(left, vec![(2,)]);
    }

    #[tokio::test]
    async fn test_deleting_folder_nulls_children_and_keeps_notes() {
        let pool = crate::test_db().await;
        sqlx::raw_sql(
            "INSERT INTO folders (id, ParentId, Name) VALUES (1, NULL, 'Parent'), (2, 1, 'Child');
             INSERT INTO notes (id, FolderId, Title, CreatedAt, UpdatedAt)
                 VALUES (1, 1, 'In parent', 'x', 'x'), (2, 2, 'In child', 'x', 'x');",
        )
        .execute(&pool)
        .await
        .unwrap();

        sqlx::query("DELETE FROM folders WHERE id = 1")
            .execute(&pool)
            .await
            .unwrap();

        let child: (Option<i64>,) = sqlx::query_as("SELECT ParentId FROM folders WHERE id = 2")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(child.0, None, "child folder must be detached, not deleted");
        let notes: Vec<(i64, Option<i64>)> =
            sqlx::query_as("SELECT id, FolderId FROM notes ORDER BY id")
                .fetch_all(&pool)
                .await
                .unwrap();
        assert_eq!(notes, vec![(1, None), (2, Some(2))]);
    }

    #[test]
    fn folder_names_compare_case_insensitively_naturally_and_swedish() {
        let mut names = vec![
            "Ödla", "b", "Work 10", "Zebra", "Ärende", "A", "Åsa", "work 2", "éclair", "a",
            "Work 2b", "_misc", "2024",
        ];
        names.sort_by(|a, b| super::compare_folder_names(a, b));
        assert_eq!(
            names,
            vec![
                "_misc", "2024", "A", "a", "b", "éclair", "work 2", "Work 2b", "Work 10", "Zebra",
                "Åsa", "Ärende", "Ödla"
            ]
        );
        assert_eq!(
            super::compare_folder_names("Item 007", "item 7"),
            std::cmp::Ordering::Equal
        );
    }

    #[tokio::test]
    async fn test_fk_pragma_enabled() {
        let pool = crate::test_db().await;

        // PRAGMA foreign_keys returns 0 or 1
        let row: (i64,) = sqlx::query_as("PRAGMA foreign_keys")
            .fetch_one(&pool)
            .await
            .expect("PRAGMA foreign_keys failed");

        assert_eq!(row.0, 1, "Foreign keys must be ON (1), got 0");
    }

    #[tokio::test]
    async fn test_app_settings_schema_uses_expected_columns() {
        let pool = crate::test_db().await;

        // PRAGMA table_info columns: cid, name, type, notnull, dflt_value, pk
        type TableInfoRow = (i64, String, String, i64, Option<String>, i64);

        let rows: Vec<TableInfoRow> = sqlx::query_as("PRAGMA table_info(app_settings)")
            .fetch_all(&pool)
            .await
            .expect("PRAGMA table_info(app_settings) failed");

        assert_eq!(
            rows.len(),
            2,
            "app_settings should have exactly two columns"
        );

        let (_, key_name, key_type, key_not_null, _, key_pk) = &rows[0];
        assert_eq!(key_name, "Key");
        assert_eq!(key_type, "TEXT");
        assert_eq!(
            *key_not_null, 0,
            "Key should not be declared NOT NULL separately"
        );
        assert_eq!(*key_pk, 1, "Key should be the primary key");

        let (_, value_name, value_type, value_not_null, _, value_pk) = &rows[1];
        assert_eq!(value_name, "Value");
        assert_eq!(value_type, "TEXT");
        assert_eq!(*value_not_null, 1, "Value should be NOT NULL");
        assert_eq!(*value_pk, 0, "Value should not be part of the primary key");
    }
    // ── iCloud Sync migration ────────────────────────────────────────────────

    /// A database as the last pre-sync release left it: `MacOnly`, Apple Reminders pairings
    /// and settings, a row in every synced table. The pool stays open so the WAL is live.
    async fn pre_sync_db(path: &std::path::Path) -> sqlx::SqlitePool {
        use sqlx::sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions};
        let opts = SqliteConnectOptions::new()
            .filename(path)
            .create_if_missing(true)
            .journal_mode(SqliteJournalMode::Wal)
            .foreign_keys(true);
        let pool = SqlitePoolOptions::new()
            .max_connections(1)
            .connect_with(opts)
            .await
            .unwrap();
        sqlx::raw_sql(super::SCHEMA_SQL)
            .execute(&pool)
            .await
            .unwrap();
        sqlx::raw_sql(
            "PRAGMA wal_autocheckpoint = 0;
             ALTER TABLE tasks ADD COLUMN MacOnly INTEGER NOT NULL DEFAULT 0 CHECK (MacOnly IN (0, 1));
             CREATE TABLE apple_sync_items (id INTEGER PRIMARY KEY AUTOINCREMENT, BadgerId INTEGER NOT NULL,
                 EkId TEXT NOT NULL, BadgerSnap TEXT NOT NULL, PhoneSnap TEXT NOT NULL, SyncedAt TEXT NOT NULL);
             INSERT INTO apple_sync_items (BadgerId, EkId, BadgerSnap, PhoneSnap, SyncedAt) VALUES (7, 'ek', '{}', '{}', 'x');
             INSERT INTO app_settings (Key, Value) VALUES ('apple_sync_enabled', 'true'), ('apple_sync_list_id', 'cal'), ('theme', 'dark');
             INSERT INTO folders (id, ParentId, Name, Position) VALUES (3, NULL, 'Work', 0), (4, 3, 'Sub', 0);
             INSERT INTO notes (id, FolderId, Title, Body, CreatedAt, UpdatedAt) VALUES
                 (5, 4, 'Plan', 'b', '2026-01-10T09:00:00.000', '2026-01-10T09:30:00.000'),
                 (6, NULL, 'Other', '', '2026-01-10T09:00:00.000', 'garbage');
             INSERT INTO tasks (id, Title, NoteId, MacOnly, CreatedAt, UpdatedAt) VALUES
                 (7, 'Call', 5, 1, '2026-01-10T09:00:00.000', '2026-01-10T10:00:00.000');
             INSERT INTO task_reminders (id, TaskId, OffsetMinutes, CreatedAt) VALUES (8, 7, 15, '2026-01-10T09:00:00.000');
             INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES ('2026-01-09', 'h', '2026-01-09T17:00:00.000', '2026-01-09T17:00:00.000');
             INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 's', '2026-01-10T08:00:00.000');",
        )
        .execute(&pool)
        .await
        .unwrap();
        pool
    }

    async fn sync_ids(pool: &sqlx::SqlitePool, table: &str) -> Vec<(i64, Option<String>)> {
        sqlx::query_as(sqlx::AssertSqlSafe(format!(
            "SELECT id, SyncId FROM {table} ORDER BY id"
        )))
        .fetch_all(pool)
        .await
        .unwrap()
    }

    fn is_uuid_v4(id: &str) -> bool {
        id.len() == 36 && uuid::Uuid::parse_str(id).is_ok_and(|u| u.get_version_num() == 4)
    }

    /// `badger.db` in its own temp folder, so the snapshot beside it is private to the test.
    struct TempDir(std::path::PathBuf);

    impl TempDir {
        fn new(tag: &str) -> Self {
            let dir = TempDb::new(tag).0.with_extension("dir");
            std::fs::create_dir_all(&dir).unwrap();
            TempDir(dir)
        }
        fn db(&self) -> std::path::PathBuf {
            self.0.join("badger.db")
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[tokio::test]
    async fn test_sync_migration_upgrades_a_pre_sync_file_in_place() {
        let dir = TempDir::new("presync");
        let db = TempDb(dir.db());
        let snapshot = db.0.with_file_name(super::PRE_SYNC_SNAPSHOT);
        let old = pre_sync_db(&db.0).await; // still open: the rows sit in the WAL

        let pool = super::init_db(&db.0).await.unwrap();

        // Every row and integer id survives; MacOnly stays on the old table.
        for (table, ids) in [
            ("folders", vec![3, 4]),
            ("notes", vec![5, 6]),
            ("tasks", vec![7]),
            ("task_reminders", vec![8]),
        ] {
            let rows = sync_ids(&pool, table).await;
            assert_eq!(rows.iter().map(|r| r.0).collect::<Vec<_>>(), ids, "{table}");
            for (_, id) in &rows {
                assert!(id.as_deref().is_some_and(is_uuid_v4), "{table}: {id:?}");
            }
        }
        let mac_only: i64 = sqlx::query_scalar("SELECT MacOnly FROM tasks WHERE id = 7")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(mac_only, 1);
        let all: Vec<String> = sqlx::query_scalar(
            "SELECT SyncId FROM folders UNION ALL SELECT SyncId FROM notes
             UNION ALL SELECT SyncId FROM tasks UNION ALL SELECT SyncId FROM task_reminders",
        )
        .fetch_all(&pool)
        .await
        .unwrap();
        let unique: std::collections::HashSet<_> = all.iter().collect();
        assert_eq!(unique.len(), all.len(), "SyncIds are unique");

        // UpdatedAtUtc: converted from local UpdatedAt where it parses, else now.
        let note: String = sqlx::query_scalar("SELECT UpdatedAtUtc FROM notes WHERE id = 5")
            .fetch_one(&pool)
            .await
            .unwrap();
        let fallback = chrono::Utc::now()
            .format("%Y-%m-%dT%H:%M:%S%.3fZ")
            .to_string();
        assert_eq!(
            note,
            super::utc_from_local("2026-01-10T09:30:00.000", &chrono::Local, &fallback)
        );
        for table in ["folders", "notes", "tasks", "task_reminders", "handovers"] {
            let stamps: Vec<Option<String>> = sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
                "SELECT UpdatedAtUtc FROM {table}"
            )))
            .fetch_all(&pool)
            .await
            .unwrap();
            assert!(!stamps.is_empty(), "{table}");
            for stamp in stamps {
                let stamp = stamp.unwrap_or_default();
                assert!(
                    chrono::DateTime::parse_from_rfc3339(&stamp).is_ok() && stamp.ends_with('Z'),
                    "{table}: {stamp}"
                );
            }
        }

        // Apple Reminders leftovers are gone, once, behind a marker.
        assert!(!object_names(&pool, "table")
            .await
            .contains(&"apple_sync_items".to_string()));
        let keys: Vec<String> = sqlx::query_scalar(
            "SELECT Key FROM app_settings WHERE Key LIKE 'apple%' OR Key = 'theme' ORDER BY Key",
        )
        .fetch_all(&pool)
        .await
        .unwrap();
        assert_eq!(keys, vec!["apple_sync_removed", "theme"]);
        // The customised theme is sent on the first sync, not only after its next change.
        let settings_stamp: Option<String> =
            sqlx::query_scalar("SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc'")
                .fetch_optional(&pool)
                .await
                .unwrap();
        assert!(settings_stamp.is_some_and(|s| s.ends_with('Z')));
        for table in [
            "sync_tombstones",
            "sync_meta",
            "sync_pending_inbound",
            "sync_outbox",
        ] {
            assert!(
                object_names(&pool, "table")
                    .await
                    .contains(&table.to_string()),
                "{table}"
            );
        }

        // The snapshot sits beside the database and holds the pre-migration data (WAL included).
        let copy = sqlx::SqlitePool::connect(&format!("sqlite:{}?mode=ro", snapshot.display()))
            .await
            .unwrap();
        let (pairings, notes): (i64, i64) = sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM apple_sync_items), (SELECT COUNT(*) FROM notes)",
        )
        .fetch_one(&copy)
        .await
        .unwrap();
        assert_eq!((pairings, notes), (1, 2));
        copy.close().await;

        // Idempotent: a second start keeps the ids, and a downgrade's recreated table survives.
        let before = sync_ids(&pool, "notes").await;
        pool.close().await;
        old.close().await;
        sqlx::raw_sql("CREATE TABLE apple_sync_items (id INTEGER PRIMARY KEY)")
            .execute(&super::init_db(&db.0).await.unwrap())
            .await
            .unwrap();
        let pool = super::init_db(&db.0).await.unwrap();
        assert_eq!(sync_ids(&pool, "notes").await, before);
        assert!(object_names(&pool, "table")
            .await
            .contains(&"apple_sync_items".to_string()));
        pool.close().await;
    }

    #[tokio::test]
    async fn test_fresh_file_gets_sync_schema_without_a_snapshot() {
        let dir = TempDir::new("fresh-sync");
        let db = TempDb(dir.db());
        let snapshot = db.0.with_file_name(super::PRE_SYNC_SNAPSHOT);
        let pool = super::init_db(&db.0).await.unwrap();
        assert!(!snapshot.exists(), "nothing to protect on a fresh file");
        let settings_stamp: Option<String> =
            sqlx::query_scalar("SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc'")
                .fetch_optional(&pool)
                .await
                .unwrap();
        assert_eq!(
            settings_stamp, None,
            "a fresh install must not clobber iCloud's settings"
        );
        sqlx::query("INSERT INTO folders (Name) VALUES ('A')")
            .execute(&pool)
            .await
            .unwrap();
        let rows = sync_ids(&pool, "folders").await;
        assert!(rows[0].1.as_deref().is_some_and(is_uuid_v4));
    }

    /// A zone where every local time is in a gap (or, with `fold`, ambiguous).
    #[derive(Clone)]
    struct GapZone {
        fold: bool,
    }

    impl chrono::TimeZone for GapZone {
        type Offset = chrono::FixedOffset;
        fn from_offset(_: &chrono::FixedOffset) -> Self {
            GapZone { fold: false }
        }
        fn offset_from_local_date(
            &self,
            _: &chrono::NaiveDate,
        ) -> chrono::LocalResult<chrono::FixedOffset> {
            chrono::LocalResult::None
        }
        fn offset_from_local_datetime(
            &self,
            _: &chrono::NaiveDateTime,
        ) -> chrono::LocalResult<chrono::FixedOffset> {
            let hour = chrono::FixedOffset::east_opt(3600).unwrap();
            let two = chrono::FixedOffset::east_opt(7200).unwrap();
            if self.fold {
                chrono::LocalResult::Ambiguous(two, hour)
            } else {
                chrono::LocalResult::None
            }
        }
        fn offset_from_utc_date(&self, _: &chrono::NaiveDate) -> chrono::FixedOffset {
            chrono::FixedOffset::east_opt(3600).unwrap()
        }
        fn offset_from_utc_datetime(&self, _: &chrono::NaiveDateTime) -> chrono::FixedOffset {
            chrono::FixedOffset::east_opt(3600).unwrap()
        }
    }

    #[test]
    fn utc_from_local_converts_and_falls_back_on_gaps_folds_and_garbage() {
        let plus_one = chrono::FixedOffset::east_opt(3600).unwrap();
        let fb = "2026-12-10T00:00:00.000Z";
        assert_eq!(
            super::utc_from_local("2026-03-29T02:30:15.250", &plus_one, fb),
            "2026-03-29T01:30:15.250Z"
        );
        assert_eq!(
            super::utc_from_local("2026-03-29T02:30:15", &plus_one, fb),
            "2026-03-29T01:30:15.000Z",
            "seconds without millis"
        );
        assert_eq!(
            super::utc_from_local("2026-03-29T02:30:00.000", &GapZone { fold: false }, fb),
            fb
        );
        assert_eq!(
            super::utc_from_local("2026-10-25T02:30:00.000", &GapZone { fold: true }, fb),
            fb
        );
        assert_eq!(super::utc_from_local("garbage", &plus_one, fb), fb);
    }

    // ── iCloud Sync triggers ─────────────────────────────────────────────────

    const OLD_UTC: &str = "2000-01-01T00:00:00.000Z";

    async fn utc_of(pool: &sqlx::SqlitePool, table: &str, id: i64) -> String {
        sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
            "SELECT UpdatedAtUtc FROM {table} WHERE id = ?"
        )))
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
    }

    async fn outbox(pool: &sqlx::SqlitePool) -> Vec<(String, i64)> {
        sqlx::query_as("SELECT RecordType, Rev FROM sync_outbox ORDER BY RecordType")
            .fetch_all(pool)
            .await
            .unwrap()
    }

    async fn tombstones(pool: &sqlx::SqlitePool) -> Vec<(String, String)> {
        sqlx::query_as("SELECT RecordType, SyncId FROM sync_tombstones ORDER BY RecordType, SyncId")
            .fetch_all(pool)
            .await
            .unwrap()
    }

    async fn exec(pool: &sqlx::SqlitePool, sql: &str) {
        sqlx::raw_sql(sqlx::AssertSqlSafe(sql.to_string()))
            .execute(pool)
            .await
            .unwrap();
    }

    /// Folder 1 › folder 2 › note 1; task 1 (linked to note 1) with reminder 1; a handover and
    /// the scratchpad. Then the outbox is cleared and every stamp set to [`OLD_UTC`].
    async fn synced_rows(pool: &sqlx::SqlitePool) {
        exec(
            pool,
            "INSERT INTO folders (id, ParentId, Name) VALUES (1, NULL, 'A'), (2, 1, 'B');
             INSERT INTO notes (id, FolderId, Title, CreatedAt, UpdatedAt) VALUES (1, 2, 'N', 'c', 'u');
             INSERT INTO tasks (id, Title, NoteId, CreatedAt, UpdatedAt) VALUES (1, 'T', 1, 'c', 'u');
             INSERT INTO task_reminders (id, TaskId, OffsetMinutes, CreatedAt) VALUES (1, 1, 5, 'c');
             INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES ('2026-12-08', 'h', 'c', 'u');
             INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 's', 'u');",
        )
        .await;
        let mut stamps = String::from("DELETE FROM sync_outbox;");
        for table in ["folders", "notes", "tasks", "task_reminders", "handovers"] {
            stamps.push_str(&format!("UPDATE {table} SET UpdatedAtUtc = '{OLD_UTC}';"));
        }
        exec(pool, &stamps).await;
    }

    #[tokio::test]
    async fn test_sync_triggers_stamp_and_queue_local_inserts() {
        let pool = crate::test_db().await;
        exec(
            &pool,
            "INSERT INTO folders (id, Name) VALUES (1, 'A');
             INSERT INTO notes (id, Title, CreatedAt, UpdatedAt) VALUES (1, 'N', 'c', 'u');
             INSERT INTO tasks (id, Title, CreatedAt, UpdatedAt) VALUES (1, 'T', 'c', 'u');
             INSERT INTO task_reminders (TaskId, OffsetMinutes, CreatedAt) VALUES (1, 5, 'c');
             INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES ('2026-12-08', 'h', 'c', 'u');
             INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 's', 'u');",
        )
        .await;
        let queued: Vec<(String, String)> =
            sqlx::query_as("SELECT RecordType, SyncId FROM sync_outbox ORDER BY RecordType")
                .fetch_all(&pool)
                .await
                .unwrap();
        let types: Vec<&str> = queued.iter().map(|q| q.0.as_str()).collect();
        assert_eq!(
            types,
            [
                "BadgerFolder",
                "BadgerHandover",
                "BadgerNote",
                "BadgerTask",
                "BadgerTaskReminder"
            ]
        );
        assert!(queued
            .iter()
            .any(|q| q == &("BadgerHandover".into(), "2026-12-08".into())));
        assert!(!queued.iter().any(|q| q.0 == "BadgerScratchpad"));
        let note_id: String = sqlx::query_scalar("SELECT SyncId FROM notes")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert!(is_uuid_v4(&note_id), "{note_id}");
        assert!(queued.iter().any(|q| q.1 == note_id));
        let stamp = utc_of(&pool, "notes", 1).await;
        assert!(
            chrono::DateTime::parse_from_rfc3339(&stamp).is_ok(),
            "{stamp}"
        );

        // A row that brings its own SyncId and stamp (restore, inbound sync) keeps them.
        exec(&pool, &format!("INSERT INTO notes (id, Title, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc) VALUES (2, 'M', 'c', 'u', 'given', '{OLD_UTC}')")).await;
        let kept: (String, String) =
            sqlx::query_as("SELECT SyncId, UpdatedAtUtc FROM notes WHERE id = 2")
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(kept, ("given".to_string(), OLD_UTC.to_string()));
    }

    #[tokio::test]
    async fn test_sync_triggers_bump_only_real_changes_and_keep_updated_at() {
        let pool = crate::test_db().await;
        synced_rows(&pool).await;
        exec(
            &pool,
            "UPDATE notes SET Position = Position, Pinned = 0 WHERE id = 1",
        )
        .await;
        assert_eq!(utc_of(&pool, "notes", 1).await, OLD_UTC, "nothing changed");
        assert!(outbox(&pool).await.is_empty());

        exec(&pool, "UPDATE notes SET Position = 3 WHERE id = 1").await;
        assert_ne!(utc_of(&pool, "notes", 1).await, OLD_UTC);
        let updated_at: String = sqlx::query_scalar("SELECT UpdatedAt FROM notes WHERE id = 1")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(updated_at, "u", "the local edit time is untouched");
        exec(&pool, "UPDATE notes SET Pinned = 1 WHERE id = 1").await;
        assert_eq!(outbox(&pool).await, vec![("BadgerNote".to_string(), 2)]);

        exec(
            &pool,
            "UPDATE task_reminders SET State = 'sent', FiredFor = 'x'",
        )
        .await;
        assert_ne!(utc_of(&pool, "task_reminders", 1).await, OLD_UTC);
        exec(&pool, "UPDATE handovers SET DismissedAt = 'd'").await;
        let stamp: String = sqlx::query_scalar("SELECT UpdatedAtUtc FROM handovers")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_ne!(stamp, OLD_UTC);
    }

    #[tokio::test]
    async fn test_migrate_cloud_sync_cleans_up_legacy_scratchpad_sync_artifacts() {
        let pool = crate::test_db().await;
        exec(
            &pool,
            "INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 'keep me', 'u');
             CREATE TRIGGER scratchpad_sync_insert AFTER INSERT ON scratchpad BEGIN SELECT 1; END;
             CREATE TRIGGER scratchpad_sync_update AFTER UPDATE ON scratchpad BEGIN SELECT 1; END;
             CREATE TRIGGER scratchpad_sync_delete AFTER DELETE ON scratchpad BEGIN SELECT 1; END;
             INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES ('BadgerScratchpad', 'singleton', 3);
             INSERT INTO sync_tombstones (RecordType, SyncId, DeletedAtUtc) VALUES ('BadgerScratchpad', 'singleton', '2026-01-01T00:00:00.000Z');
             INSERT INTO sync_pending_inbound (RecordType, SyncId, PayloadJson, UpdatedAtUtc) VALUES ('BadgerScratchpad', 'singleton', '{}', '2026-01-01T00:00:00.000Z');
             INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES ('BadgerSettings', 'singleton', 1);",
        )
        .await;

        super::migrate_cloud_sync(&pool).await.unwrap();

        let triggers = object_names(&pool, "trigger").await;
        for name in [
            "scratchpad_sync_insert",
            "scratchpad_sync_update",
            "scratchpad_sync_delete",
        ] {
            assert!(!triggers.contains(&name.to_string()), "{name} still exists");
        }
        for table in ["sync_outbox", "sync_tombstones", "sync_pending_inbound"] {
            let count: i64 = sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
                "SELECT COUNT(*) FROM {table} WHERE RecordType = 'BadgerScratchpad'"
            )))
            .fetch_one(&pool)
            .await
            .unwrap();
            assert_eq!(count, 0, "{table} still has BadgerScratchpad");
        }
        let settings_outbox: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM sync_outbox WHERE RecordType = 'BadgerSettings' AND SyncId = 'singleton'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        assert_eq!(settings_outbox, 1, "BadgerSettings outbox preserved");
        let body: String = sqlx::query_scalar("SELECT Body FROM scratchpad WHERE id = 1")
            .fetch_one(&pool)
            .await
            .unwrap();
        assert_eq!(body, "keep me", "local scratchpad data preserved");

        // Editing, clearing, or deleting the local scratchpad must not queue anything.
        exec(&pool, "UPDATE scratchpad SET Body = 'edited' WHERE id = 1").await;
        exec(&pool, "UPDATE scratchpad SET Body = '' WHERE id = 1").await;
        exec(&pool, "DELETE FROM scratchpad WHERE id = 1").await;
        let pad_queued: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM sync_outbox WHERE RecordType = 'BadgerScratchpad'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        let pad_tombstones: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM sync_tombstones WHERE RecordType = 'BadgerScratchpad'",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        assert_eq!((pad_queued, pad_tombstones), (0, 0));
    }

    #[tokio::test]
    async fn test_sync_triggers_tombstone_deletes_and_their_cascades() {
        let pool = crate::test_db().await;
        synced_rows(&pool).await;
        let (task, reminder): (String, String) = sqlx::query_as(
            "SELECT t.SyncId, r.SyncId FROM tasks t JOIN task_reminders r ON r.TaskId = t.id",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        exec(&pool, "UPDATE tasks SET Title = 'T2'").await;
        exec(&pool, "DELETE FROM tasks WHERE id = 1").await;
        assert_eq!(
            tombstones(&pool).await,
            vec![
                ("BadgerTask".to_string(), task),
                ("BadgerTaskReminder".to_string(), reminder)
            ],
            "the reminder's cascade delete is tombstoned too"
        );
        assert!(outbox(&pool).await.is_empty(), "a deleted row is not sent");
    }

    #[tokio::test]
    async fn test_sync_triggers_bump_rows_unlinked_or_reparented_by_a_delete() {
        let pool = crate::test_db().await;
        synced_rows(&pool).await;
        exec(&pool, "DELETE FROM notes WHERE id = 1").await;
        assert_ne!(utc_of(&pool, "tasks", 1).await, OLD_UTC, "unlinked task");

        let pool = crate::test_db().await;
        synced_rows(&pool).await;
        exec(&pool, "DELETE FROM folders WHERE id = 2").await;
        assert_ne!(
            utc_of(&pool, "notes", 1).await,
            OLD_UTC,
            "note moved to the root"
        );
        exec(
            &pool,
            "INSERT INTO folders (id, ParentId, Name) VALUES (3, 1, 'C')",
        )
        .await;
        exec(
            &pool,
            "UPDATE folders SET UpdatedAtUtc = '2000-01-01T00:00:00.000Z' WHERE id = 3",
        )
        .await;
        exec(&pool, "DELETE FROM folders WHERE id = 1").await;
        assert_ne!(
            utc_of(&pool, "folders", 3).await,
            OLD_UTC,
            "child folder to the root"
        );
    }

    #[tokio::test]
    async fn test_sync_triggers_clear_a_handover_tombstone_when_the_date_is_reused() {
        let pool = crate::test_db().await;
        synced_rows(&pool).await;
        exec(&pool, "DELETE FROM handovers").await;
        assert_eq!(
            tombstones(&pool).await,
            vec![("BadgerHandover".to_string(), "2026-12-08".to_string())]
        );
        exec(&pool, "INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES ('2026-12-08', 'again', 'c', 'u')").await;
        assert!(tombstones(&pool).await.is_empty());
        assert_eq!(outbox(&pool).await, vec![("BadgerHandover".to_string(), 1)]);
    }

    #[tokio::test]
    async fn test_sync_triggers_ignore_writes_inside_a_sync_pass() {
        let pool = crate::test_db().await;
        synced_rows(&pool).await;
        let mut tx = pool.begin().await.unwrap();
        sqlx::raw_sql(
            "INSERT INTO sync_meta (Key, Value) VALUES ('applying_remote', '1');
             UPDATE notes SET Title = 'From phone';
             DELETE FROM handovers;
             INSERT INTO folders (id, Name, SyncId, UpdatedAtUtc) VALUES (9, 'Phone', 'p', '2026-01-01T00:00:00.000Z');
             INSERT INTO app_settings (Key, Value) VALUES ('theme', 'dark');
             DELETE FROM sync_meta WHERE Key = 'applying_remote';",
        )
        .execute(&mut *tx)
        .await
        .unwrap();
        tx.commit().await.unwrap();
        assert_eq!(utc_of(&pool, "notes", 1).await, OLD_UTC);
        assert!(outbox(&pool).await.is_empty());
        assert!(tombstones(&pool).await.is_empty());
        let settings: Option<String> =
            sqlx::query_scalar("SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc'")
                .fetch_optional(&pool)
                .await
                .unwrap();
        assert_eq!(settings, None);
    }

    #[tokio::test]
    async fn test_sync_triggers_track_synced_settings_only() {
        let pool = crate::test_db().await;
        exec(
            &pool,
            "INSERT INTO app_settings (Key, Value) VALUES ('backup_dir', '/x')",
        )
        .await;
        assert!(outbox(&pool).await.is_empty(), "device settings don't sync");
        crate::app_settings::set_daily_target(&pool, 7.5)
            .await
            .unwrap();
        crate::app_settings::set_daily_target(&pool, 7.5)
            .await
            .unwrap();
        assert_eq!(
            outbox(&pool).await,
            vec![("BadgerSettings".to_string(), 1)],
            "same value: no change"
        );
        let stamp: String =
            sqlx::query_scalar("SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc'")
                .fetch_one(&pool)
                .await
                .unwrap();
        assert!(chrono::DateTime::parse_from_rfc3339(&stamp).is_ok());
    }
}
