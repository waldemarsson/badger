//! Local rows ↔ CloudKit records. Integer foreign keys travel as the parent's `SyncId`.
use super::transport::{RecordRef, RecordType, SyncRecord, SINGLETON};
use serde_json::{json, Map, Value};
use sqlx::{Row, SqliteConnection};

/// Why an inbound record wasn't applied.
#[derive(Debug)]
pub enum ApplyError {
    /// Its parent (folder, note or task) hasn't arrived yet: staged in `sync_pending_inbound`.
    MissingParent,
    /// Malformed or rejected by a constraint; skipped and reported.
    Invalid(String),
    Db(sqlx::Error),
}

impl From<sqlx::Error> for ApplyError {
    fn from(e: sqlx::Error) -> Self {
        ApplyError::Db(e)
    }
}

/// What an applied inbound record changed, for the UI refresh and the semantic index.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Changed {
    Folder,
    Note(i64),
    Task,
    Handover,
    Scratchpad,
    Settings,
}

fn table(t: RecordType) -> &'static str {
    match t {
        RecordType::Folder => "folders",
        RecordType::Note => "notes",
        RecordType::Task => "tasks",
        RecordType::TaskReminder => "task_reminders",
        RecordType::Handover => "handovers",
        RecordType::Scratchpad => "scratchpad",
        RecordType::Settings => "app_settings",
    }
}

/// The record's `UpdatedAtUtc` as stored here, `None` when the row doesn't exist (or, for
/// settings, was never written).
pub async fn local_updated_at(
    reference: &RecordRef,
    conn: &mut SqliteConnection,
) -> Result<Option<String>, sqlx::Error> {
    let name = reference.name.as_str();
    let sql = match reference.record_type {
        RecordType::Folder | RecordType::Note | RecordType::Task | RecordType::TaskReminder => {
            format!(
                "SELECT UpdatedAtUtc FROM {} WHERE SyncId = ?",
                table(reference.record_type)
            )
        }
        RecordType::Handover => "SELECT UpdatedAtUtc FROM handovers WHERE Date = ?".into(),
        RecordType::Scratchpad => {
            "SELECT UpdatedAtUtc FROM scratchpad WHERE id = 1 AND ? = 'singleton'".into()
        }
        RecordType::Settings => {
            "SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc' AND ? = 'singleton'"
                .into()
        }
    };
    let found: Option<Option<String>> = sqlx::query_scalar(sqlx::AssertSqlSafe(sql))
        .bind(name)
        .fetch_optional(&mut *conn)
        .await?;
    Ok(found.flatten())
}

fn put(fields: &mut Map<String, Value>, key: &str, value: Option<Value>) {
    if let Some(v) = value.filter(|v| !v.is_null()) {
        fields.insert(key.to_string(), v);
    }
}

