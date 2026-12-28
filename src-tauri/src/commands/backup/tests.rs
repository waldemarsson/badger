use super::restore::{check_folder_tree, DUPLICATE_NOTE_TITLE, FOLDER_CYCLE, INVALID_FOLDER_REF};
use super::*;

mod file;
mod settings;
mod sync;
mod tasks;

async fn seed_test_data(pool: &Pool<Sqlite>) {
    sqlx::query("INSERT INTO customers (id, Name, UseAsDefault) VALUES (1, 'Test Co', 0)")
        .execute(pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO projects (id, CustomerId, Name, UseAsDefault) VALUES (1, 1, 'Test Project', 0)")
        .execute(pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO issues (id, ProjectId, Title) VALUES (1, 1, 'Test Issue')")
        .execute(pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO time_entries (id, IssueId, Date, Hours, Notes) VALUES (1, 1, '2024-01-01', 2.5, NULL)")
        .execute(pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO tasks (id, Title, Notes, Done, CompletedAt, DueDate, DueTime, IssueId, CreatedAt, UpdatedAt) VALUES (1, 'Linked', 'n', 0, NULL, '2024-02-01', '09:30', 1, '2024-01-01T00:00:00.000', '2024-01-01T00:00:00.000'), (2, 'Standalone', NULL, 1, '2024-01-03T10:00:00.000', NULL, NULL, NULL, '2024-01-02T00:00:00.000', '2024-01-03T10:00:00.000')")
        .execute(pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO travel (id, Date, FromPlace, ToPlace, Km, Amount) VALUES (1, '2024-01-05', 'Malmö', 'Karlskrona', 500.0, 1300.0), (2, '2024-01-10', 'Lund', 'Ystad', NULL, NULL)")
        .execute(pool)
        .await
        .unwrap();
}

#[tokio::test]
async fn test_backup_restore_replace_roundtrip() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;

    let json = inner_backup_data(&pool).await.expect("backup failed");

    inner_restore_data(&json, &pool)
        .await
        .expect("restore failed");

    let restored = inner_backup_data(&pool)
        .await
        .expect("second backup failed");
    let original: BackupData = serde_json::from_str(&json).unwrap();
    let result: BackupData = serde_json::from_str(&restored).unwrap();

    assert_eq!(result.customers.len(), original.customers.len());
    assert_eq!(result.projects.len(), original.projects.len());
    assert_eq!(result.issues.len(), original.issues.len());
    assert_eq!(result.time_entries.len(), original.time_entries.len());
    assert_eq!(result.customers[0].name, original.customers[0].name);
    let tasks = result.tasks.unwrap();
    assert_eq!(tasks, original.tasks.unwrap());
    assert_eq!(tasks.len(), 2);
    assert_eq!(tasks[0].issue_id, Some(1));
    assert_eq!(tasks[0].due_time.as_deref(), Some("09:30"));
    assert!(tasks[1].done);
    assert!(
        !json.contains("\"todos\"") && !json.contains("\"reminders\""),
        "the old fields are never exported"
    );
}

#[tokio::test]
async fn test_backup_restore_roundtrips_travel() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;
    let json = inner_backup_data(&pool).await.expect("backup failed");

    sqlx::query("DELETE FROM travel")
        .execute(&pool)
        .await
        .unwrap();
    inner_restore_data(&json, &pool)
        .await
        .expect("restore failed");

    let result: BackupData =
        serde_json::from_str(&inner_backup_data(&pool).await.unwrap()).unwrap();
    assert_eq!(result.travel.len(), 2);
    let t = &result.travel[0];
    assert_eq!(
        (t.date.as_str(), t.from_place.as_str(), t.to_place.as_str()),
        ("2024-01-05", "Malmö", "Karlskrona")
    );
    assert_eq!((t.km, t.amount), (Some(500.0), Some(1300.0)));
    assert_eq!((result.travel[1].km, result.travel[1].amount), (None, None));
}

async fn seed_notes(pool: &Pool<Sqlite>) {
    // Child folder 1 has a lower id than its parent 5; note 2 lives in the child.
    sqlx::raw_sql(
        "INSERT INTO folders (id, ParentId, Name, Position) VALUES (5, NULL, 'Work', 0);
             INSERT INTO folders (id, ParentId, Name, Position) VALUES (1, 5, 'Archive 🗄', 3);
             INSERT INTO notes (id, FolderId, Title, Body, Pinned, CreatedAt, UpdatedAt) VALUES
               (1, NULL, 'Åsa', '# Hi\r\n\n| a | b |\n|---|---|\ntrailing  \n', 1,
                '2024-01-01T00:00:00.000', '2024-01-02T00:00:00.000'),
               (2, 1, 'Plan 🎉', '', 0, '2024-01-03T00:00:00.000', '2024-01-03T00:00:00.000');",
    )
    .execute(pool)
    .await
    .unwrap();
}

#[tokio::test]
async fn test_backup_restore_roundtrips_folders_and_notes() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;
    seed_notes(&pool).await;
    let json = inner_backup_data(&pool).await.expect("backup failed");
    let original: BackupData = serde_json::from_str(&json).unwrap();
    assert_eq!(original.folders.len(), 2);
    assert_eq!(original.notes.len(), 2);
    assert_eq!(
        original.notes[0].body,
        "# Hi\r\n\n| a | b |\n|---|---|\ntrailing  \n"
    );

    // Diverge, then restore into a fresh DB and over the modified one.
    sqlx::raw_sql(
        "DELETE FROM folders WHERE id = 5;
             UPDATE notes SET Body = 'changed' WHERE id = 1;
             INSERT INTO notes (Title, CreatedAt, UpdatedAt) VALUES ('Extra', 'x', 'x');",
    )
    .execute(&pool)
    .await
    .unwrap();
    let fresh = crate::test_db().await;
    for target in [&pool, &fresh] {
        inner_restore_data(&json, target)
            .await
            .expect("restore failed");
        let result: BackupData =
            serde_json::from_str(&inner_backup_data(target).await.unwrap()).unwrap();
        assert_eq!(result.folders, original.folders);
        assert_eq!(result.notes, original.notes);
        let exported = serde_json::to_string(&(&result.folders, &result.notes)).unwrap();
        let expected = serde_json::to_string(&(&original.folders, &original.notes)).unwrap();
        assert_eq!(exported, expected, "byte-for-byte");
    }
}

/// (parent, name) of folders and (folder, title) of notes, in list (tree) order.
async fn tree_order(
    pool: &Pool<Sqlite>,
) -> (Vec<(Option<i64>, String)>, Vec<(Option<i64>, String)>) {
    let folders = crate::commands::folders::inner_list_folders(pool)
        .await
        .unwrap()
        .into_iter()
        .map(|f| (f.parent_id, f.name))
        .collect();
    let notes = crate::commands::notes::inner_list_notes(pool)
        .await
        .unwrap()
        .into_iter()
        .map(|n| (n.folder_id, n.title))
        .collect();
    (folders, notes)
}

#[tokio::test]
async fn test_backup_restore_roundtrips_manual_order() {
    let pool = crate::test_db().await;
    // Root folders Zed, Alpha (manual, not A–Z); root notes: pinned P, then B above A
    // despite A being newer.
    sqlx::raw_sql(
        "INSERT INTO folders (id, ParentId, Name, Position) VALUES (1, NULL, 'Alpha', 1), (2, NULL, 'Zed', 0);
             INSERT INTO notes (id, FolderId, Title, Pinned, CreatedAt, UpdatedAt, Position) VALUES
               (1, NULL, 'A', 0, 'x', '2026-03-01', 2),
               (2, NULL, 'B', 0, 'x', '2026-01-01', 1),
               (3, NULL, 'P', 1, 'x', '2025-01-01', 0),
               (4, 1, 'In alpha', 0, 'x', 'x', 0);",
    )
    .execute(&pool)
    .await
    .unwrap();
    let before = tree_order(&pool).await;
    assert_eq!(before.0[0].1, "Zed");
    let json = inner_backup_data(&pool).await.unwrap();
    assert!(
        json.contains("\"position\":2"),
        "note positions are exported"
    );

    let fresh = crate::test_db().await;
    inner_restore_data(&json, &fresh).await.unwrap();
    assert_eq!(tree_order(&fresh).await, before);
    let result: BackupData =
        serde_json::from_str(&inner_backup_data(&fresh).await.unwrap()).unwrap();
    let positions: Vec<Option<i64>> = result.notes.iter().map(|n| n.position).collect();
    assert_eq!(positions, vec![Some(2), Some(1), Some(0), Some(0)]);
}

#[tokio::test]
async fn test_restore_backup_without_note_positions_uses_the_old_order() {
    let pool = crate::test_db().await;
    // An older backup: notes without "position", folders all at Position 0.
    let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[],
            "folders":[
              {"id":1,"parent_id":null,"name":"work 10","position":0},
              {"id":2,"parent_id":null,"name":"Ödla","position":0},
              {"id":3,"parent_id":null,"name":"Work 2","position":0},
              {"id":4,"parent_id":3,"name":"b","position":0},
              {"id":5,"parent_id":3,"name":"A","position":0}],
            "notes":[
              {"id":1,"folder_id":null,"title":"Old","body":"","pinned":false,"created_at":"x","updated_at":"2026-01-01"},
              {"id":2,"folder_id":null,"title":"New","body":"","pinned":false,"created_at":"x","updated_at":"2026-03-01"},
              {"id":3,"folder_id":null,"title":"Pinned","body":"","pinned":true,"created_at":"x","updated_at":"2025-01-01"},
              {"id":4,"folder_id":3,"title":"Only","body":"","pinned":false,"created_at":"x","updated_at":"x"}]}"#;
    inner_restore_data(legacy, &pool).await.unwrap();
    let (folders, notes) = tree_order(&pool).await;
    let children: Vec<&str> = folders
        .iter()
        .filter(|(p, _)| *p == Some(3))
        .map(|(_, n)| n.as_str())
        .collect();
    assert_eq!(children, ["A", "b"]);
    let root: Vec<&str> = folders
        .iter()
        .filter(|(p, _)| p.is_none())
        .map(|(_, n)| n.as_str())
        .collect();
    assert_eq!(root, ["Work 2", "work 10", "Ödla"]);
    let titles: Vec<&str> = notes.iter().map(|(_, t)| t.as_str()).collect();
    assert_eq!(titles, ["Pinned", "Only", "New", "Old"]);
    let positions: Vec<i64> = crate::commands::notes::inner_list_notes(&pool)
        .await
        .unwrap()
        .into_iter()
        .filter(|n| n.folder_id.is_none())
        .map(|n| n.position)
        .collect();
    assert_eq!(positions, [0, 1, 2]);
}

#[tokio::test]
async fn test_restore_rebuilds_search_index() {
    let pool = crate::test_db().await;
    seed_notes(&pool).await; // raw SQL: not indexed yet
    let json = inner_backup_data(&pool).await.unwrap();
    let ids = |q: &'static str, pool: Pool<Sqlite>| async move {
        crate::commands::notes::inner_search_notes(q, None, &pool)
            .await
            .unwrap()
            .into_iter()
            .map(|h| h.note.id)
            .collect::<Vec<i64>>()
    };
    let extra = crate::commands::notes::inner_create_note(None, &pool)
        .await
        .unwrap();
    crate::commands::notes::inner_rename_note(extra.id, "Stray", &pool)
        .await
        .unwrap();
    assert_eq!(ids("stray", pool.clone()).await, vec![extra.id]);

    inner_restore_data(&json, &pool).await.unwrap();
    assert!(
        ids("stray", pool.clone()).await.is_empty(),
        "old notes gone"
    );
    assert_eq!(ids("plan", pool.clone()).await, vec![2]);
    assert_eq!(ids("åsa", pool.clone()).await, vec![1]);
}

