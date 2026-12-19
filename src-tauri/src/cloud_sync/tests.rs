//! Sync rules against `FakeTransport`: two devices (two databases) share one fake iCloud.
use super::engine::{self, run_pass, PassOutcome};
use super::fake::{FakeServer, FakeTransport};
use super::records;
use super::transport::*;
use serde_json::json;
use sqlx::{Pool, Sqlite};
use std::collections::HashSet;
use std::sync::{Arc, Mutex};

struct Device {
    pool: Pool<Sqlite>,
    cloud: FakeTransport,
}

impl Device {
    async fn new(server: &Arc<Mutex<FakeServer>>) -> Device {
        Device {
            pool: crate::test_db().await,
            cloud: FakeTransport::new(server.clone()),
        }
    }

    async fn sync(&self) -> PassOutcome {
        run_pass(&self.pool, &self.cloud, &HashSet::new())
            .await
            .expect("pass failed")
    }

    async fn exec(&self, sql: &str) {
        sqlx::raw_sql(sqlx::AssertSqlSafe(sql.to_string()))
            .execute(&self.pool)
            .await
            .unwrap();
    }

    async fn one<T>(&self, sql: &str) -> T
    where
        T: for<'r> sqlx::Decode<'r, Sqlite> + sqlx::Type<Sqlite> + Send + Unpin,
    {
        sqlx::query_scalar(sqlx::AssertSqlSafe(sql.to_string()))
            .fetch_one(&self.pool)
            .await
            .unwrap()
    }

    async fn all<T>(&self, sql: &str) -> Vec<T>
    where
        T: for<'r> sqlx::Decode<'r, Sqlite> + sqlx::Type<Sqlite> + Send + Unpin,
    {
        sqlx::query_scalar(sqlx::AssertSqlSafe(sql.to_string()))
            .fetch_all(&self.pool)
            .await
            .unwrap()
    }

    /// Every record this device would send for its current rows.
    async fn records(&self) -> Vec<SyncRecord> {
        let mut conn = self.pool.acquire().await.unwrap();
        let mut refs: Vec<RecordRef> = Vec::new();
        for (t, sql) in [
            (RecordType::Folder, "SELECT SyncId FROM folders"),
            (RecordType::Note, "SELECT SyncId FROM notes"),
            (RecordType::Task, "SELECT SyncId FROM tasks"),
            (
                RecordType::TaskReminder,
                "SELECT SyncId FROM task_reminders",
            ),
            (RecordType::Handover, "SELECT Date FROM handovers"),
            (
                RecordType::Settings,
                "SELECT 'singleton' FROM sync_meta WHERE Key = 'settings_updated_at_utc'",
            ),
        ] {
            for name in self.all::<String>(sql).await {
                refs.push(RecordRef {
                    record_type: t,
                    name,
                });
            }
        }
        let mut out = Vec::new();
        for r in refs {
            out.extend(records::load(&r, &mut conn).await.unwrap());
        }
        out.sort_by(|a, b| (a.record_type, &a.name).cmp(&(b.record_type, &b.name)));
        out
    }

    async fn outbox_len(&self) -> i64 {
        self.one("SELECT COUNT(*) FROM sync_outbox").await
    }
}

/// Syncs both devices until a round sends nothing; panics if that never happens.
async fn settle(a: &Device, b: &Device) {
    for _ in 0..6 {
        let (x, y) = (a.sync().await, b.sync().await);
        if x.sent == 0 && y.sent == 0 && x.applied == 0 && y.applied == 0 {
            return;
        }
    }
    panic!("devices never settled");
}

fn server() -> Arc<Mutex<FakeServer>> {
    FakeServer::shared()
}

fn utc(minute: u32) -> String {
    // Later than any row stamped "now" by the triggers.
    format!("2099-12-08T10:{minute:02}:00.000Z")
}

