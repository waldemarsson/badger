use super::*;
use crate::commands::backup::restore::{INVALID_TASK_REF, INVALID_TASK_REMINDER_REF};

#[tokio::test]
async fn test_backup_restore_roundtrips_tasks_and_their_reminders() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    let json = inner_backup_data(&pool).await.unwrap();
    let original: BackupData = serde_json::from_str(&json).unwrap();
    assert_eq!(original.task_reminders.len(), 3);
    sqlx::raw_sql("DELETE FROM tasks; INSERT INTO tasks (id, Title, CreatedAt, UpdatedAt) VALUES (9, 'Newer', 'c', 'u');")
        .execute(&pool)
        .await
        .unwrap();

    let report = inner_restore_data(&json, &pool).await.unwrap();
    assert_eq!(report, RestoreReport::default());
    let result: BackupData =
        serde_json::from_str(&inner_backup_data(&pool).await.unwrap()).unwrap();
    assert_eq!(result.tasks, original.tasks, "overwritten as usual");
    assert_eq!(result.task_reminders, original.task_reminders);
    let t = &result.tasks.unwrap()[0];
    assert_eq!((t.note_id, t.weekdays.as_str()), (Some(2), "1,4"));
    assert_eq!(
        result.task_reminders[1].snoozed_until.as_deref(),
        Some("2024-01-31T08:30:00.000")
    );
    let task = crate::commands::tasks::inner_get_task(1, &pool)
        .await
        .unwrap();
    assert_eq!(task.note_title.as_deref(), Some("Plan"));
}

#[tokio::test]
async fn test_restore_with_an_empty_tasks_field_clears_tasks() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    let json = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"tasks":[]}"#;
    let report = inner_restore_data(json, &pool).await.unwrap();
    assert!(!report.kept_tasks);
    assert_eq!(
        (
            count(&pool, "tasks").await,
            count(&pool, "task_reminders").await
        ),
        (0, 0)
    );
}

#[tokio::test]
async fn test_old_backup_restores_other_data_keeps_tasks_and_reports_skipped_items() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    // A 1.6 backup: todos and reminders, no tasks. Issue 1 and note 2 exist in it.
    let old = r#"{"customers":[{"id":1,"name":"Old Co","use_as_default":false}],
            "projects":[{"id":1,"customer_id":1,"name":"P","use_as_default":false}],
            "issues":[{"id":1,"project_id":1,"title":"Old issue"}],"time_entries":[],
            "todos":[{"id":1,"title":"Old","notes":null,"status":"done","position":0,"due_date":null,"created_at":"x","issue_id":1},
                     {"id":2,"title":"Open","notes":null,"done":false,"due_date":null,"created_at":"x","issue_id":null}],
            "travel":[],"folders":[],
            "notes":[{"id":2,"folder_id":null,"title":"Plan","body":"","pinned":false,"created_at":"c","updated_at":"u"}],
            "reminders":[{"id":1,"text":"x","remind_at":"2026-11-09T09:00:00.000","time_of_day":"09:00","repeat":"none","weekdays":"","month_day":null,"state":"pending","todo_id":7,"note_id":null,"created_at":"c","updated_at":"u"}]}"#;

    let report = inner_restore_data(old, &pool).await.unwrap();
    assert_eq!(
        report,
        RestoreReport {
            kept_tasks: true,
            skipped_todos: 2,
            skipped_reminders: 1,
        }
    );
    let names: Vec<String> = sqlx::query_scalar("SELECT Name FROM customers")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert_eq!(names, vec!["Old Co"], "everything else is restored");
    assert_eq!(count(&pool, "tasks").await, 2, "current tasks are kept");
    assert_eq!(count(&pool, "task_reminders").await, 3);
    let t = crate::commands::tasks::inner_get_task(1, &pool)
        .await
        .unwrap();
    assert_eq!(
        (t.issue_title.as_deref(), t.note_title.as_deref()),
        (Some("Old issue"), Some("Plan")),
        "re-linked to the restored issue and note with the same ids"
    );
    assert_eq!(t.reminders.iter().filter(|r| r.state == "sent").count(), 1);

    // Links whose target the backup lacks are cleared.
    let bare = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[]}"#;
    let report = inner_restore_data(bare, &pool).await.unwrap();
    assert_eq!((report.kept_tasks, report.skipped_todos), (true, 0));
    let t = crate::commands::tasks::inner_get_task(1, &pool)
        .await
        .unwrap();
    assert_eq!((t.issue_id, t.note_id), (None, None));
    assert_eq!(count(&pool, "tasks").await, 2);
}