#[tokio::test]
async fn test_restore_reembeds_all_notes_and_backup_excludes_vectors() {
    use crate::semantic::index::tests::ready_state;
    let pool = crate::test_db().await;
    seed_notes(&pool).await;
    let (state, fake) = ready_state(&pool).await;
    state.enqueue_all(&pool).await.unwrap();
    state.drain(&pool).await;
    let before: i64 = sqlx::query_scalar("SELECT COUNT(DISTINCT NoteId) FROM note_embeddings")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert!(before > 0);

    let json = inner_backup_data(&pool).await.unwrap();
    assert!(!json.contains("embedding"), "vectors are not backed up");
    assert!(!json.contains("ChunkText") && !json.contains("chunk_text"));

    let embedded_before = fake.embedded().len();
    inner_restore_data(&json, &pool).await.unwrap();
    crate::commands::semantic::after_restore(&state, &pool).await;
    assert_eq!(state.indexed_notes(), 0, "cache cleared");
    state.drain(&pool).await;
    let (notes, embedded): (i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM notes), (SELECT COUNT(DISTINCT NoteId) FROM note_embeddings)",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(embedded, notes, "every restored note re-embedded");
    assert_eq!(fake.embedded().len() - embedded_before, notes as usize);
    assert_eq!(state.indexed_notes() as i64, notes);
}