const SEVEN: &str = "
    INSERT INTO folders (id, ParentId, Name, Position) VALUES (1, NULL, 'Work', 0), (2, 1, 'Sub', 1);
    INSERT INTO notes (id, FolderId, Title, Body, Pinned, CreatedAt, UpdatedAt, Position, Kind)
        VALUES (1, 2, 'Plan', 'see #acme', 1, '2026-12-08T09:00:00.000', '2026-12-08T09:30:00.000', 2, 'markdown');
    INSERT INTO tasks (id, Title, Notes, DueDate, DueTime, Repeat, Weekdays, NoteId, CreatedAt, UpdatedAt)
        VALUES (1, 'Call', 'n', '2026-12-09', '09:00', 'weekly', '2,4', 1, '2026-12-08T09:00:00.000', '2026-12-08T09:00:00.000');
    INSERT INTO task_reminders (id, TaskId, OffsetMinutes, State, FiredFor, CreatedAt)
        VALUES (1, 1, 15, 'sent', '2026-12-09T08:45:00.000', '2026-12-08T09:00:00.000');
    INSERT INTO handovers (Date, Body, DismissedAt, CreatedAt, UpdatedAt)
        VALUES ('2026-12-08', 'Tomorrow: ship', NULL, '2026-12-08T17:00:00.000', '2026-12-08T17:00:00.000');
    INSERT INTO scratchpad (id, Body, UpdatedAt, Kind) VALUES (1, '{\"a\":1}', '2026-12-08T08:00:00.000', 'json');
    INSERT INTO app_settings (Key, Value) VALUES ('theme', 'dark'), ('daily_target', '7.5');";

#[tokio::test]
async fn all_six_record_types_round_trip_between_devices() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(SEVEN).await;

    let sent = mac.sync().await;
    assert_eq!(
        sent.sent, 7,
        "2 folders, note, task, reminder, handover, settings (scratchpad stays local)"
    );
    assert_eq!(mac.outbox_len().await, 0);
    let got = phone.sync().await;
    assert_eq!(got.applied, 7);
    assert!(got.tasks && got.handovers && got.settings && got.folders);
    assert_eq!(phone.records().await, mac.records().await);
    assert_eq!(server.lock().unwrap().all(), mac.records().await);
    assert_eq!(
        phone.one::<i64>("SELECT COUNT(*) FROM scratchpad").await,
        0,
        "scratchpad does not sync to other devices"
    );
    // Links arrive as local ids.
    let (note_folder, task_note, reminder_task): (String, String, String) = (
        phone
            .one("SELECT f.Name FROM notes n JOIN folders f ON f.id = n.FolderId")
            .await,
        phone
            .one("SELECT n.Title FROM tasks t JOIN notes n ON n.id = t.NoteId")
            .await,
        phone
            .one("SELECT t.Title FROM task_reminders r JOIN tasks t ON t.id = r.TaskId")
            .await,
    );
    assert_eq!(
        (
            note_folder.as_str(),
            task_note.as_str(),
            reminder_task.as_str()
        ),
        ("Sub", "Plan", "Call")
    );
    let theme: String = phone
        .one("SELECT Value FROM app_settings WHERE Key = 'theme'")
        .await;
    assert_eq!(theme, "dark");
    let indexed: i64 = phone
        .one("SELECT COUNT(*) FROM notes_fts WHERE notes_fts MATCH 'acme'")
        .await;
    assert_eq!(indexed, 1, "inbound notes are searchable");
    let refs: i64 = phone.one("SELECT COUNT(*) FROM note_refs").await;
    assert_eq!(refs, 1, "and their #tags are indexed");

    // Update on the phone, then delete on the Mac.
    phone
        .exec("UPDATE tasks SET Title = 'Call back'; UPDATE handovers SET DismissedAt = 'x'")
        .await;
    phone.sync().await;
    mac.sync().await;
    assert_eq!(mac.records().await, phone.records().await);
    mac.exec("DELETE FROM tasks; DELETE FROM handovers; DELETE FROM scratchpad; DELETE FROM folders WHERE id = 2").await;
    mac.sync().await;
    phone.sync().await;
    assert_eq!(phone.one::<i64>("SELECT COUNT(*) FROM tasks").await, 0);
    assert_eq!(
        phone
            .one::<i64>("SELECT COUNT(*) FROM task_reminders")
            .await,
        0
    );
    assert_eq!(phone.one::<i64>("SELECT COUNT(*) FROM handovers").await, 0);
    assert_eq!(
        phone.records().await,
        mac.records().await,
        "the note moved to the root on both"
    );
    assert_eq!(server.lock().unwrap().all(), mac.records().await);
}

