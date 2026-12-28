use super::*;

// ── iCloud Sync ──────────────────────────────────────────────────────────

async fn restore_pending(pool: &Pool<Sqlite>) -> bool {
    sqlx::query_scalar::<_, String>("SELECT Value FROM sync_meta WHERE Key = ?")
        .bind(crate::db::RESTORE_PENDING_KEY)
        .fetch_optional(pool)
        .await
        .unwrap()
        .as_deref()
        == Some("true")
}

async fn sync_rows(pool: &Pool<Sqlite>, table: &str) -> Vec<(Option<String>, String)> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT {}, UpdatedAtUtc FROM {table} ORDER BY rowid",
        if table == "handovers" {
            "NULL"
        } else {
            "SyncId"
        }
    )))
    .fetch_all(pool)
    .await
    .unwrap()
}

const SYNCED: [&str; 5] = ["folders", "notes", "tasks", "task_reminders", "handovers"];

#[tokio::test]
async fn test_backup_round_trips_sync_ids_and_stamps() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    sqlx::raw_sql(
        "INSERT INTO folders (id, Name) VALUES (1, 'F');
             INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES ('2024-01-31', 'h', 'c', 'u');
             INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 's', 'u');",
    )
    .execute(&pool)
    .await
    .unwrap();
    let mut before = Vec::new();
    for table in SYNCED {
        before.push(sync_rows(&pool, table).await);
    }
    let json = inner_backup_data(&pool).await.unwrap();
    let data: BackupData = serde_json::from_str(&json).unwrap();
    assert!(data.notes[0].sync_id.is_some() && data.notes[0].updated_at_utc.is_some());
    assert_eq!(data.scratchpad.as_ref().unwrap().body, "s");

    inner_restore_data(&json, &pool).await.unwrap();
    for (table, rows) in SYNCED.iter().zip(before) {
        assert_eq!(sync_rows(&pool, table).await, rows, "{table}");
    }
    let pad = crate::commands::scratchpad::inner_get_scratchpad(&pool)
        .await
        .unwrap();
    assert_eq!(pad.body, "s");
    let tombstones: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM sync_tombstones")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(
        tombstones, 0,
        "restore's own deletes are not sent to iCloud"
    );
    assert!(
        restore_pending(&pool).await,
        "the next pass makes iCloud match the Mac"
    );
}

#[tokio::test]
async fn test_pre_sync_backup_restores_with_fresh_sync_ids() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    let mut json: serde_json::Value =
        serde_json::from_str(&inner_backup_data(&pool).await.unwrap()).unwrap();
    // As the last pre-sync release wrote it: no sync fields, `mac_only` on tasks.
    for key in ["notes", "tasks", "task_reminders", "folders", "handovers"] {
        for row in json[key].as_array_mut().into_iter().flatten() {
            let row = row.as_object_mut().unwrap();
            row.remove("sync_id");
            row.remove("updated_at_utc");
            if key == "tasks" {
                row.insert("mac_only".into(), serde_json::Value::Bool(true));
            }
        }
    }
    let old_ids = sync_rows(&pool, "tasks").await;
    inner_restore_data(&json.to_string(), &pool).await.unwrap();
    let new_ids = sync_rows(&pool, "tasks").await;
    assert_eq!(new_ids.len(), 2);
    for ((old, _), (new, stamp)) in old_ids.iter().zip(&new_ids) {
        let new = new.as_deref().unwrap();
        assert_ne!(
            old.as_deref(),
            Some(new),
            "a fresh id, not the deleted row's"
        );
        assert_eq!(uuid::Uuid::parse_str(new).unwrap().get_version_num(), 4);
        assert!(chrono::DateTime::parse_from_rfc3339(stamp).is_ok());
    }
    assert!(restore_pending(&pool).await);
}

#[tokio::test]
async fn test_pre_tasks_restore_bumps_relinked_kept_tasks() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    sqlx::query("UPDATE tasks SET UpdatedAtUtc = '2000-01-01T00:00:00.000Z'")
        .execute(&pool)
        .await
        .unwrap();
    let old = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"folders":[],
            "notes":[{"id":2,"folder_id":null,"title":"Plan","body":"","pinned":false,"created_at":"c","updated_at":"u"}]}"#;
    inner_restore_data(old, &pool).await.unwrap();
    let stamps: Vec<String> = sqlx::query_scalar("SELECT UpdatedAtUtc FROM tasks ORDER BY id")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert_ne!(
        stamps[0], "2000-01-01T00:00:00.000Z",
        "re-linked to note 2: sent again"
    );
    assert!(restore_pending(&pool).await);
}

#[tokio::test]
async fn test_failed_restore_sets_no_sync_flag() {
    let pool = crate::test_db().await;
    assert!(inner_restore_data("{not json", &pool).await.is_err());
    assert!(!restore_pending(&pool).await);
}