#[tokio::test]
async fn test_restore_rebuilds_link_index() {
    let pool = crate::test_db().await;
    sqlx::raw_sql(
        "INSERT INTO notes (id, Title, Body, CreatedAt, UpdatedAt) VALUES
               (1, 'Linker', 'see [[Target]] and #Acme/Web', 'x', 'x'),
               (2, 'Target', '', 'x', 'x');",
    )
    .execute(&pool)
    .await
    .unwrap(); // raw SQL: no refs yet
    let json = inner_backup_data(&pool).await.unwrap();
    assert!(!json.contains("note_refs"), "derived, not backed up");
    sqlx::query("INSERT INTO note_refs (NoteId, Kind, Target) VALUES (2, 'tag', 'stale')")
        .execute(&pool)
        .await
        .unwrap();

    inner_restore_data(&json, &pool).await.unwrap();
    let refs: Vec<(i64, String, String)> =
        sqlx::query_as("SELECT NoteId, Kind, Target FROM note_refs ORDER BY NoteId, Kind")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(
        refs,
        vec![
            (1, "link".into(), "target".into()),
            (1, "tag".into(), "acme/web".into())
        ]
    );
}

#[tokio::test]
async fn test_restore_dangling_folder_reference_is_rejected() {
    let pool = crate::test_db().await;
    seed_notes(&pool).await;
    let dangling_parent = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],
            "folders":[{"id":1,"parent_id":99,"name":"Orphan","position":0}],"notes":[]}"#;
    let dangling_folder = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],
            "folders":[],"notes":[{"id":1,"folder_id":7,"title":"N","body":"",
            "pinned":false,"created_at":"x","updated_at":"x"}]}"#;

    for json in [dangling_parent, dangling_folder] {
        let err = inner_restore_data(json, &pool).await.unwrap_err();
        assert_eq!(err.to_string(), INVALID_FOLDER_REF);
    }

    let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM notes")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(count.0, 2, "failed restore must roll back");
    let fk: (i64,) = sqlx::query_as("PRAGMA defer_foreign_keys")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(fk.0, 0, "deferral must not leak past the transaction");
}