#[tokio::test]
async fn a_fresh_install_never_clobbers_settings_already_in_icloud() {
    let server = server();
    let phone = Device::new(&server).await;
    phone.exec(SEVEN).await;
    phone.sync().await;

    let fresh = Device::new(&server).await;
    // Defaults read fine but were never written.
    assert_eq!(
        crate::app_settings::get_theme(&fresh.pool).await.unwrap(),
        "system"
    );
    fresh.sync().await;
    let sent: Vec<RecordType> = fresh
        .cloud
        .requests
        .lock()
        .unwrap()
        .iter()
        .flat_map(|r| r.saves.iter().map(|s| s.record_type))
        .collect();
    assert!(!sent.contains(&RecordType::Settings));
    assert_eq!(
        crate::app_settings::get_theme(&fresh.pool).await.unwrap(),
        "dark"
    );
}

#[tokio::test]
async fn last_write_wins_per_record_in_both_directions() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec("INSERT INTO notes (id, Title, CreatedAt, UpdatedAt) VALUES (1, 'N', 'c', 'u')")
        .await;
    mac.sync().await;
    phone.sync().await;

    // Offline edits; the phone's is later.
    mac.exec(&format!(
        "UPDATE notes SET Body = 'mac', UpdatedAtUtc = '{}'",
        utc(1)
    ))
    .await;
    phone
        .exec(&format!(
            "UPDATE notes SET Body = 'phone', UpdatedAtUtc = '{}'",
            utc(2)
        ))
        .await;
    mac.exec("UPDATE sync_outbox SET Rev = Rev").await;
    phone.sync().await;
    mac.sync().await; // the Mac's older save is rejected; it takes the phone's
    phone.sync().await;
    for d in [&mac, &phone] {
        assert_eq!(d.one::<String>("SELECT Body FROM notes").await, "phone");
        assert_eq!(d.outbox_len().await, 0);
    }

    // Now the Mac's edit is later: it wins on the phone.
    mac.exec(&format!(
        "UPDATE notes SET Body = 'mac again', UpdatedAtUtc = '{}'",
        utc(5)
    ))
    .await;
    phone
        .exec(&format!(
            "UPDATE notes SET Body = 'phone again', UpdatedAtUtc = '{}'",
            utc(4)
        ))
        .await;
    phone.sync().await;
    mac.sync().await;
    phone.sync().await;
    for d in [&mac, &phone] {
        assert_eq!(d.one::<String>("SELECT Body FROM notes").await, "mac again");
    }
}

fn record(t: RecordType, name: &str, fields: serde_json::Value) -> SyncRecord {
    SyncRecord {
        record_type: t,
        name: name.into(),
        fields: fields.as_object().unwrap().clone(),
    }
}

#[tokio::test]
async fn children_that_arrive_before_their_parents_wait_for_them() {
    let server = server();
    let phone_records = [
        record(
            RecordType::TaskReminder,
            "r1",
            json!({"taskSyncId": "t1", "offsetMinutes": 5, "state": "pending", "createdAt": "c", "updatedAtUtc": utc(1)}),
        ),
        record(
            RecordType::Task,
            "t1",
            json!({"title": "T", "done": 0, "repeatRule": "none", "weekdays": "", "noteSyncId": "n1", "createdAt": "c", "updatedAt": "u", "updatedAtUtc": utc(1)}),
        ),
        record(
            RecordType::Note,
            "n1",
            json!({"title": "N", "body": "", "folderSyncId": "child", "pinned": 0, "position": 0, "kind": "markdown", "createdAt": "c", "updatedAt": "u", "updatedAtUtc": utc(1)}),
        ),
        record(
            RecordType::Folder,
            "child",
            json!({"name": "Child", "parentSyncId": "parent", "position": 0, "updatedAtUtc": utc(1)}),
        ),
        record(
            RecordType::Folder,
            "parent",
            json!({"name": "Parent", "position": 0, "updatedAtUtc": utc(1)}),
        ),
    ];
    for r in phone_records {
        server.lock().unwrap().put(r);
    }
    // One record per fetch: every child comes a batch before its parent.
    let mac = Device {
        pool: crate::test_db().await,
        cloud: FakeTransport::new(server.clone()).with_batch_size(1),
    };
    let out = mac.sync().await;
    assert_eq!(out.applied, 5, "{:?}", out.problems);
    let chain: String = mac
        .one(
            "SELECT p.Name || '/' || f.Name || '/' || n.Title || '/' || t.Title || '/' || r.OffsetMinutes
             FROM task_reminders r JOIN tasks t ON t.id = r.TaskId JOIN notes n ON n.id = t.NoteId
             JOIN folders f ON f.id = n.FolderId JOIN folders p ON p.id = f.ParentId",
        )
        .await;
    assert_eq!(chain, "Parent/Child/N/T/5");
    assert_eq!(
        mac.one::<i64>("SELECT COUNT(*) FROM sync_pending_inbound")
            .await,
        0
    );
    assert_eq!(
        mac.cloud.requests.lock().unwrap().len(),
        5,
        "fetched until nothing more came"
    );

    // Across passes too: a reminder whose task never came stays staged, then resolves.
    server.lock().unwrap().put(record(RecordType::TaskReminder, "r2", json!({"taskSyncId": "t2", "at": "2026-12-09T09:00:00.000", "state": "pending", "createdAt": "c", "updatedAtUtc": utc(2)})));
    mac.sync().await;
    assert_eq!(
        mac.one::<i64>("SELECT COUNT(*) FROM sync_pending_inbound")
            .await,
        1
    );
    server.lock().unwrap().put(record(RecordType::Task, "t2", json!({"title": "Later", "done": 0, "repeatRule": "none", "weekdays": "", "createdAt": "c", "updatedAt": "u", "updatedAtUtc": utc(2)})));
    mac.sync().await;
    assert_eq!(
        mac.one::<i64>("SELECT COUNT(*) FROM sync_pending_inbound")
            .await,
        0
    );
    assert_eq!(
        mac.one::<i64>("SELECT COUNT(*) FROM task_reminders").await,
        2
    );
    assert_eq!(
        mac.outbox_len().await,
        0,
        "inbound records are not sent back"
    );
}