/// Builds the record for a local row, `None` when it no longer exists (or an untouched
/// singleton, which is never sent).
pub async fn load(
    reference: &RecordRef,
    conn: &mut SqliteConnection,
) -> Result<Option<SyncRecord>, sqlx::Error> {
    let name = reference.name.as_str();
    let mut f = Map::new();
    let found = match reference.record_type {
        RecordType::Folder => {
            let row = sqlx::query(
                "SELECT f.Name, p.SyncId AS Parent, f.Position, f.UpdatedAtUtc FROM folders f
                 LEFT JOIN folders p ON p.id = f.ParentId WHERE f.SyncId = ?",
            )
            .bind(name)
            .fetch_optional(&mut *conn)
            .await?;
            row.map(|r| {
                put(&mut f, "name", Some(json!(r.get::<String, _>("Name"))));
                put(
                    &mut f,
                    "parentSyncId",
                    r.get::<Option<String>, _>("Parent").map(Value::from),
                );
                put(&mut f, "position", Some(json!(r.get::<i64, _>("Position"))));
                put(
                    &mut f,
                    "updatedAtUtc",
                    r.get::<Option<String>, _>("UpdatedAtUtc").map(Value::from),
                );
            })
        }
        RecordType::Note => {
            let row = sqlx::query(
                "SELECT n.Title, n.Body, f.SyncId AS Folder, n.Pinned, n.Position, n.Kind,
                        n.CreatedAt, n.UpdatedAt, n.UpdatedAtUtc
                 FROM notes n LEFT JOIN folders f ON f.id = n.FolderId WHERE n.SyncId = ?",
            )
            .bind(name)
            .fetch_optional(&mut *conn)
            .await?;
            row.map(|r| {
                put(&mut f, "title", Some(json!(r.get::<String, _>("Title"))));
                put(&mut f, "body", Some(json!(r.get::<String, _>("Body"))));
                put(
                    &mut f,
                    "folderSyncId",
                    r.get::<Option<String>, _>("Folder").map(Value::from),
                );
                put(&mut f, "pinned", Some(json!(r.get::<i64, _>("Pinned"))));
                put(&mut f, "position", Some(json!(r.get::<i64, _>("Position"))));
                put(&mut f, "kind", Some(json!(r.get::<String, _>("Kind"))));
                put(
                    &mut f,
                    "createdAt",
                    Some(json!(r.get::<String, _>("CreatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAt",
                    Some(json!(r.get::<String, _>("UpdatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAtUtc",
                    r.get::<Option<String>, _>("UpdatedAtUtc").map(Value::from),
                );
            })
        }
        RecordType::Task => {
            let row = sqlx::query(
                "SELECT t.Title, t.Notes, t.Done, t.CompletedAt, t.DueDate, t.DueTime, t.Repeat,
                        t.Weekdays, t.MonthDay, n.SyncId AS Note, t.CreatedAt, t.UpdatedAt, t.UpdatedAtUtc
                 FROM tasks t LEFT JOIN notes n ON n.id = t.NoteId WHERE t.SyncId = ?",
            )
            .bind(name)
            .fetch_optional(&mut *conn)
            .await?;
            row.map(|r| {
                put(&mut f, "title", Some(json!(r.get::<String, _>("Title"))));
                put(
                    &mut f,
                    "notes",
                    r.get::<Option<String>, _>("Notes").map(Value::from),
                );
                put(&mut f, "done", Some(json!(r.get::<i64, _>("Done"))));
                put(
                    &mut f,
                    "completedAt",
                    r.get::<Option<String>, _>("CompletedAt").map(Value::from),
                );
                put(
                    &mut f,
                    "dueDate",
                    r.get::<Option<String>, _>("DueDate").map(Value::from),
                );
                put(
                    &mut f,
                    "dueTime",
                    r.get::<Option<String>, _>("DueTime").map(Value::from),
                );
                put(
                    &mut f,
                    "repeatRule",
                    Some(json!(r.get::<String, _>("Repeat"))),
                );
                put(
                    &mut f,
                    "weekdays",
                    Some(json!(r.get::<String, _>("Weekdays"))),
                );
                put(
                    &mut f,
                    "monthDay",
                    r.get::<Option<i64>, _>("MonthDay").map(Value::from),
                );
                put(
                    &mut f,
                    "noteSyncId",
                    r.get::<Option<String>, _>("Note").map(Value::from),
                );
                put(
                    &mut f,
                    "createdAt",
                    Some(json!(r.get::<String, _>("CreatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAt",
                    Some(json!(r.get::<String, _>("UpdatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAtUtc",
                    r.get::<Option<String>, _>("UpdatedAtUtc").map(Value::from),
                );
            })
        }
        RecordType::TaskReminder => {
            let row = sqlx::query(
                "SELECT t.SyncId AS Task, r.OffsetMinutes, r.At, r.State, r.SnoozedUntil, r.FiredFor,
                        r.CreatedAt, r.UpdatedAtUtc
                 FROM task_reminders r JOIN tasks t ON t.id = r.TaskId WHERE r.SyncId = ?",
            )
            .bind(name)
            .fetch_optional(&mut *conn)
            .await?;
            row.map(|r| {
                put(
                    &mut f,
                    "taskSyncId",
                    r.get::<Option<String>, _>("Task").map(Value::from),
                );
                put(
                    &mut f,
                    "offsetMinutes",
                    r.get::<Option<i64>, _>("OffsetMinutes").map(Value::from),
                );
                put(
                    &mut f,
                    "at",
                    r.get::<Option<String>, _>("At").map(Value::from),
                );
                put(&mut f, "state", Some(json!(r.get::<String, _>("State"))));
                put(
                    &mut f,
                    "snoozedUntil",
                    r.get::<Option<String>, _>("SnoozedUntil").map(Value::from),
                );
                put(
                    &mut f,
                    "firedFor",
                    r.get::<Option<String>, _>("FiredFor").map(Value::from),
                );
                put(
                    &mut f,
                    "createdAt",
                    Some(json!(r.get::<String, _>("CreatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAtUtc",
                    r.get::<Option<String>, _>("UpdatedAtUtc").map(Value::from),
                );
            })
        }
        RecordType::Handover => {
            let row = sqlx::query(
                "SELECT Date, Body, DismissedAt, CreatedAt, UpdatedAt, UpdatedAtUtc FROM handovers WHERE Date = ?",
            )
            .bind(name)
            .fetch_optional(&mut *conn)
            .await?;
            row.map(|r| {
                put(&mut f, "date", Some(json!(r.get::<String, _>("Date"))));
                put(&mut f, "body", Some(json!(r.get::<String, _>("Body"))));
                put(
                    &mut f,
                    "dismissedAt",
                    r.get::<Option<String>, _>("DismissedAt").map(Value::from),
                );
                put(
                    &mut f,
                    "createdAt",
                    Some(json!(r.get::<String, _>("CreatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAt",
                    Some(json!(r.get::<String, _>("UpdatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAtUtc",
                    r.get::<Option<String>, _>("UpdatedAtUtc").map(Value::from),
                );
            })
        }
        RecordType::Scratchpad => {
            let row = sqlx::query(
                "SELECT Body, Kind, UpdatedAt, UpdatedAtUtc FROM scratchpad WHERE id = 1 AND ? = 'singleton'",
            )
            .bind(name)
            .fetch_optional(&mut *conn)
            .await?;
            row.map(|r| {
                put(&mut f, "body", Some(json!(r.get::<String, _>("Body"))));
                put(&mut f, "kind", Some(json!(r.get::<String, _>("Kind"))));
                put(
                    &mut f,
                    "updatedAt",
                    Some(json!(r.get::<String, _>("UpdatedAt"))),
                );
                put(
                    &mut f,
                    "updatedAtUtc",
                    r.get::<Option<String>, _>("UpdatedAtUtc").map(Value::from),
                );
            })
        }
        RecordType::Settings => match local_updated_at(reference, conn).await? {
            None => None,
            Some(stamp) => {
                let theme: Option<String> =
                    sqlx::query_scalar("SELECT Value FROM app_settings WHERE Key = ?")
                        .bind(crate::app_settings::THEME_KEY)
                        .fetch_optional(&mut *conn)
                        .await?;
                let target: Option<String> =
                    sqlx::query_scalar("SELECT Value FROM app_settings WHERE Key = ?")
                        .bind(crate::app_settings::DAILY_TARGET_KEY)
                        .fetch_optional(&mut *conn)
                        .await?;
                let theme = theme.unwrap_or_else(|| crate::app_settings::DEFAULT_THEME.into());
                let target = target
                    .and_then(|t| t.parse::<f64>().ok())
                    .unwrap_or(crate::app_settings::DEFAULT_DAILY_TARGET);
                put(&mut f, "theme", Some(json!(theme)));
                put(&mut f, "dailyTarget", Some(json!(target)));
                put(&mut f, "updatedAtUtc", Some(json!(stamp)));
                Some(())
            }
        },
    };
    Ok(found.map(|()| SyncRecord {
        record_type: reference.record_type,
        name: reference.name.clone(),
        fields: f,
    }))
}

fn required<'a>(record: &'a SyncRecord, key: &str) -> Result<&'a str, ApplyError> {
    record.str(key).ok_or_else(|| {
        ApplyError::Invalid(format!("{} is missing {key}", record.record_type.as_str()))
    })
}

fn required_int(record: &SyncRecord, key: &str) -> Result<i64, ApplyError> {
    record.int(key).ok_or_else(|| {
        ApplyError::Invalid(format!("{} is missing {key}", record.record_type.as_str()))
    })
}

/// The local id of the row with `sync_id` in `table`; `MissingParent` when it isn't here yet.
async fn parent_id(
    table: &str,
    sync_id: Option<&str>,
    conn: &mut SqliteConnection,
) -> Result<Option<i64>, ApplyError> {
    let Some(sync_id) = sync_id else {
        return Ok(None);
    };
    let id: Option<i64> = sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
        "SELECT id FROM {table} WHERE SyncId = ?"
    )))
    .bind(sync_id)
    .fetch_optional(&mut *conn)
    .await?;
    id.map(Some).ok_or(ApplyError::MissingParent)
}

/// Writes an inbound record over the local row (or inserts it). The caller has checked it
/// is newer and holds the `applying_remote` flag, so the triggers stay quiet.
pub async fn apply(
    record: &SyncRecord,
    conn: &mut SqliteConnection,
) -> Result<Changed, ApplyError> {
    let name = record.name.as_str();
    let utc = required(record, "updatedAtUtc")?;
    match record.record_type {
        RecordType::Folder => {
            let parent = parent_id("folders", record.str("parentSyncId"), conn).await?;
            sqlx::query(
                "INSERT INTO folders (ParentId, Name, Position, SyncId, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?)
                 ON CONFLICT (SyncId) DO UPDATE SET ParentId = excluded.ParentId, Name = excluded.Name,
                     Position = excluded.Position, UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(parent)
            .bind(required(record, "name")?)
            .bind(required_int(record, "position")?)
            .bind(name)
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            Ok(Changed::Folder)
        }
        RecordType::Note => {
            let folder = parent_id("folders", record.str("folderSyncId"), conn).await?;
            sqlx::query(
                "INSERT INTO notes (FolderId, Title, Body, Pinned, Position, Kind, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                 ON CONFLICT (SyncId) DO UPDATE SET FolderId = excluded.FolderId, Title = excluded.Title,
                     Body = excluded.Body, Pinned = excluded.Pinned, Position = excluded.Position,
                     Kind = excluded.Kind, CreatedAt = excluded.CreatedAt, UpdatedAt = excluded.UpdatedAt,
                     UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(folder)
            .bind(required(record, "title")?)
            .bind(required(record, "body")?)
            .bind(required_int(record, "pinned")?)
            .bind(required_int(record, "position")?)
            .bind(required(record, "kind")?)
            .bind(required(record, "createdAt")?)
            .bind(required(record, "updatedAt")?)
            .bind(name)
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            let id: i64 = sqlx::query_scalar("SELECT id FROM notes WHERE SyncId = ?")
                .bind(name)
                .fetch_one(&mut *conn)
                .await?;
            crate::commands::notes::index_note(id, conn).await?;
            Ok(Changed::Note(id))
        }
        RecordType::Task => {
            let note = parent_id("notes", record.str("noteSyncId"), conn).await?;
            sqlx::query(
                "INSERT INTO tasks (Title, Notes, Done, CompletedAt, DueDate, DueTime, Repeat, Weekdays,
                     MonthDay, NoteId, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                 ON CONFLICT (SyncId) DO UPDATE SET Title = excluded.Title, Notes = excluded.Notes,
                     Done = excluded.Done, CompletedAt = excluded.CompletedAt, DueDate = excluded.DueDate,
                     DueTime = excluded.DueTime, Repeat = excluded.Repeat, Weekdays = excluded.Weekdays,
                     MonthDay = excluded.MonthDay, NoteId = excluded.NoteId, CreatedAt = excluded.CreatedAt,
                     UpdatedAt = excluded.UpdatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(required(record, "title")?)
            .bind(record.str("notes"))
            .bind(required_int(record, "done")?)
            .bind(record.str("completedAt"))
            .bind(record.str("dueDate"))
            .bind(record.str("dueTime"))
            .bind(required(record, "repeatRule")?)
            .bind(required(record, "weekdays")?)
            .bind(record.int("monthDay"))
            .bind(note)
            .bind(required(record, "createdAt")?)
            .bind(required(record, "updatedAt")?)
            .bind(name)
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            Ok(Changed::Task)
        }
        RecordType::TaskReminder => {
            let task = parent_id("tasks", Some(required(record, "taskSyncId")?), conn).await?;
            sqlx::query(
                "INSERT INTO task_reminders (TaskId, OffsetMinutes, At, State, SnoozedUntil, FiredFor, CreatedAt, SyncId, UpdatedAtUtc)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                 ON CONFLICT (SyncId) DO UPDATE SET TaskId = excluded.TaskId, OffsetMinutes = excluded.OffsetMinutes,
                     At = excluded.At, State = excluded.State, SnoozedUntil = excluded.SnoozedUntil,
                     FiredFor = excluded.FiredFor, CreatedAt = excluded.CreatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(task)
            .bind(record.int("offsetMinutes"))
            .bind(record.str("at"))
            .bind(required(record, "state")?)
            .bind(record.str("snoozedUntil"))
            .bind(record.str("firedFor"))
            .bind(required(record, "createdAt")?)
            .bind(name)
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            Ok(Changed::Task)
        }
        RecordType::Handover => {
            sqlx::query(
                "INSERT INTO handovers (Date, Body, DismissedAt, CreatedAt, UpdatedAt, UpdatedAtUtc)
                 VALUES (?, ?, ?, ?, ?, ?)
                 ON CONFLICT (Date) DO UPDATE SET Body = excluded.Body, DismissedAt = excluded.DismissedAt,
                     CreatedAt = excluded.CreatedAt, UpdatedAt = excluded.UpdatedAt,
                     UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(name)
            .bind(required(record, "body")?)
            .bind(record.str("dismissedAt"))
            .bind(required(record, "createdAt")?)
            .bind(required(record, "updatedAt")?)
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            Ok(Changed::Handover)
        }
        RecordType::Scratchpad => {
            if name != SINGLETON {
                return Err(ApplyError::Invalid(format!(
                    "Unknown scratchpad record {name}"
                )));
            }
            sqlx::query(
                "INSERT INTO scratchpad (id, Body, Kind, UpdatedAt, UpdatedAtUtc) VALUES (1, ?, ?, ?, ?)
                 ON CONFLICT (id) DO UPDATE SET Body = excluded.Body, Kind = excluded.Kind,
                     UpdatedAt = excluded.UpdatedAt, UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(required(record, "body")?)
            .bind(required(record, "kind")?)
            .bind(required(record, "updatedAt")?)
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            Ok(Changed::Scratchpad)
        }
        RecordType::Settings => {
            let theme = required(record, "theme")?;
            let target = record.float("dailyTarget").ok_or_else(|| {
                ApplyError::Invalid("BadgerSettings is missing dailyTarget".into())
            })?;
            if !crate::app_settings::THEMES.contains(&theme)
                || !crate::app_settings::is_valid_daily_target(target)
            {
                return Err(ApplyError::Invalid(format!(
                    "Invalid settings: {theme}, {target}"
                )));
            }
            for (key, value) in [
                (crate::app_settings::THEME_KEY, theme.to_string()),
                (crate::app_settings::DAILY_TARGET_KEY, target.to_string()),
            ] {
                sqlx::query(
                    "INSERT INTO app_settings (Key, Value) VALUES (?, ?)
                     ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value",
                )
                .bind(key)
                .bind(value)
                .execute(&mut *conn)
                .await?;
            }
            sqlx::query(
                "INSERT INTO sync_meta (Key, Value) VALUES ('settings_updated_at_utc', ?)
                 ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value",
            )
            .bind(utc)
            .execute(&mut *conn)
            .await?;
            Ok(Changed::Settings)
        }
    }
}

/// Deletes the local row for a record deleted elsewhere. Children follow the schema's
/// cascades (reminders) and SET NULLs (unlinked tasks, reparented notes and folders).
pub async fn delete(
    reference: &RecordRef,
    conn: &mut SqliteConnection,
) -> Result<Option<Changed>, sqlx::Error> {
    let name = reference.name.as_str();
    let changed = match reference.record_type {
        RecordType::Folder => Changed::Folder,
        RecordType::Note => {
            let id: Option<i64> = sqlx::query_scalar("SELECT id FROM notes WHERE SyncId = ?")
                .bind(name)
                .fetch_optional(&mut *conn)
                .await?;
            let Some(id) = id else { return Ok(None) };
            sqlx::query("DELETE FROM notes_fts WHERE rowid = ?")
                .bind(id)
                .execute(&mut *conn)
                .await?;
            Changed::Note(id)
        }
        RecordType::Task | RecordType::TaskReminder => Changed::Task,
        RecordType::Handover => Changed::Handover,
        RecordType::Scratchpad => Changed::Scratchpad,
        // Settings always exist; a deleted record leaves them as they are.
        RecordType::Settings => return Ok(None),
    };
    let sql = match reference.record_type {
        RecordType::Handover => "DELETE FROM handovers WHERE Date = ?".to_string(),
        RecordType::Scratchpad => "DELETE FROM scratchpad WHERE id = 1 AND ? = 'singleton'".into(),
        t => format!("DELETE FROM {} WHERE SyncId = ?", table(t)),
    };
    let result = sqlx::query(sqlx::AssertSqlSafe(sql))
        .bind(name)
        .execute(&mut *conn)
        .await?;
    Ok((result.rows_affected() > 0).then_some(changed))
}