fn folders_backup(folders: &str) -> String {
    format!(
        r#"{{"customers":[],"projects":[],"issues":[],"time_entries":[],"folders":[{folders}],"notes":[]}}"#
    )
}

#[tokio::test]
async fn test_restore_folder_cycle_is_rejected() {
    let pool = crate::test_db().await;
    seed_notes(&pool).await;
    let self_parent = folders_backup(r#"{"id":1,"parent_id":1,"name":"Loop","position":0}"#);
    let two_cycle = folders_backup(
        r#"{"id":1,"parent_id":2,"name":"A","position":0},
               {"id":2,"parent_id":1,"name":"B","position":0}"#,
    );
    let into_cycle = folders_backup(
        r#"{"id":1,"parent_id":null,"name":"Root","position":0},
               {"id":2,"parent_id":3,"name":"Hangs off","position":0},
               {"id":3,"parent_id":4,"name":"C","position":0},
               {"id":4,"parent_id":3,"name":"D","position":0}"#,
    );

    for json in [self_parent, two_cycle, into_cycle] {
        let err = inner_restore_data(&json, &pool).await.unwrap_err();
        assert_eq!(err.to_string(), FOLDER_CYCLE, "{json}");
    }

    let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM folders")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(count.0, 2, "rejected restore leaves the data alone");
}

#[test]
fn check_folder_tree_accepts_trees_and_leaves_missing_parents_to_the_fk() {
    let folder = |id, parent_id| BackupFolder {
        id,
        parent_id,
        name: format!("F{id}"),
        position: 0,
        sync_id: None,
        updated_at_utc: None,
    };
    // Child before parent, a deep chain and a missing parent are not cycles.
    let ok = vec![
        folder(1, Some(5)),
        folder(5, None),
        folder(2, Some(1)),
        folder(3, Some(2)),
        folder(4, Some(99)),
    ];
    assert!(check_folder_tree(&ok).is_ok());
    assert!(check_folder_tree(&[]).is_ok());
}

#[tokio::test]
async fn test_restore_suffixes_duplicate_sibling_folder_names_in_id_order() {
    let pool = crate::test_db().await;
    let json = folders_backup(
        r#"{"id":3,"parent_id":null,"name":"Work","position":0},
               {"id":1,"parent_id":null,"name":"work","position":0},
               {"id":5,"parent_id":null,"name":"Work 2","position":0},
               {"id":7,"parent_id":3,"name":"Åsa","position":0},
               {"id":6,"parent_id":3,"name":"ÅSA","position":0},
               {"id":8,"parent_id":1,"name":"Åsa","position":0},
               {"id":9,"parent_id":null,"name":"Plain/Name","position":2}"#,
    );

    inner_restore_data(&json, &pool).await.unwrap();

    let result: BackupData =
        serde_json::from_str(&inner_backup_data(&pool).await.unwrap()).unwrap();
    let names: Vec<(i64, Option<i64>, &str, i64)> = result
        .folders
        .iter()
        .map(|f| (f.id, f.parent_id, f.name.as_str(), f.position))
        .collect();
    assert_eq!(
        names,
        vec![
            (1, None, "work", 0),
            (3, None, "Work 3", 0),
            (5, None, "Work 2", 0),
            (6, Some(3), "ÅSA", 0),
            (7, Some(3), "Åsa 2", 0),
            (8, Some(1), "Åsa", 0),
            (9, None, "Plain/Name", 2),
        ]
    );
}

#[tokio::test]
async fn test_restore_case_duplicate_note_titles_is_rejected() {
    let pool = crate::test_db().await;
    seed_notes(&pool).await;
    let backup = |a: &str, b: &str| {
        format!(
            r#"{{"customers":[],"projects":[],"issues":[],"time_entries":[],"folders":[],"notes":[
                {{"id":1,"folder_id":null,"title":"{a}","body":"","pinned":false,"created_at":"x","updated_at":"x"}},
                {{"id":2,"folder_id":null,"title":"{b}","body":"","pinned":false,"created_at":"x","updated_at":"x"}}]}}"#
        )
    };

    // ASCII case (the unique index) and non-ASCII case (the app's Rust-side rule).
    for (a, b) in [("Plan", "plan"), ("Åsa", "åsa")] {
        let err = inner_restore_data(&backup(a, b), &pool).await.unwrap_err();
        assert_eq!(err.to_string(), DUPLICATE_NOTE_TITLE, "{a} / {b}");
    }

    let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM notes")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(count.0, 2, "failed restore must roll back");
}