#[tokio::test]
async fn offline_duplicate_note_titles_get_a_suffix_on_the_older_note() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(&format!("INSERT INTO notes (Title, CreatedAt, UpdatedAt, UpdatedAtUtc) VALUES ('Äpple', 'c', 'u', '{}')", utc(1))).await;
    phone.exec(&format!("INSERT INTO notes (Title, CreatedAt, UpdatedAt, UpdatedAtUtc) VALUES ('äPPLE', 'c', 'u', '{}')", utc(2))).await;
    let long = "x".repeat(200);
    mac.exec(&format!("INSERT INTO notes (Title, CreatedAt, UpdatedAt, UpdatedAtUtc) VALUES ('{long}', 'c', 'u', '{}')", utc(3))).await;
    phone.exec(&format!("INSERT INTO notes (Title, CreatedAt, UpdatedAt, UpdatedAtUtc) VALUES ('{long}', 'c', 'u', '{}')", utc(4))).await;
    // The phone's notes are newer: the Mac's get "(2)".
    settle(&mac, &phone).await;
    for d in [&mac, &phone] {
        let titles: Vec<String> = d.all("SELECT Title FROM notes ORDER BY Title").await;
        let clamped = format!("{} (2)", "x".repeat(196));
        assert_eq!(
            titles,
            vec![
                clamped.clone(),
                long.clone(),
                "Äpple (2)".into(),
                "äPPLE".into()
            ]
        );
        assert_eq!(clamped.chars().count(), 200);
    }
    assert_eq!(phone.records().await, mac.records().await);
    assert_eq!(
        engine::free_note_title("A", &["a (2)".to_string()].into()),
        "A (3)"
    );
}

#[tokio::test]
async fn offline_duplicate_sibling_folders_and_cycles_are_repaired() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec("INSERT INTO folders (id, Name) VALUES (1, 'X'), (2, 'Y')")
        .await;
    mac.sync().await;
    phone.sync().await;
    // Offline: the Mac puts Y under X, the phone (later) X under Y; both create "Ideas".
    mac.exec(&format!(
        "UPDATE folders SET ParentId = 1, UpdatedAtUtc = '{}' WHERE Name = 'Y'",
        utc(10)
    ))
    .await;
    phone.exec(&format!(
        "UPDATE folders SET ParentId = (SELECT id FROM folders WHERE Name = 'Y'), UpdatedAtUtc = '{}' WHERE Name = 'X'",
        utc(11)
    ))
    .await;
    mac.exec(&format!(
        "INSERT INTO folders (Name, UpdatedAtUtc) VALUES ('Ideas', '{}')",
        utc(1)
    ))
    .await;
    phone
        .exec(&format!(
            "INSERT INTO folders (Name, UpdatedAtUtc) VALUES ('IDEAS', '{}')",
            utc(2)
        ))
        .await;
    settle(&mac, &phone).await;
    for d in [&mac, &phone] {
        let tree: Vec<String> = d
            .all("SELECT f.Name || ' < ' || COALESCE(p.Name, '-') FROM folders f LEFT JOIN folders p ON p.id = f.ParentId ORDER BY f.Name")
            .await;
        // The cycle's older move (Y under X) lost: Y went back to the root, X stays under Y.
        assert_eq!(tree, vec!["IDEAS < -", "Ideas 2 < -", "X < Y", "Y < -"]);
    }
    assert_eq!(phone.records().await, mac.records().await);
}

