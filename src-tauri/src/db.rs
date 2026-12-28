// src-tauri/src/db.rs
use sqlx::{
    sqlite::{SqliteConnectOptions, SqliteJournalMode, SqlitePoolOptions},
    Pool, Sqlite,
};
use std::path::Path;

mod positions;
mod sync;

pub use positions::{backfill_folder_positions, backfill_note_positions, compare_folder_names};
pub use sync::{
    migrate_cloud_sync, utc_from_local, APPLYING_REMOTE_KEY, RESTORE_PENDING_KEY, SQL_NOW_UTC,
};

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
-- These columns are as old as their tables, so the indexes never meet an older shape.
CREATE INDEX IF NOT EXISTS idx_time_entries_date ON time_entries(Date);
CREATE INDEX IF NOT EXISTS idx_time_entries_issue ON time_entries(IssueId);
CREATE INDEX IF NOT EXISTS idx_issues_project ON issues(ProjectId);
CREATE INDEX IF NOT EXISTS idx_projects_customer ON projects(CustomerId);
CREATE INDEX IF NOT EXISTS idx_tasks_issue ON tasks(IssueId);
CREATE INDEX IF NOT EXISTS idx_tasks_note ON tasks(NoteId);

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
    migrate_cloud_sync(&pool).await?;
    backfill_notes_fts(&pool).await?;
    backfill_note_refs(&pool).await?;

    Ok(pool)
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
mod tests;