#[tokio::test]
async fn test_restore_without_notes_fields_clears_notes() {
    let pool = crate::test_db().await;
    seed_notes(&pool).await;
    let legacy =
        r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[]}"#;

    inner_restore_data(legacy, &pool)
        .await
        .expect("legacy backup must restore");

    for table in ["notes", "folders"] {
        let count: (i64,) =
            sqlx::query_as(sqlx::AssertSqlSafe(format!("SELECT COUNT(*) FROM {table}")))
                .fetch_one(&pool)
                .await
                .unwrap();
        assert_eq!(count.0, 0, "replace clears {table} not in the backup");
    }
}

#[tokio::test]
async fn test_backup_with_legacy_scratchpad_updated_at_utc_restores_on_fresh_db() {
    let pool = crate::test_db().await;
    let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[],"folders":[],"notes":[],"reminders":[],"scratchpad":{"body":"legacy pad","updated_at":"2026-01-01T00:00:00.000","kind":"markdown","updated_at_utc":"2026-01-01T00:00:00.000Z"}}"#;
    inner_restore_data(legacy, &pool)
        .await
        .expect("legacy scratchpad.updated_at_utc must be ignored cleanly");
    let pad = crate::commands::scratchpad::inner_get_scratchpad(&pool)
        .await
        .unwrap();
    assert_eq!(pad.body, "legacy pad");
    assert_eq!(pad.updated_at.as_deref(), Some("2026-01-01T00:00:00.000"));
    assert_eq!(pad.kind, "markdown");
}

#[tokio::test]
async fn test_backup_restore_roundtrips_scratchpad() {
    let pool = crate::test_db().await;
    let body = "# Jot\r\n- [ ] call Åsa 📞\n[[Plan]] #idea\n";
    crate::commands::scratchpad::inner_set_scratchpad_body(body, &pool)
        .await
        .unwrap();
    let json = inner_backup_data(&pool).await.expect("backup failed");
    let original: BackupData = serde_json::from_str(&json).unwrap();
    let pad = original.scratchpad.as_ref().expect("pad exported");
    assert_eq!(pad.body, body);

    crate::commands::scratchpad::inner_set_scratchpad_body("changed", &pool)
        .await
        .unwrap();
    let fresh = crate::test_db().await;
    for target in [&pool, &fresh] {
        inner_restore_data(&json, target)
            .await
            .expect("restore failed");
        let restored = crate::commands::scratchpad::inner_get_scratchpad(target)
            .await
            .unwrap();
        assert_eq!(restored.body, body);
        assert_eq!(
            restored.updated_at.as_deref(),
            Some(pad.updated_at.as_str())
        );
        let hits = crate::commands::notes::inner_search_notes("call", None, target)
            .await
            .unwrap();
        assert!(hits.is_empty(), "restore doesn't index the pad");
    }

    // A never-written pad exports as null and restores as empty.
    let empty = crate::test_db().await;
    let json = inner_backup_data(&empty).await.unwrap();
    assert!(json.contains("\"scratchpad\":null"), "{json}");
    inner_restore_data(&json, &pool).await.unwrap();
    let pad = crate::commands::scratchpad::inner_get_scratchpad(&pool)
        .await
        .unwrap();
    assert_eq!(pad.body, "");
}