#[tokio::test]
async fn deletes_cascade_and_unlinks_reach_the_other_device() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(SEVEN).await;
    mac.sync().await;
    phone.sync().await;

    // Deleting the note unlinks the task: the task is sent with no note.
    crate::commands::notes::inner_delete_note(1, &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    phone.sync().await;
    let note: Option<i64> = phone.one("SELECT NoteId FROM tasks").await;
    assert_eq!(note, None);
    // Deleting the task deletes its reminders everywhere.
    crate::commands::tasks::inner_delete_task(1, &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    assert!(server
        .lock()
        .unwrap()
        .all()
        .iter()
        .all(|r| !matches!(r.record_type, RecordType::Task | RecordType::TaskReminder)));
    phone.sync().await;
    assert_eq!(
        phone
            .one::<i64>("SELECT COUNT(*) FROM task_reminders")
            .await,
        0
    );
    assert_eq!(phone.records().await, mac.records().await);
}

#[tokio::test]
async fn deleting_a_folder_sends_the_children_it_moved() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(SEVEN).await;
    mac.sync().await;
    phone.sync().await;
    mac.exec("DELETE FROM folders WHERE id = 1").await; // Sub and Plan move up
    mac.sync().await;
    phone.sync().await;
    let roots: Vec<String> = phone
        .all("SELECT Name FROM folders WHERE ParentId IS NULL")
        .await;
    assert_eq!(roots, vec!["Sub"]);
    assert_eq!(phone.records().await, mac.records().await);
}

#[tokio::test]
async fn a_handover_deleted_then_written_again_is_sent_not_deleted() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    crate::commands::handovers::inner_save_handover("2026-12-08", "first", &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    phone.sync().await;
    crate::commands::handovers::inner_save_handover("2026-12-08", " ", &mac.pool)
        .await
        .unwrap(); // deletes
    crate::commands::handovers::inner_save_handover("2026-12-08", "second", &mac.pool)
        .await
        .unwrap();
    assert_eq!(
        mac.one::<i64>("SELECT COUNT(*) FROM sync_tombstones").await,
        0
    );
    mac.sync().await;
    phone.sync().await;
    assert_eq!(
        phone.one::<String>("SELECT Body FROM handovers").await,
        "second"
    );
}

#[tokio::test]
async fn customer_and_project_renames_send_the_rewritten_notes() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    let customer = crate::commands::customers::inner_create_customer("Acme", &mac.pool)
        .await
        .unwrap();
    let project = crate::commands::projects::inner_create_project(customer.id, "Web", &mac.pool)
        .await
        .unwrap();
    let note = crate::commands::notes::inner_create_note_titled("N", None, &mac.pool)
        .await
        .unwrap();
    crate::commands::notes::inner_update_note_body(note.id, "see #acme and #acme/web", &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    phone.sync().await;
    crate::commands::customers::inner_update_customer(customer.id, "Globex", &mac.pool)
        .await
        .unwrap();
    crate::commands::projects::inner_update_project(project.id, "App", &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    phone.sync().await;
    assert_eq!(
        phone.one::<String>("SELECT Body FROM notes").await,
        "see #globex and #globex/app"
    );
}

#[tokio::test]
async fn a_reminder_the_scheduler_sends_reaches_the_phone_as_sent() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 9)
        .unwrap()
        .and_hms_opt(8, 0, 0)
        .unwrap();
    let input = crate::commands::tasks::TaskInput {
        title: "Call".into(),
        due_date: Some("2026-12-09".into()),
        due_time: Some("09:00".into()),
        ..Default::default()
    };
    let reminder = crate::commands::tasks::TaskReminderInput {
        offset_minutes: Some(15),
        at: None,
    };
    crate::commands::tasks::inner_create_task(&input, &[reminder], now, &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    phone.sync().await;
    let fired =
        crate::commands::tasks::inner_fire_due(&mac.pool, now + chrono::Duration::minutes(46))
            .await
            .unwrap();
    assert_eq!(fired.fired.len(), 1);
    mac.sync().await;
    phone.sync().await;
    assert_eq!(
        phone
            .one::<String>("SELECT State FROM task_reminders")
            .await,
        "sent"
    );
}