#[tokio::test]
async fn test_restore_rejects_dangling_task_links_before_writing() {
    let pool = crate::test_db().await;
    seed_tasks(&pool).await;
    let task = |issue: &str, note: &str| {
        format!(
            r#"{{"id":5,"title":"T","notes":null,"done":false,"completed_at":null,"due_date":null,"due_time":null,"repeat":"none","weekdays":"","month_day":null,"issue_id":{issue},"note_id":{note},"mac_only":false,"created_at":"c","updated_at":"u"}}"#
        )
    };
    let cases = [
        (
            format!(
                r#"{{"customers":[],"projects":[],"issues":[],"time_entries":[],"tasks":[{}]}}"#,
                task("7", "null")
            ),
            INVALID_TASK_REF,
        ),
        (
            format!(
                r#"{{"customers":[],"projects":[],"issues":[],"time_entries":[],"tasks":[{}]}}"#,
                task("null", "3")
            ),
            INVALID_TASK_REF,
        ),
        (
            format!(
                r#"{{"customers":[],"projects":[],"issues":[],"time_entries":[],"tasks":[{}],"task_reminders":[{{"id":1,"task_id":6,"offset_minutes":0,"at":null,"state":"pending","snoozed_until":null,"fired_for":null,"created_at":"c"}}]}}"#,
                task("null", "null")
            ),
            INVALID_TASK_REMINDER_REF,
        ),
    ];
    for (json, message) in cases {
        let err = inner_restore_data(&json, &pool).await.unwrap_err();
        assert_eq!(err.to_string(), message);
        assert_eq!(
            count(&pool, "tasks").await,
            2,
            "a rejected restore keeps the data"
        );
        assert_eq!(count(&pool, "customers").await, 1);
    }
}

#[tokio::test]
async fn test_restore_backup_without_tasks_field_still_clears_other_tables() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;
    let legacy = r#"{"customers":[{"id":1,"name":"C","use_as_default":false}],"projects":[],"issues":[],"time_entries":[]}"#;

    inner_restore_data(legacy, &pool)
        .await
        .expect("legacy backup must restore");

    assert_eq!(
        count(&pool, "tasks").await,
        2,
        "absent is not empty: tasks are kept"
    );
    assert_eq!(
        count(&pool, "travel").await,
        0,
        "replace clears travel not in the backup"
    );
}

#[tokio::test]
async fn test_restore_overwrites_existing_data() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;
    let json = inner_backup_data(&pool).await.expect("backup failed");

    sqlx::query("INSERT INTO customers (id, Name, UseAsDefault) VALUES (2, 'Extra Co', 0)")
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query("UPDATE customers SET Name = 'Renamed' WHERE id = 1")
        .execute(&pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO time_entries (id, IssueId, Date, Hours, Notes) VALUES (2, 1, '2024-01-02', 1.0, NULL)")
        .execute(&pool)
        .await
        .unwrap();

    inner_restore_data(&json, &pool)
        .await
        .expect("restore failed");

    let result: BackupData =
        serde_json::from_str(&inner_backup_data(&pool).await.unwrap()).unwrap();
    let customers: Vec<_> = result.customers.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(customers, vec!["Test Co"]);
    let entries: Vec<_> = result.time_entries.iter().map(|e| e.id).collect();
    assert_eq!(entries, vec![1]);
    let tasks = result.tasks.unwrap();
    assert_eq!(tasks.len(), 2);
    assert_eq!(tasks[0].issue_id, Some(1));
}

#[tokio::test]
async fn test_restore_invalid_json_keeps_data() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;

    let err = inner_restore_data("not json", &pool).await.unwrap_err();
    assert!(err.to_string().starts_with("Invalid backup JSON"));

    let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM customers")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(count.0, 1);
}