#[tokio::test]
async fn test_backup_restore_roundtrips_note_and_scratchpad_kind() {
    let pool = crate::test_db().await;
    // Oversized JSON (possible only via restore) must survive the round trip.
    let big = format!(
        "[\"{}\"]",
        "x".repeat(crate::commands::notes::MAX_JSON_BYTES)
    );
    sqlx::query(
        "INSERT INTO notes (id, Title, Body, CreatedAt, UpdatedAt, Kind) VALUES
               (1, 'Md', '# hi #tag', 'x', 'x', 'markdown'),
               (2, 'Data', '{\"a\": [[1]]}', 'x', 'x', 'json'),
               (3, 'Huge', ?, 'x', 'x', 'json')",
    )
    .bind(&big)
    .execute(&pool)
    .await
    .unwrap();
    sqlx::query("INSERT INTO scratchpad (id, Body, UpdatedAt, Kind) VALUES (1, '[]', 'x', 'json')")
        .execute(&pool)
        .await
        .unwrap();
    let json = inner_backup_data(&pool).await.unwrap();
    let original: BackupData = serde_json::from_str(&json).unwrap();
    let kinds: Vec<&str> = original.notes.iter().map(|n| n.kind.as_str()).collect();
    assert_eq!(kinds, ["markdown", "json", "json"]);
    assert_eq!(original.scratchpad.as_ref().unwrap().kind, "json");

    sqlx::raw_sql("UPDATE notes SET Kind = 'markdown'; UPDATE scratchpad SET Kind = 'markdown';")
        .execute(&pool)
        .await
        .unwrap();
    let fresh = crate::test_db().await;
    for target in [&pool, &fresh] {
        inner_restore_data(&json, target)
            .await
            .expect("restore failed");
        let result: BackupData =
            serde_json::from_str(&inner_backup_data(target).await.unwrap()).unwrap();
        assert_eq!(result.notes, original.notes);
        assert_eq!(result.scratchpad, original.scratchpad);
        let pad = crate::commands::scratchpad::inner_get_scratchpad(target)
            .await
            .unwrap();
        assert_eq!(pad.kind, "json");
        // Restore rebuilds the indexes title-only for JSON notes.
        let refs: Vec<(i64,)> = sqlx::query_as("SELECT DISTINCT NoteId FROM note_refs")
            .fetch_all(target)
            .await
            .unwrap();
        assert_eq!(refs, vec![(1,)]);
        let bodies: Vec<(i64, String)> =
            sqlx::query_as("SELECT rowid, Body FROM notes_fts ORDER BY rowid")
                .fetch_all(target)
                .await
                .unwrap();
        assert_eq!(
            bodies,
            vec![
                (1, "hi #tag".into()),
                (2, String::new()),
                (3, String::new())
            ]
        );
    }
}

#[tokio::test]
async fn test_restore_without_kind_or_with_unknown_kind_reads_markdown() {
    let pool = crate::test_db().await;
    let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"folders":[],
            "notes":[
              {"id":1,"folder_id":null,"title":"Old","body":"x","pinned":false,"created_at":"x","updated_at":"x","position":0},
              {"id":2,"folder_id":null,"title":"Odd","body":"x","pinned":false,"created_at":"x","updated_at":"x","position":1,"kind":"yaml"}],
            "scratchpad":{"body":"pad","updated_at":"x"}}"#;
    inner_restore_data(legacy, &pool).await.unwrap();
    let kinds: Vec<(String,)> = sqlx::query_as("SELECT Kind FROM notes ORDER BY id")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert_eq!(kinds, vec![("markdown".into(),), ("markdown".into(),)]);
    let pad = crate::commands::scratchpad::inner_get_scratchpad(&pool)
        .await
        .unwrap();
    assert_eq!((pad.body.as_str(), pad.kind.as_str()), ("pad", "markdown"));
    let odd = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],
            "scratchpad":{"body":"pad","updated_at":"x","kind":"xml"}}"#;
    inner_restore_data(odd, &pool).await.unwrap();
    let pad = crate::commands::scratchpad::inner_get_scratchpad(&pool)
        .await
        .unwrap();
    assert_eq!(pad.kind, "markdown");
}