#[tokio::test]
async fn completions_wait_out_the_undo_window_one_off_and_repeating() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 9)
        .unwrap()
        .and_hms_opt(8, 0, 0)
        .unwrap();
    let make = |title: &str, repeat: &str| crate::commands::tasks::TaskInput {
        title: title.into(),
        due_date: Some("2026-12-09".into()),
        repeat: repeat.into(),
        ..Default::default()
    };
    let one = crate::commands::tasks::inner_create_task(&make("once", "none"), &[], now, &mac.pool)
        .await
        .unwrap();
    let rep =
        crate::commands::tasks::inner_create_task(&make("daily", "daily"), &[], now, &mac.pool)
            .await
            .unwrap();
    mac.sync().await;
    phone.sync().await;

    let a = crate::commands::tasks::inner_complete_task(one.id, now, &mac.pool)
        .await
        .unwrap();
    crate::commands::tasks::inner_complete_task(rep.id, now, &mac.pool)
        .await
        .unwrap();
    let held: HashSet<String> = mac
        .all("SELECT SyncId FROM tasks")
        .await
        .into_iter()
        .collect();
    let out = run_pass(&mac.pool, &mac.cloud, &held).await.unwrap();
    assert_eq!(out.sent, 0, "both completions held back");
    phone.sync().await;
    assert_eq!(
        phone
            .one::<i64>("SELECT COUNT(*) FROM tasks WHERE Done = 1")
            .await,
        0
    );
    assert_eq!(
        phone
            .one::<String>("SELECT DueDate FROM tasks WHERE Title = 'daily'")
            .await,
        "2026-12-09"
    );

    // Undo inside the window: the phone never sees the completion.
    crate::commands::tasks::inner_undo_complete_task(&a.undo.unwrap(), &mac.pool)
        .await
        .unwrap();
    mac.sync().await; // the window closed
    phone.sync().await;
    assert_eq!(
        phone
            .one::<i64>("SELECT COUNT(*) FROM tasks WHERE Done = 1")
            .await,
        0
    );
    assert_eq!(
        phone
            .one::<String>("SELECT DueDate FROM tasks WHERE Title = 'daily'")
            .await,
        "2026-12-10"
    );
}

#[tokio::test]
async fn undo_refuses_after_an_inbound_change_to_the_task() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 9)
        .unwrap()
        .and_hms_opt(8, 0, 0)
        .unwrap();
    let input = crate::commands::tasks::TaskInput {
        title: "T".into(),
        ..Default::default()
    };
    let t = crate::commands::tasks::inner_create_task(&input, &[], now, &mac.pool)
        .await
        .unwrap();
    mac.sync().await;
    phone.sync().await;
    let done = crate::commands::tasks::inner_complete_task(t.id, now, &mac.pool)
        .await
        .unwrap();
    // The phone renames it with a later stamp but the same local UpdatedAt text.
    let updated_at: String = mac.one("SELECT UpdatedAt FROM tasks").await;
    phone.exec(&format!("UPDATE tasks SET Title = 'Renamed', UpdatedAt = '{updated_at}', Done = 1, UpdatedAtUtc = '2099-01-01T00:00:00.000Z'")).await;
    phone.sync().await;
    let held: HashSet<String> = mac
        .all("SELECT SyncId FROM tasks")
        .await
        .into_iter()
        .collect();
    run_pass(&mac.pool, &mac.cloud, &held).await.unwrap();
    let err =
        crate::commands::tasks::inner_undo_complete_task(&done.undo.unwrap(), &mac.pool).await;
    assert!(err.is_err(), "the task changed meanwhile");
}

