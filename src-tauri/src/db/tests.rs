use super::*;

mod plans;
mod sync;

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
        "Ödla", "b", "Work 10", "Zebra", "Ärende", "A", "Åsa", "work 2", "éclair", "a", "Work 2b",
        "_misc", "2024",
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
