//! iCloud Sync bookkeeping: columns, tables and the triggers that track changes.

use sqlx::{Pool, Sqlite};
use std::path::Path;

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