#[tokio::test]
async fn bodies_over_500_kb_round_trip() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    let body = "ä".repeat(300_000); // 600 KB: the Swift codec moves it into a CKAsset
    mac.exec(&format!("INSERT INTO notes (Title, Body, Kind, CreatedAt, UpdatedAt) VALUES ('Big', '{body}', 'json', 'c', 'u')")).await;
    mac.sync().await;
    phone.sync().await;
    assert_eq!(phone.one::<String>("SELECT Body FROM notes").await, body);
}

#[tokio::test]
async fn a_restore_makes_icloud_match_the_mac() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(SEVEN).await;
    mac.sync().await;
    let backup = crate::commands::backup::inner_backup_data(&mac.pool)
        .await
        .unwrap();
    // A pre-scratchpad backup: no scratchpad in it.
    let mut backup: serde_json::Value = serde_json::from_str(&backup).unwrap();
    backup.as_object_mut().unwrap().remove("scratchpad");
    // Meanwhile the phone adds a note and edits the task (later than the backup).
    phone.sync().await;
    phone.exec("INSERT INTO notes (Title, CreatedAt, UpdatedAt) VALUES ('Phone only', 'c', 'u'); UPDATE tasks SET Title = 'Phone edit'").await;
    phone.sync().await;

    crate::commands::backup::inner_restore_data(&backup.to_string(), &mac.pool)
        .await
        .unwrap();
    let out = mac.sync().await;
    assert!(out.problems.is_empty(), "{:?}", out.problems);
    let pending: Option<String> = engine::get_meta(&mac.pool, crate::db::RESTORE_PENDING_KEY)
        .await
        .unwrap();
    assert_eq!(pending, None, "done");
    assert_eq!(
        server.lock().unwrap().all(),
        mac.records().await,
        "iCloud holds exactly the restored data"
    );
    phone.sync().await;
    assert_eq!(phone.records().await, mac.records().await);
    assert_eq!(phone.one::<String>("SELECT Title FROM tasks").await, "Call");
    assert_eq!(phone.one::<i64>("SELECT COUNT(*) FROM scratchpad").await, 0);
}

#[tokio::test]
async fn a_restore_wins_over_a_phone_whose_clock_is_ahead() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(SEVEN).await;
    mac.sync().await;
    let backup = crate::commands::backup::inner_backup_data(&mac.pool)
        .await
        .unwrap();
    phone.sync().await;
    // The phone's clock runs ahead: its edit is stamped later than the Mac's "now".
    phone
        .exec(&format!(
            "UPDATE tasks SET Title = 'Phone edit', UpdatedAtUtc = '{}'",
            utc(1)
        ))
        .await;
    phone.sync().await;

    crate::commands::backup::inner_restore_data(&backup, &mac.pool)
        .await
        .unwrap();
    let out = mac.sync().await;
    assert!(out.problems.is_empty(), "{:?}", out.problems);
    mac.sync().await; // a normal pass must not undo the restore
    phone.sync().await;
    assert_eq!(mac.one::<String>("SELECT Title FROM tasks").await, "Call");
    assert_eq!(phone.one::<String>("SELECT Title FROM tasks").await, "Call");
}

#[tokio::test]
async fn synced_devices_settle_with_no_feedback_loop() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec(SEVEN).await;
    phone
        .exec("INSERT INTO notes (Title, CreatedAt, UpdatedAt) VALUES ('Phone', 'c', 'u')")
        .await;
    for _ in 0..2 {
        mac.sync().await;
        phone.sync().await;
    }
    let before = (mac.cloud.saves_sent(), phone.cloud.saves_sent());
    for _ in 0..3 {
        let (a, b) = (mac.sync().await, phone.sync().await);
        assert_eq!((a.sent, b.sent, a.applied, b.applied), (0, 0, 0, 0));
    }
    assert_eq!((mac.cloud.saves_sent(), phone.cloud.saves_sent()), before);
    assert_eq!((mac.outbox_len().await, phone.outbox_len().await), (0, 0));
    assert_eq!(phone.records().await, mac.records().await);
}

#[tokio::test]
async fn a_local_edit_beats_a_remote_delete() {
    let server = server();
    let mac = Device::new(&server).await;
    let phone = Device::new(&server).await;
    mac.exec("INSERT INTO notes (Title, CreatedAt, UpdatedAt) VALUES ('N', 'c', 'u')")
        .await;
    mac.sync().await;
    phone.sync().await;
    phone.exec("DELETE FROM notes").await;
    phone.sync().await;
    mac.exec("UPDATE notes SET Body = 'still needed'").await;
    mac.sync().await;
    phone.sync().await;
    assert_eq!(
        phone.one::<String>("SELECT Body FROM notes").await,
        "still needed"
    );
}