#[tokio::test]
async fn test_restore_without_scratchpad_field_empties_the_pad() {
    let pool = crate::test_db().await;
    crate::commands::scratchpad::inner_set_scratchpad_body("old jottings", &pool)
        .await
        .unwrap();
    let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[],"folders":[],"notes":[],"reminders":[]}"#;
    inner_restore_data(legacy, &pool)
        .await
        .expect("backup without the scratchpad must restore");
    let pad = crate::commands::scratchpad::inner_get_scratchpad(&pool)
        .await
        .unwrap();
    assert_eq!(pad.body, "", "restore is overwrite");
    assert_eq!(pad.updated_at, None);
}

#[tokio::test]
async fn test_backup_restore_roundtrips_handovers() {
    use crate::commands::handovers as h;
    let pool = crate::test_db().await;
    let body = "# Tomorrow\r\n- [ ] call Åsa 📞\n[[Plan]] #idea\n";
    h::inner_save_handover("2026-11-05", body, &pool)
        .await
        .unwrap();
    h::inner_save_handover("2026-11-06", "- [x] done", &pool)
        .await
        .unwrap();
    h::inner_dismiss_handover("2026-11-06", &pool)
        .await
        .unwrap();
    let original = h::inner_list_handovers(&pool).await.unwrap();
    let json = inner_backup_data(&pool).await.expect("backup failed");
    let data: BackupData = serde_json::from_str(&json).unwrap();
    assert_eq!(data.handovers.len(), 2, "exported");

    // Replace: a handover not in the backup goes, changed ones are put back.
    h::inner_save_handover("2026-11-05", "changed", &pool)
        .await
        .unwrap();
    h::inner_save_handover("2026-11-09", "after the backup", &pool)
        .await
        .unwrap();
    let fresh = crate::test_db().await;
    for target in [&pool, &fresh] {
        inner_restore_data(&json, target)
            .await
            .expect("restore failed");
        assert_eq!(h::inner_list_handovers(target).await.unwrap(), original);
        let hits = crate::commands::notes::inner_search_notes("call", None, target)
            .await
            .unwrap();
        assert!(hits.is_empty(), "restore doesn't index handovers");
    }
}

#[tokio::test]
async fn test_restore_without_handovers_field_clears_handovers() {
    let pool = crate::test_db().await;
    crate::commands::handovers::inner_save_handover("2026-11-05", "old", &pool)
        .await
        .unwrap();
    let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[],"folders":[],"notes":[],"reminders":[],"scratchpad":null}"#;
    inner_restore_data(legacy, &pool)
        .await
        .expect("backup without handovers must restore");
    let list = crate::commands::handovers::inner_list_handovers(&pool)
        .await
        .unwrap();
    assert!(list.is_empty(), "restore is overwrite");
}

#[tokio::test]
async fn test_backup_restore_roundtrips_scripts() {
    use crate::commands::scripts as sc;
    let pool = crate::test_db().await;
    let a = sc::inner_create_script(&pool).await.unwrap();
    sc::inner_update_script_title(a.id, "Tally Åsa 🦡", &pool)
        .await
        .unwrap();
    sc::inner_update_script_body(a.id, "const zebracorn = note(\"Data\");\r\n1 + 2\n", &pool)
        .await
        .unwrap();
    let b = sc::inner_create_script(&pool).await.unwrap();
    let original: Vec<sc::Script> = vec![
        sc::inner_get_script(a.id, &pool).await.unwrap(),
        sc::inner_get_script(b.id, &pool).await.unwrap(),
    ];
    let json = inner_backup_data(&pool).await.expect("backup failed");
    let data: BackupData = serde_json::from_str(&json).unwrap();
    assert_eq!(data.scripts.len(), 2, "exported");

    // Replace: a script not in the backup goes, changed ones are put back.
    sc::inner_update_script_body(a.id, "changed", &pool)
        .await
        .unwrap();
    sc::inner_delete_script(b.id, &pool).await.unwrap();
    sc::inner_create_script(&pool).await.unwrap();
    let fresh = crate::test_db().await;
    for target in [&pool, &fresh] {
        inner_restore_data(&json, target)
            .await
            .expect("restore failed");
        let mut restored = Vec::new();
        for s in sc::inner_list_scripts(target).await.unwrap() {
            restored.push(sc::inner_get_script(s.id, target).await.unwrap());
        }
        restored.sort_by_key(|s| s.id);
        assert_eq!(restored, original);
        let hits = crate::commands::notes::inner_search_notes("zebracorn", None, target)
            .await
            .unwrap();
        assert!(hits.is_empty(), "restore doesn't index scripts");
    }
}

