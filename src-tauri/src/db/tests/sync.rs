use super::*;

// ── iCloud Sync migration ────────────────────────────────────────────────

/// A database as the last pre-sync release left it: `MacOnly` and a row in every synced
/// table. The pool stays open so the WAL is live.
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

#[tokio::test]
async fn test_sync_migration_upgrades_a_pre_sync_file_in_place() {
    let db = TempDb::new("presync");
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

    // Idempotent: a second start keeps the ids.
    let before = sync_ids(&pool, "notes").await;
    pool.close().await;
    old.close().await;
    let pool = super::init_db(&db.0).await.unwrap();
    assert_eq!(sync_ids(&pool, "notes").await, before);
    pool.close().await;
}

/// Every object's DDL and every row of every table, as SQL literals.
async fn dump(pool: &sqlx::SqlitePool) -> Vec<String> {
    let mut out: Vec<String> = sqlx::query_scalar(
        "SELECT type || ' ' || name || ' ' || COALESCE(sql, '') FROM sqlite_master ORDER BY type, name",
    )
    .fetch_all(pool)
    .await
    .unwrap();
    for table in object_names(pool, "table").await {
        let row: String = sqlx::query_scalar(
            "SELECT group_concat('quote(\"' || name || '\")', ' || '','' || ') FROM pragma_table_info(?)",
        )
        .bind(&table)
        .fetch_one(pool)
        .await
        .unwrap();
        let rows: Vec<String> = sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
            "SELECT '{table}: ' || {row} FROM \"{table}\" ORDER BY 1"
        )))
        .fetch_all(pool)
        .await
        .unwrap();
        out.extend(rows);
    }
    out
}

#[tokio::test]
async fn test_init_db_leaves_a_current_database_unchanged() {
    let db = TempDb::new("current");
    let pool = super::init_db(&db.0).await.unwrap();
    synced_rows(&pool).await;
    // Pending work of every kind: queued edits, a delete, a record waiting for its parent,
    // a synced setting, engine state and the marker 1.12.0 left behind.
    exec(
        &pool,
        "INSERT INTO folders (id, Name) VALUES (3, 'Gone');
         DELETE FROM folders WHERE id = 3;
         UPDATE notes SET Position = 4;
         UPDATE tasks SET Title = 'T2';
         INSERT INTO app_settings (Key, Value) VALUES ('theme', 'dark'), ('apple_sync_removed', '1');
         INSERT INTO sync_meta (Key, Value) VALUES ('cloud_sync_restore_pending', 'true');
         INSERT INTO sync_pending_inbound (RecordType, SyncId, PayloadJson, UpdatedAtUtc)
             VALUES ('BadgerNote', 'waiting', '{}', '2000-01-01T00:00:00.000Z');",
    )
    .await;
    for table in ["folders", "notes", "tasks", "task_reminders", "handovers"] {
        exec(
            &pool,
            &format!("UPDATE {table} SET UpdatedAtUtc = '{OLD_UTC}'"),
        )
        .await;
    }
    // The app indexes notes as it writes them; plain SQL doesn't.
    let mut conn = pool.acquire().await.unwrap();
    crate::commands::notes::rebuild_index(&mut conn)
        .await
        .unwrap();
    drop(conn);
    assert_eq!(outbox(&pool).await.len(), 3, "settings, note and task");
    assert_eq!(tombstones(&pool).await.len(), 1);
    let before = dump(&pool).await;
    pool.close().await;

    for start in 1..=2 {
        let pool = super::init_db(&db.0).await.unwrap();
        assert_eq!(dump(&pool).await, before, "start {start}");
        pool.close().await;
    }
}

#[tokio::test]
async fn test_init_db_adds_the_lookup_indexes_and_leaves_the_data_alone() {
    const INDEXES: [&str; 6] = [
        "idx_issues_project",
        "idx_projects_customer",
        "idx_tasks_issue",
        "idx_tasks_note",
        "idx_time_entries_date",
        "idx_time_entries_issue",
    ];
    let db = TempDb::new("no-lookup-indexes");
    let pool = super::init_db(&db.0).await.unwrap();
    for index in INDEXES {
        exec(&pool, &format!("DROP INDEX {index}")).await;
    }
    synced_rows(&pool).await;
    // Rows in every newly indexed table, a queued edit and a tombstone.
    exec(
        &pool,
        "INSERT INTO customers (id, Name) VALUES (1, 'C');
         INSERT INTO projects (id, CustomerId, Name) VALUES (1, 1, 'P');
         INSERT INTO issues (id, ProjectId, Title) VALUES (1, 1, 'I'), (2, 1, 'I');
         INSERT INTO time_entries (IssueId, Date, Hours) VALUES (2, '2026-12-08', 1.5), (1, '2026-12-07', 2);
         UPDATE tasks SET IssueId = 1, Title = 'T2';
         INSERT INTO folders (id, Name) VALUES (3, 'Gone');
         DELETE FROM folders WHERE id = 3;",
    )
    .await;
    let mut conn = pool.acquire().await.unwrap();
    crate::commands::notes::rebuild_index(&mut conn)
        .await
        .unwrap();
    drop(conn);
    assert_eq!(outbox(&pool).await.len(), 1);
    assert_eq!(tombstones(&pool).await.len(), 1);
    let before = dump(&pool).await;
    pool.close().await;

    for start in 1..=2 {
        let pool = super::init_db(&db.0).await.unwrap();
        let (added, rest): (Vec<String>, Vec<String>) =
            dump(&pool).await.into_iter().partition(|line| {
                INDEXES
                    .iter()
                    .any(|i| line.starts_with(&format!("index {i} ")))
            });
        assert_eq!(added.len(), INDEXES.len(), "start {start}: {added:?}");
        assert_eq!(rest, before, "start {start}");
        pool.close().await;
    }
}

#[tokio::test]
async fn test_fresh_file_gets_sync_schema() {
    let db = TempDb::new("fresh-sync");
    let pool = super::init_db(&db.0).await.unwrap();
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