#[tokio::test]
async fn an_invalid_record_is_reported_and_the_rest_applies() {
    let server = server();
    server.lock().unwrap().put(record(RecordType::Task, "bad", json!({"title": "T", "done": 0, "repeatRule": "hourly", "weekdays": "", "createdAt": "c", "updatedAt": "u", "updatedAtUtc": utc(1)})));
    server.lock().unwrap().put(record(RecordType::Handover, "2026-12-08", json!({"date": "2026-12-08", "body": "ok", "createdAt": "c", "updatedAt": "u", "updatedAtUtc": utc(1)})));
    let mac = Device::new(&server).await;
    let out = mac.sync().await;
    assert_eq!(out.problems.len(), 1, "{:?}", out.problems);
    assert_eq!(mac.one::<i64>("SELECT COUNT(*) FROM handovers").await, 1);
    assert_eq!(mac.one::<i64>("SELECT COUNT(*) FROM tasks").await, 0);
}

#[tokio::test]
async fn fake_server_rejects_record_type_collision_on_same_record_name() {
    let server = server();
    let settings = record(
        RecordType::Settings,
        SINGLETON,
        json!({"theme": "dark", "dailyTarget": 7.5, "updatedAtUtc": utc(1)}),
    );
    server.lock().unwrap().put(settings.clone());

    let cloud = FakeTransport::new(Arc::clone(&server));
    let colliding = record(
        RecordType::Note,
        SINGLETON,
        json!({
            "title": "Bad", "body": "", "pinned": 0, "position": 0,
            "kind": "markdown", "createdAt": "c", "updatedAt": "u", "updatedAtUtc": utc(2)
        }),
    );
    let resp = cloud
        .sync(SyncRequest {
            saves: vec![colliding.clone()],
            ..Default::default()
        })
        .await
        .unwrap();
    assert!(resp.saved.is_empty());
    assert!(resp.conflicts.is_empty());
    assert_eq!(resp.failed.len(), 1);
    assert_eq!(resp.failed[0].record, colliding.reference());
    assert!(resp.failed[0].message.contains("BadgerSettings"));
    assert!(resp.failed[0].message.contains("BadgerNote"));
    assert_eq!(server.lock().unwrap().all(), vec![settings]);
}

#[tokio::test]
async fn restore_never_deletes_singleton_and_preserves_local_scratchpad() {
    let server = server();
    let mac = Device::new(&server).await;
    mac.exec(SEVEN).await;
    mac.sync().await;
    let backup = crate::commands::backup::inner_backup_data(&mac.pool)
        .await
        .unwrap();
    crate::commands::backup::inner_restore_data(&backup, &mac.pool)
        .await
        .unwrap();
    let out = mac.sync().await;
    assert!(out.problems.is_empty(), "{:?}", out.problems);
    let deleted_singletons: Vec<RecordRef> = mac
        .cloud
        .requests
        .lock()
        .unwrap()
        .iter()
        .flat_map(|r| r.deletes.iter().cloned())
        .filter(|d| d.name == SINGLETON)
        .collect();
    assert!(
        deleted_singletons.is_empty(),
        "never emit delete for singleton: {deleted_singletons:?}"
    );
    assert_eq!(
        mac.one::<String>("SELECT Body FROM scratchpad WHERE id = 1")
            .await,
        "{\"a\":1}"
    );
}

#[tokio::test]
async fn an_unavailable_account_fails_the_pass_and_keeps_changes_queued() {
    let server = server();
    let mac = Device::new(&server).await;
    mac.exec("INSERT INTO notes (Title, CreatedAt, UpdatedAt) VALUES ('N', 'c', 'u')")
        .await;
    *mac.cloud.status.lock().unwrap() = AccountStatus::NoAccount;
    let err = run_pass(&mac.pool, &mac.cloud, &HashSet::new())
        .await
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "Sign in to iCloud in System Settings to use iCloud Sync"
    );
    assert_eq!(mac.outbox_len().await, 1);
    *mac.cloud.status.lock().unwrap() = AccountStatus::Available;
    mac.sync().await;
    assert_eq!(mac.outbox_len().await, 0);
}