#[tokio::test]
async fn test_restore_without_scripts_field_clears_scripts() {
    let pool = crate::test_db().await;
    crate::commands::scripts::inner_create_script(&pool)
        .await
        .unwrap();
    let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[],"folders":[],"notes":[],"reminders":[],"scratchpad":null,"handovers":[]}"#;
    inner_restore_data(legacy, &pool)
        .await
        .expect("backup without scripts must restore");
    let list = crate::commands::scripts::inner_list_scripts(&pool)
        .await
        .unwrap();
    assert!(list.is_empty(), "restore is overwrite");
}

#[tokio::test]
async fn test_restore_rejects_bad_handover_dates_and_keeps_data() {
    let pool = crate::test_db().await;
    crate::commands::handovers::inner_save_handover("2026-11-05", "keep", &pool)
        .await
        .unwrap();
    let backup = |dates: &[&str]| {
        let rows: Vec<String> = dates
            .iter()
            .map(|d| format!(r#"{{"date":"{d}","body":"x","dismissed_at":null,"created_at":"c","updated_at":"u"}}"#))
            .collect();
        format!(
            r#"{{"customers":[],"projects":[],"issues":[],"time_entries":[],"handovers":[{}]}}"#,
            rows.join(",")
        )
    };
    for date in ["2026-13-01", "2026-02-30", "2026-1-5", "x"] {
        let err = inner_restore_data(&backup(&[date]), &pool)
            .await
            .unwrap_err();
        assert_eq!(
            err.to_string(),
            "Backup is invalid: a handover has an invalid date",
            "{date}"
        );
    }
    let err = inner_restore_data(&backup(&["2026-11-03", "2026-11-03"]), &pool)
        .await
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "Backup is invalid: duplicate handover date"
    );
    let list = crate::commands::handovers::inner_list_handovers(&pool)
        .await
        .unwrap();
    assert_eq!(list.len(), 1, "failed restore changes nothing");
    assert_eq!(list[0].body, "keep");
}

#[tokio::test]
async fn test_restore_backup_with_legacy_external_id() {
    let pool = crate::test_db().await;
    let legacy = r#"{"customers":[{"id":1,"name":"C","use_as_default":false}],
            "projects":[{"id":1,"customer_id":1,"name":"P","use_as_default":false}],
            "issues":[{"id":1,"project_id":1,"external_id":"42","title":"Old issue"}],
            "time_entries":[]}"#;

    inner_restore_data(legacy, &pool)
        .await
        .expect("backup with external_id must restore");

    let result: BackupData =
        serde_json::from_str(&inner_backup_data(&pool).await.unwrap()).unwrap();
    assert_eq!(result.issues.len(), 1);
    assert_eq!(result.issues[0].title, "Old issue");
}

/// Tasks 1 (linked to issue 1 and note 2, timed, weekly) and 2 (done), with reminders in
/// every state.
async fn seed_tasks(pool: &Pool<Sqlite>) {
    seed_test_data(pool).await;
    sqlx::raw_sql(
        "INSERT INTO notes (id, Title, Body, CreatedAt, UpdatedAt) VALUES (2, 'Plan', '', 'c', 'u');
             UPDATE tasks SET NoteId = 2, Repeat = 'weekly', Weekdays = '1,4' WHERE id = 1;
             INSERT INTO task_reminders (id, TaskId, OffsetMinutes, At, State, SnoozedUntil, FiredFor, CreatedAt) VALUES
                 (1, 1, 15, NULL, 'sent', NULL, '2024-02-01T09:15:00.000', 'c'),
                 (2, 1, NULL, '2024-01-31T08:00:00.000', 'pending', '2024-01-31T08:30:00.000', '2024-01-31T08:00:00.000', 'c'),
                 (3, 2, 0, NULL, 'dismissed', NULL, NULL, 'c');",
    )
    .execute(pool)
    .await
    .unwrap();
}

async fn count(pool: &Pool<Sqlite>, table: &str) -> i64 {
    sqlx::query_scalar(sqlx::AssertSqlSafe(format!("SELECT COUNT(*) FROM {table}")))
        .fetch_one(pool)
        .await
        .unwrap()
}
