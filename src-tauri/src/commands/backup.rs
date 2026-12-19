/// Backup and restore commands for exporting/importing all app data as (gzipped) JSON.
use crate::AppError;
use flate2::{read::MultiGzDecoder, write::GzEncoder, Compression};
use serde::{Deserialize, Serialize};
use sqlx::{Pool, Sqlite};
use std::io::{Read, Write};
use std::path::Path;
use tauri::State;

/// A customer record as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow)]
pub struct BackupCustomer {
    pub id: i64,
    pub name: String,
    pub use_as_default: bool,
}

/// A project record as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow)]
pub struct BackupProject {
    pub id: i64,
    pub customer_id: i64,
    pub name: String,
    pub use_as_default: bool,
}

/// An issue record as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow)]
pub struct BackupIssue {
    pub id: i64,
    pub project_id: i64,
    pub title: String,
}

/// A time entry record as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow)]
pub struct BackupTimeEntry {
    pub id: i64,
    pub issue_id: i64,
    pub date: String,
    pub hours: f64,
    pub notes: Option<String>,
}

/// A task as stored in a backup file (`weekdays` as stored, e.g. `"1,4"`).
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupTask {
    pub id: i64,
    pub title: String,
    pub notes: Option<String>,
    pub done: bool,
    pub completed_at: Option<String>,
    pub due_date: Option<String>,
    pub due_time: Option<String>,
    pub repeat: String,
    pub weekdays: String,
    pub month_day: Option<i64>,
    pub issue_id: Option<i64>,
    pub note_id: Option<i64>,
    pub created_at: String,
    pub updated_at: String,
    /// CloudKit record name; missing in backups from before iCloud Sync (restore assigns one).
    #[serde(default)]
    pub sync_id: Option<String>,
    /// Last change for iCloud Sync (RFC 3339 UTC); missing before iCloud Sync.
    #[serde(default)]
    pub updated_at_utc: Option<String>,
}

/// A task reminder as stored in a backup file, with its Badger-only state.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupTaskReminder {
    pub id: i64,
    pub task_id: i64,
    pub offset_minutes: Option<i64>,
    pub at: Option<String>,
    pub state: String,
    pub snoozed_until: Option<String>,
    pub fired_for: Option<String>,
    pub created_at: String,
    /// CloudKit record name; missing in backups from before iCloud Sync (restore assigns one).
    #[serde(default)]
    pub sync_id: Option<String>,
    /// Last change for iCloud Sync (RFC 3339 UTC); missing before iCloud Sync.
    #[serde(default)]
    pub updated_at_utc: Option<String>,
}

/// A trip record as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow)]
pub struct BackupTravel {
    pub id: i64,
    pub date: String,
    pub from_place: String,
    pub to_place: String,
    pub km: Option<f64>,
    pub amount: Option<f64>,
}

/// A note folder as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupFolder {
    pub id: i64,
    pub parent_id: Option<i64>,
    pub name: String,
    pub position: i64,
    /// CloudKit record name; missing in backups from before iCloud Sync (restore assigns one).
    #[serde(default)]
    pub sync_id: Option<String>,
    /// Last change for iCloud Sync (RFC 3339 UTC); missing before iCloud Sync.
    #[serde(default)]
    pub updated_at_utc: Option<String>,
}

/// A note as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupNote {
    pub id: i64,
    pub folder_id: Option<i64>,
    pub title: String,
    pub body: String,
    pub pinned: bool,
    pub created_at: String,
    pub updated_at: String,
    /// Manual order within the folder. Missing in backups from before manual sorting:
    /// restore then backfills the old order (pinned, then most recently updated).
    #[serde(default)]
    pub position: Option<i64>,
    /// `markdown` or `json`. Missing in backups from before JSON notes (markdown);
    /// restore reads any unknown value as markdown.
    #[serde(default = "crate::commands::notes::default_kind")]
    pub kind: String,
    /// CloudKit record name; missing in backups from before iCloud Sync (restore assigns one).
    #[serde(default)]
    pub sync_id: Option<String>,
    /// Last change for iCloud Sync (RFC 3339 UTC); missing before iCloud Sync.
    #[serde(default)]
    pub updated_at_utc: Option<String>,
}

/// The scratchpad as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupScratchpad {
    pub body: String,
    pub updated_at: String,
    /// Like [`BackupNote::kind`].
    #[serde(default = "crate::commands::notes::default_kind")]
    pub kind: String,
}

/// A handover as stored in a backup file (`date` is its local YYYY-MM-DD primary key).
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupHandover {
    pub date: String,
    pub body: String,
    pub dismissed_at: Option<String>,
    pub created_at: String,
    pub updated_at: String,
    /// Last change for iCloud Sync (RFC 3339 UTC); missing before iCloud Sync.
    #[serde(default)]
    pub updated_at_utc: Option<String>,
}

/// A playground script as stored in a backup file.
#[derive(Debug, Serialize, Deserialize, sqlx::FromRow, PartialEq)]
pub struct BackupScript {
    pub id: i64,
    pub title: String,
    pub body: String,
    pub created_at: String,
    pub updated_at: String,
}

/// Shown when a restored handover's date is not a real YYYY-MM-DD date.
const INVALID_HANDOVER_DATE: &str = "Backup is invalid: a handover has an invalid date";

/// Shown when two restored handovers share a date.
const DUPLICATE_HANDOVER_DATE: &str = "Backup is invalid: duplicate handover date";

/// Shown when a restored task links an issue or note that is not in the backup.
const INVALID_TASK_REF: &str = "Backup is invalid: a task refers to a missing issue or note";

/// Shown when a restored task reminder belongs to a task that is not in the backup.
const INVALID_TASK_REMINDER_REF: &str =
    "Backup is invalid: a task reminder refers to a missing task";

/// Shown when a restored folder or note points at a folder that is not in the backup.
const INVALID_FOLDER_REF: &str = "Backup is invalid: a folder or note refers to a missing folder";

/// Shown when restored folders are their own ancestors.
const FOLDER_CYCLE: &str = "Backup is invalid: folders form a cycle";

/// Shown when two restored notes have titles that differ only in case.
const DUPLICATE_NOTE_TITLE: &str = "Backup is invalid: duplicate note title";

/// A backed-up note or pad kind as stored: unknown values (a newer build's kinds, hand
/// edits) restore as markdown. Restore does not enforce the JSON size limit.
fn restored_kind(kind: &str) -> &'static str {
    if kind == crate::commands::notes::KIND_JSON {
        crate::commands::notes::KIND_JSON
    } else {
        crate::commands::notes::KIND_MARKDOWN
    }
}

/// Full database export structure serialised to JSON.
#[derive(Debug, Serialize, Deserialize)]
pub struct BackupData {
    pub customers: Vec<BackupCustomer>,
    pub projects: Vec<BackupProject>,
    pub issues: Vec<BackupIssue>,
    pub time_entries: Vec<BackupTimeEntry>,
    /// Absent (`None`) in backups made before tasks: restore then keeps the current tasks
    /// (absent is not empty) and skips the old todos and reminders.
    #[serde(default)]
    pub tasks: Option<Vec<BackupTask>>,
    /// Restored only together with `tasks`.
    #[serde(default)]
    pub task_reminders: Vec<BackupTaskReminder>,
    /// Before tasks: todos. Never restored (fresh start); only counted for the notice.
    #[serde(default, skip_serializing)]
    pub todos: Vec<serde::de::IgnoredAny>,
    /// Absent in backups made before travel existed.
    #[serde(default)]
    pub travel: Vec<BackupTravel>,
    /// Absent in backups made before notes existed.
    #[serde(default)]
    pub folders: Vec<BackupFolder>,
    /// Absent in backups made before notes existed.
    #[serde(default)]
    pub notes: Vec<BackupNote>,
    /// Before tasks: reminders. Never restored; only counted for the notice.
    #[serde(default, skip_serializing)]
    pub reminders: Vec<serde::de::IgnoredAny>,
    /// None when the pad was never written, and in backups made before the scratchpad
    /// existed (restore then leaves it empty).
    #[serde(default)]
    pub scratchpad: Option<BackupScratchpad>,
    /// Absent in backups made before handovers existed.
    #[serde(default)]
    pub handovers: Vec<BackupHandover>,
    /// Absent in backups made before the playground existed.
    #[serde(default)]
    pub scripts: Vec<BackupScript>,
}

/// Reads all data from the database and serialises it to a JSON string.
pub async fn inner_backup_data(pool: &Pool<Sqlite>) -> Result<String, AppError> {
    let customers = sqlx::query_as::<_, BackupCustomer>(
        "SELECT id, Name as name, UseAsDefault as use_as_default FROM customers ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let projects = sqlx::query_as::<_, BackupProject>(
        "SELECT id, CustomerId as customer_id, Name as name, UseAsDefault as use_as_default FROM projects ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let issues = sqlx::query_as::<_, BackupIssue>(
        "SELECT id, ProjectId as project_id, Title as title FROM issues ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let time_entries = sqlx::query_as::<_, BackupTimeEntry>(
        "SELECT id, IssueId as issue_id, Date as date, Hours as hours, Notes as notes FROM time_entries ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let tasks = sqlx::query_as::<_, BackupTask>(
        "SELECT id, Title as title, Notes as notes, Done as done, CompletedAt as completed_at, DueDate as due_date, DueTime as due_time, Repeat as repeat, Weekdays as weekdays, MonthDay as month_day, IssueId as issue_id, NoteId as note_id, CreatedAt as created_at, UpdatedAt as updated_at, SyncId as sync_id, UpdatedAtUtc as updated_at_utc FROM tasks ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let task_reminders = sqlx::query_as::<_, BackupTaskReminder>(
        "SELECT id, TaskId as task_id, OffsetMinutes as offset_minutes, At as at, State as state, SnoozedUntil as snoozed_until, FiredFor as fired_for, CreatedAt as created_at, SyncId as sync_id, UpdatedAtUtc as updated_at_utc FROM task_reminders ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let travel = sqlx::query_as::<_, BackupTravel>(
        "SELECT id, Date as date, FromPlace as from_place, ToPlace as to_place, Km as km, Amount as amount FROM travel ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let folders = sqlx::query_as::<_, BackupFolder>(
        "SELECT id, ParentId as parent_id, Name as name, Position as position, SyncId as sync_id, UpdatedAtUtc as updated_at_utc FROM folders ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let notes = sqlx::query_as::<_, BackupNote>(
        "SELECT id, FolderId as folder_id, Title as title, Body as body, Pinned as pinned, CreatedAt as created_at, UpdatedAt as updated_at, Position as position, Kind as kind, SyncId as sync_id, UpdatedAtUtc as updated_at_utc FROM notes ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let scratchpad = sqlx::query_as::<_, BackupScratchpad>(
        "SELECT Body as body, UpdatedAt as updated_at, Kind as kind FROM scratchpad WHERE id = 1",
    )
    .fetch_optional(pool)
    .await?;

    let handovers = sqlx::query_as::<_, BackupHandover>(
        "SELECT Date as date, Body as body, DismissedAt as dismissed_at, CreatedAt as created_at, UpdatedAt as updated_at, UpdatedAtUtc as updated_at_utc FROM handovers ORDER BY Date",
    )
    .fetch_all(pool)
    .await?;

    let scripts = sqlx::query_as::<_, BackupScript>(
        "SELECT id, Title as title, Body as body, CreatedAt as created_at, UpdatedAt as updated_at FROM scripts ORDER BY id",
    )
    .fetch_all(pool)
    .await?;

    let backup = BackupData {
        customers,
        projects,
        issues,
        time_entries,
        tasks: Some(tasks),
        task_reminders,
        todos: Vec::new(),
        travel,
        folders,
        notes,
        reminders: Vec::new(),
        scratchpad,
        handovers,
        scripts,
    };
    serde_json::to_string(&backup).map_err(|e| AppError::Custom(e.to_string()))
}

/// What a restore reports back for the frontend's notice.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct RestoreReport {
    /// The backup predates tasks: the current tasks were kept as they are.
    pub kept_tasks: bool,
    /// Todos and reminders in a pre-tasks backup, which are never restored (D14).
    pub skipped_todos: usize,
    pub skipped_reminders: usize,
}

/// Replaces all data with the contents of a JSON backup.
///
/// Deletes everything first (customers cascade via FK; tasks and their reminders, travel,
/// notes, folders, the scratchpad, handovers and scripts are cleared explicitly), then
/// re-inserts the backup in one transaction. A backup from before tasks restores everything
/// else and keeps the current tasks (re-linked to restored issues and notes with the same
/// ids); its old todos and reminders are skipped and counted.
pub async fn inner_restore_data(
    json: &str,
    pool: &Pool<Sqlite>,
) -> Result<RestoreReport, AppError> {
    let mut data: BackupData = serde_json::from_str(json)
        .map_err(|e| AppError::Custom(format!("Invalid backup JSON: {}", e)))?;
    check_note_titles(&data.notes)?;
    check_folder_tree(&data.folders)?;
    suffix_duplicate_folder_names(&mut data.folders);
    check_task_links(&data)?;
    check_handover_dates(&data.handovers)?;
    let report = RestoreReport {
        kept_tasks: data.tasks.is_none(),
        skipped_todos: data.todos.len(),
        skipped_reminders: data.reminders.len(),
    };

    let mut tx = pool.begin().await?;

    // Kept tasks lose their issue and note links to the deletes below (SET NULL); they get
    // them back when the restored data has the same ids.
    let kept_links: Vec<(i64, Option<i64>, Option<i64>)> = if data.tasks.is_none() {
        sqlx::query_as(
            "SELECT id, IssueId, NoteId FROM tasks WHERE IssueId IS NOT NULL OR NoteId IS NOT NULL",
        )
        .fetch_all(&mut *tx)
        .await?
    } else {
        Vec::new()
    };

    // Single delete cascades to projects → issues → time_entries via ON DELETE CASCADE.
    sqlx::query("DELETE FROM customers")
        .execute(&mut *tx)
        .await?;
    if data.tasks.is_some() {
        // Tasks are not reached by the cascade (their links are SET NULL).
        sqlx::query("DELETE FROM task_reminders")
            .execute(&mut *tx)
            .await?;
        sqlx::query("DELETE FROM tasks").execute(&mut *tx).await?;
    }
    sqlx::query("DELETE FROM travel").execute(&mut *tx).await?;
    sqlx::query("DELETE FROM notes").execute(&mut *tx).await?;
    sqlx::query("DELETE FROM folders").execute(&mut *tx).await?;
    sqlx::query("DELETE FROM scratchpad")
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM handovers")
        .execute(&mut *tx)
        .await?;
    sqlx::query("DELETE FROM scripts").execute(&mut *tx).await?;

    for c in &data.customers {
        sqlx::query("INSERT INTO customers (id, Name, UseAsDefault) VALUES (?, ?, ?)")
            .bind(c.id)
            .bind(&c.name)
            .bind(c.use_as_default)
            .execute(&mut *tx)
            .await?;
    }
    for p in &data.projects {
        sqlx::query(
            "INSERT INTO projects (id, CustomerId, Name, UseAsDefault) VALUES (?, ?, ?, ?)",
        )
        .bind(p.id)
        .bind(p.customer_id)
        .bind(&p.name)
        .bind(p.use_as_default)
        .execute(&mut *tx)
        .await?;
    }
    for i in &data.issues {
        sqlx::query("INSERT INTO issues (id, ProjectId, Title) VALUES (?, ?, ?)")
            .bind(i.id)
            .bind(i.project_id)
            .bind(&i.title)
            .execute(&mut *tx)
            .await?;
    }
    for e in &data.time_entries {
        sqlx::query(
            "INSERT INTO time_entries (id, IssueId, Date, Hours, Notes) VALUES (?, ?, ?, ?, ?)",
        )
        .bind(e.id)
        .bind(e.issue_id)
        .bind(&e.date)
        .bind(e.hours)
        .bind(&e.notes)
        .execute(&mut *tx)
        .await?;
    }
    insert_travel(&data.travel, &mut tx).await?;
    insert_folders_and_notes(&data.folders, &data.notes, &mut tx).await?;
    match &data.tasks {
        Some(tasks) => insert_tasks(tasks, &data.task_reminders, &mut tx).await?,
        None => relink_kept_tasks(&kept_links, &mut tx).await?,
    }
    if let Some(pad) = &data.scratchpad {
        sqlx::query("INSERT INTO scratchpad (id, Body, UpdatedAt, Kind) VALUES (1, ?, ?, ?)")
            .bind(&pad.body)
            .bind(&pad.updated_at)
            .bind(restored_kind(&pad.kind))
            .execute(&mut *tx)
            .await?;
    }
    for h in &data.handovers {
        sqlx::query(
            "INSERT INTO handovers (Date, Body, DismissedAt, CreatedAt, UpdatedAt, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(&h.date)
        .bind(&h.body)
        .bind(&h.dismissed_at)
        .bind(&h.created_at)
        .bind(&h.updated_at)
        .bind(&h.updated_at_utc)
        .execute(&mut *tx)
        .await?;
    }
    for s in &data.scripts {
        sqlx::query(
            "INSERT INTO scripts (id, Title, Body, CreatedAt, UpdatedAt) VALUES (?, ?, ?, ?, ?)",
        )
        .bind(s.id)
        .bind(&s.title)
        .bind(&s.body)
        .bind(&s.created_at)
        .bind(&s.updated_at)
        .execute(&mut *tx)
        .await?;
    }
    // The search and link indexes are derived and not in the backup: rebuild them in the
    // same transaction.
    crate::commands::notes::rebuild_index(&mut tx).await?;
    // The deletes above left tombstones for every old row; the restored data is what iCloud
    // should hold, so the next sync pass sends all of it and deletes the rest remotely.
    // Rows without a SyncId (older backups) got a fresh one from the insert triggers.
    sqlx::raw_sql("DELETE FROM sync_tombstones; DELETE FROM sync_pending_inbound;")
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "INSERT INTO sync_meta (Key, Value) VALUES (?, 'true') \
         ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value",
    )
    .bind(crate::db::RESTORE_PENDING_KEY)
    .execute(&mut *tx)
    .await?;

    tx.commit().await.map_err(|e| match &e {
        sqlx::Error::Database(db) if db.is_foreign_key_violation() => {
            AppError::Custom(INVALID_FOLDER_REF.to_string())
        }
        _ => AppError::Database(e),
    })?;
    Ok(report)
}

/// Rejects tasks linking an issue or note, and task reminders of a task, that are not in
/// the backup, before anything is written (foreign keys are deferred during restore, so the
/// commit error would blame folders instead).
fn check_task_links(data: &BackupData) -> Result<(), AppError> {
    use std::collections::HashSet;
    let Some(tasks) = &data.tasks else {
        return Ok(());
    };
    let issues: HashSet<i64> = data.issues.iter().map(|i| i.id).collect();
    let notes: HashSet<i64> = data.notes.iter().map(|n| n.id).collect();
    let dangling = tasks.iter().any(|t| {
        matches!(t.issue_id, Some(id) if !issues.contains(&id))
            || matches!(t.note_id, Some(id) if !notes.contains(&id))
    });
    if dangling {
        return Err(AppError::Custom(INVALID_TASK_REF.to_string()));
    }
    let ids: HashSet<i64> = tasks.iter().map(|t| t.id).collect();
    if data
        .task_reminders
        .iter()
        .any(|r| !ids.contains(&r.task_id))
    {
        return Err(AppError::Custom(INVALID_TASK_REMINDER_REF.to_string()));
    }
    Ok(())
}

/// Rejects handovers whose date is not a real `YYYY-MM-DD` date, or appears twice.
fn check_handover_dates(handovers: &[BackupHandover]) -> Result<(), AppError> {
    let mut seen = std::collections::HashSet::new();
    for h in handovers {
        if !crate::commands::handovers::is_valid_date(&h.date) {
            return Err(AppError::Custom(INVALID_HANDOVER_DATE.to_string()));
        }
        if !seen.insert(h.date.as_str()) {
            return Err(AppError::Custom(DUPLICATE_HANDOVER_DATE.to_string()));
        }
    }
    Ok(())
}

/// Rejects case-insensitive duplicate note titles, folding like the notes commands do
/// (`to_lowercase`, so non-ASCII too); the NOCASE unique index only folds ASCII.
fn check_note_titles(notes: &[BackupNote]) -> Result<(), AppError> {
    let mut seen = std::collections::HashSet::new();
    if notes.iter().all(|n| seen.insert(n.title.to_lowercase())) {
        Ok(())
    } else {
        Err(AppError::Custom(DUPLICATE_NOTE_TITLE.to_string()))
    }
}

/// Rejects folders that are their own ancestor (a self-parent included). A parent that is
/// not in the backup ends the walk; the deferred FK check rejects it at commit.
fn check_folder_tree(folders: &[BackupFolder]) -> Result<(), AppError> {
    let parents: std::collections::HashMap<i64, Option<i64>> =
        folders.iter().map(|f| (f.id, f.parent_id)).collect();
    for f in folders {
        // A walk longer than the folder count must have revisited a folder.
        let mut current = f.parent_id;
        let mut steps = 0;
        while let Some(id) = current {
            steps += 1;
            if id == f.id || steps > parents.len() {
                return Err(AppError::Custom(FOLDER_CYCLE.to_string()));
            }
            current = parents.get(&id).copied().flatten();
        }
    }
    Ok(())
}

/// Makes sibling folder names unique case-insensitively, like the folder commands
/// require: in id order the first folder keeps a name and later duplicates get the
/// first ` 2`, ` 3`, … suffix free among all of their siblings' names.
fn suffix_duplicate_folder_names(folders: &mut [BackupFolder]) {
    use std::collections::{HashMap, HashSet};
    let mut taken: HashMap<Option<i64>, HashSet<String>> = HashMap::new();
    for f in folders.iter() {
        taken
            .entry(f.parent_id)
            .or_default()
            .insert(f.name.to_lowercase());
    }
    let mut order: Vec<usize> = (0..folders.len()).collect();
    order.sort_by_key(|&i| folders[i].id);
    let mut kept: HashMap<Option<i64>, HashSet<String>> = HashMap::new();
    for i in order {
        let f = &mut folders[i];
        let kept = kept.entry(f.parent_id).or_default();
        if kept.insert(f.name.to_lowercase()) {
            continue;
        }
        let taken = taken.entry(f.parent_id).or_default();
        f.name = crate::commands::folders::first_free_name(&f.name, taken);
        taken.insert(f.name.to_lowercase());
        kept.insert(f.name.to_lowercase());
    }
}

/// Inserts folders, then notes. Foreign keys are deferred to commit from here on, so a
/// child folder may come before its parent; earlier tables keep immediate checks, which
/// means a commit-time FK failure can only come from folders or notes.
///
/// Backups from before manual sorting get the old tree order: notes when any lacks a
/// position, folders when all have Position 0 (older builds never wrote another value).
async fn insert_folders_and_notes(
    folders: &[BackupFolder],
    notes: &[BackupNote],
    tx: &mut sqlx::Transaction<'_, Sqlite>,
) -> Result<(), AppError> {
    sqlx::query("PRAGMA defer_foreign_keys = ON")
        .execute(&mut **tx)
        .await?;
    for f in folders {
        sqlx::query(
            "INSERT INTO folders (id, ParentId, Name, Position, SyncId, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(f.id)
        .bind(f.parent_id)
        .bind(&f.name)
        .bind(f.position)
        .bind(&f.sync_id)
        .bind(&f.updated_at_utc)
        .execute(&mut **tx)
        .await?;
    }
    for n in notes {
        sqlx::query(
            "INSERT INTO notes (id, FolderId, Title, Body, Pinned, CreatedAt, UpdatedAt, Position, Kind, SyncId, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(n.id)
        .bind(n.folder_id)
        .bind(&n.title)
        .bind(&n.body)
        .bind(n.pinned)
        .bind(&n.created_at)
        .bind(&n.updated_at)
        .bind(n.position.unwrap_or(0))
        .bind(restored_kind(&n.kind))
        .bind(&n.sync_id)
        .bind(&n.updated_at_utc)
        .execute(&mut **tx)
        .await?;
    }
    if notes.iter().any(|n| n.position.is_none()) {
        crate::db::backfill_note_positions(tx).await?;
    }
    if folders.iter().all(|f| f.position == 0) {
        crate::db::backfill_folder_positions(tx).await?;
    }
    Ok(())
}

/// Inserts tasks, then their reminders. Runs after issues and notes so links resolve.
async fn insert_tasks(
    tasks: &[BackupTask],
    reminders: &[BackupTaskReminder],
    tx: &mut sqlx::Transaction<'_, Sqlite>,
) -> Result<(), AppError> {
    for t in tasks {
        sqlx::query(
            "INSERT INTO tasks (id, Title, Notes, Done, CompletedAt, DueDate, DueTime, Repeat, Weekdays, MonthDay, IssueId, NoteId, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(t.id)
        .bind(&t.title)
        .bind(&t.notes)
        .bind(t.done)
        .bind(&t.completed_at)
        .bind(&t.due_date)
        .bind(&t.due_time)
        .bind(&t.repeat)
        .bind(&t.weekdays)
        .bind(t.month_day)
        .bind(t.issue_id)
        .bind(t.note_id)
        .bind(&t.created_at)
        .bind(&t.updated_at)
        .bind(&t.sync_id)
        .bind(&t.updated_at_utc)
        .execute(&mut **tx)
        .await?;
    }
    for r in reminders {
        sqlx::query(
            "INSERT INTO task_reminders (id, TaskId, OffsetMinutes, At, State, SnoozedUntil, FiredFor, CreatedAt, SyncId, UpdatedAtUtc) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(r.id)
        .bind(r.task_id)
        .bind(r.offset_minutes)
        .bind(&r.at)
        .bind(&r.state)
        .bind(&r.snoozed_until)
        .bind(&r.fired_for)
        .bind(&r.created_at)
        .bind(&r.sync_id)
        .bind(&r.updated_at_utc)
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

/// Gives kept tasks back the issue and note links the restore's deletes cleared, where the
/// restored data has that issue or note.
async fn relink_kept_tasks(
    links: &[(i64, Option<i64>, Option<i64>)],
    tx: &mut sqlx::Transaction<'_, Sqlite>,
) -> Result<(), AppError> {
    for (id, issue_id, note_id) in links {
        sqlx::query(
            "UPDATE tasks SET \
                 IssueId = (SELECT id FROM issues WHERE id = ?), \
                 NoteId = (SELECT id FROM notes WHERE id = ?) \
             WHERE id = ?",
        )
        .bind(issue_id)
        .bind(note_id)
        .bind(id)
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

/// Inserts trips. Travel has no foreign keys, so order does not matter.
async fn insert_travel(
    travel: &[BackupTravel],
    tx: &mut sqlx::Transaction<'_, Sqlite>,
) -> Result<(), AppError> {
    for t in travel {
        sqlx::query(
            "INSERT INTO travel (id, Date, FromPlace, ToPlace, Km, Amount) VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(t.id)
        .bind(&t.date)
        .bind(&t.from_place)
        .bind(&t.to_place)
        .bind(t.km)
        .bind(t.amount)
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

/// Shown when a backup file is neither valid gzip nor UTF-8 text.
const NOT_A_BACKUP: &str = "Backup file is not a valid Badger backup";

const ENCRYPTED_BACKUP: &str = "This backup is encrypted. Enter the secret key to read it.";

/// Leading bytes of every gzip stream.
const GZIP_MAGIC: [u8; 2] = [0x1f, 0x8b];

/// Gzips backup JSON (default compression level) for writing to disk.
pub fn encode_backup(json: &str) -> Result<Vec<u8>, AppError> {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(json.as_bytes())?;
    Ok(encoder.finish()?)
}

/// Returns the backup JSON from file bytes: gunzips when they start with the gzip magic,
/// otherwise reads them as plain UTF-8 JSON (backups from before gzip).
pub fn decode_backup(bytes: Vec<u8>) -> Result<String, AppError> {
    let invalid = || AppError::Custom(NOT_A_BACKUP.to_string());
    if crate::backup_crypto::is_encrypted(&bytes) {
        return Err(AppError::Custom(ENCRYPTED_BACKUP.to_string()));
    }
    if bytes.starts_with(&GZIP_MAGIC) {
        let mut json = String::new();
        MultiGzDecoder::new(bytes.as_slice())
            .read_to_string(&mut json)
            .map_err(|_| invalid())?;
        Ok(json)
    } else {
        String::from_utf8(bytes).map_err(|_| invalid())
    }
}

/// Writes backup JSON to `path` as a gzip file.
pub fn inner_write_backup_file(json: &str, path: &Path) -> Result<(), AppError> {
    std::fs::write(path, encode_backup(json)?)?;
    Ok(())
}

/// Reads a backup file and returns its JSON: age-encrypted (needs `secret_key`), gzip, or
/// plain JSON. The key is used for this one decrypt and never stored.
pub fn inner_read_backup_file(path: &Path, secret_key: Option<&str>) -> Result<String, AppError> {
    let bytes = std::fs::read(path)?;
    match secret_key {
        Some(key) if crate::backup_crypto::is_encrypted(&bytes) => {
            decode_backup(crate::backup_crypto::decrypt(key, &bytes)?)
        }
        _ => decode_backup(bytes),
    }
}

/// True when the file at `path` is an age-encrypted backup.
pub fn inner_is_encrypted_backup_file(path: &Path) -> Result<bool, AppError> {
    let mut head = [0u8; 22];
    let mut file = std::fs::File::open(path)?;
    let read = file.read(&mut head)?;
    Ok(crate::backup_crypto::is_encrypted(&head[..read]))
}

/// Serialises all data to JSON and writes it gzipped to the given file path.
#[tauri::command]
pub async fn backup_data_to_file(
    path: String,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<(), AppError> {
    let json = inner_backup_data(&pool).await?;
    inner_write_backup_file(&json, Path::new(&path))
}

/// Reads a backup file (encrypted, gzip or plain JSON) from disk and returns its JSON.
#[tauri::command]
pub async fn read_backup_file(
    path: String,
    secret_key: Option<String>,
) -> Result<String, AppError> {
    inner_read_backup_file(Path::new(&path), secret_key.as_deref())
}

#[tauri::command]
pub async fn is_encrypted_backup_file(path: String) -> Result<bool, AppError> {
    inner_is_encrypted_backup_file(Path::new(&path))
}

/// Replaces all data with the contents of a JSON backup; reports what a pre-tasks backup
/// left out. The semantic index is derived and not in backups: every restored note is
/// re-embedded.
#[tauri::command]
pub async fn restore_data(
    json: String,
    app: tauri::AppHandle,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, crate::semantic::SemanticState>,
    sync: State<'_, crate::cloud_sync::runner::CloudSync>,
) -> Result<RestoreReport, AppError> {
    // No sync pass may run against a half-restored database.
    let pass = sync.pass.lock().await;
    let report = inner_restore_data(&json, &pool).await?;
    drop(pass);
    sync.nudge(); // pushes the restore (Mac-authoritative) to iCloud
    crate::commands::semantic::after_restore(semantic.inner(), pool.inner()).await;
    crate::task_scheduler::tasks_changed(&app, pool.inner()).await;
    Ok(report)
}

/// Reads the startup backup retention setting from the database.
pub async fn inner_get_startup_backup_retention(pool: &Pool<Sqlite>) -> Result<i64, AppError> {
    crate::app_settings::get_startup_backup_retention(pool).await
}

/// Writes the startup backup retention setting to the database.
pub async fn inner_set_startup_backup_retention(
    value: i64,
    pool: &Pool<Sqlite>,
) -> Result<i64, AppError> {
    crate::app_settings::set_startup_backup_retention(pool, value).await
}

/// Reads the startup backup retention setting from the database.
#[tauri::command]
pub async fn get_startup_backup_retention(pool: State<'_, Pool<Sqlite>>) -> Result<i64, AppError> {
    inner_get_startup_backup_retention(&pool).await
}

/// Writes the startup backup retention setting to the database.
#[tauri::command]
pub async fn set_startup_backup_retention(
    value: i64,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<i64, AppError> {
    inner_set_startup_backup_retention(value, &pool).await
}

/// Backup folder and encryption settings as shown in Settings.
#[derive(Debug, Serialize, PartialEq)]
pub struct BackupSettings {
    /// The folder backups are written to (the default one when none is configured).
    pub dir: String,
    pub is_default_dir: bool,
    /// The `age1…` key backups are encrypted to; `None` when encryption is off.
    pub public_key: Option<String>,
}

pub async fn inner_get_backup_settings(
    db_path: &Path,
    pool: &Pool<Sqlite>,
) -> Result<BackupSettings, AppError> {
    let custom = crate::app_settings::get_backup_dir(pool).await?;
    Ok(BackupSettings {
        dir: crate::startup_backup::resolve_backup_dir(db_path, pool)
            .await?
            .to_string_lossy()
            .into_owned(),
        is_default_dir: custom.is_none(),
        public_key: crate::app_settings::get_backup_public_key(pool).await?,
    })
}

/// Sets the backup folder after checking it exists and is writable; `None` resets to the
/// default. Existing backups are not moved.
pub async fn inner_set_backup_dir(
    dir: Option<&str>,
    db_path: &Path,
    pool: &Pool<Sqlite>,
) -> Result<BackupSettings, AppError> {
    if let Some(dir) = dir {
        crate::startup_backup::check_writable_dir(Path::new(dir))?;
    }
    crate::app_settings::set_backup_dir(pool, dir).await?;
    inner_get_backup_settings(db_path, pool).await
}

/// Turns encryption on for `public_key`. With a generated key, `secret_key` must be the
/// matching secret (proof it was saved); it is checked and then dropped, never stored.
pub async fn inner_enable_backup_encryption(
    public_key: &str,
    secret_key: Option<&str>,
    db_path: &Path,
    pool: &Pool<Sqlite>,
) -> Result<BackupSettings, AppError> {
    let recipient = crate::backup_crypto::parse_public_key(public_key)?;
    if let Some(secret) = secret_key {
        crate::backup_crypto::verify_key_pair(public_key, secret)?;
    }
    crate::app_settings::set_backup_public_key(pool, Some(&recipient.to_string())).await?;
    inner_get_backup_settings(db_path, pool).await
}

pub async fn inner_disable_backup_encryption(
    db_path: &Path,
    pool: &Pool<Sqlite>,
) -> Result<BackupSettings, AppError> {
    crate::app_settings::set_backup_public_key(pool, None).await?;
    inner_get_backup_settings(db_path, pool).await
}

/// Lists the backups in the current backup folder, newest first.
pub async fn inner_list_startup_backups(
    db_path: &Path,
    pool: &Pool<Sqlite>,
) -> Result<Vec<crate::startup_backup::StoredBackupSummary>, AppError> {
    let dir = crate::startup_backup::resolve_backup_dir(db_path, pool).await?;
    crate::startup_backup::list_backups(&dir)
}

/// Deletes the unencrypted backups in the current backup folder; returns the count.
pub async fn inner_delete_unencrypted_backups(
    db_path: &Path,
    pool: &Pool<Sqlite>,
) -> Result<usize, AppError> {
    let dir = crate::startup_backup::resolve_backup_dir(db_path, pool).await?;
    crate::startup_backup::delete_unencrypted_backups(&dir)
}

/// Lists the backups in the current backup folder.
#[tauri::command]
pub async fn list_startup_backups(
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<Vec<crate::startup_backup::StoredBackupSummary>, AppError> {
    inner_list_startup_backups(&runtime_paths.db_path, &pool).await
}

#[tauri::command]
pub async fn get_backup_settings(
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<BackupSettings, AppError> {
    inner_get_backup_settings(&runtime_paths.db_path, &pool).await
}

#[tauri::command]
pub async fn set_backup_dir(
    dir: Option<String>,
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<BackupSettings, AppError> {
    inner_set_backup_dir(dir.as_deref(), &runtime_paths.db_path, &pool).await
}

/// Generates a key pair for the frontend to show once. Nothing is stored.
#[tauri::command]
pub async fn generate_backup_key() -> crate::backup_crypto::GeneratedKey {
    crate::backup_crypto::generate_key()
}

#[tauri::command]
pub async fn enable_backup_encryption(
    public_key: String,
    secret_key: Option<String>,
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<BackupSettings, AppError> {
    inner_enable_backup_encryption(
        &public_key,
        secret_key.as_deref(),
        &runtime_paths.db_path,
        &pool,
    )
    .await
}

#[tauri::command]
pub async fn disable_backup_encryption(
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<BackupSettings, AppError> {
    inner_disable_backup_encryption(&runtime_paths.db_path, &pool).await
}

/// Writes today's backup now with the current settings (even when retention is 0).
#[tauri::command]
pub async fn back_up_now(
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
    state: State<'_, crate::startup_backup::BackupState>,
) -> Result<(), AppError> {
    let today = chrono::Local::now().date_naive();
    crate::startup_backup::run_backup(&runtime_paths.db_path, &pool, &state, today, true).await?;
    Ok(())
}

#[tauri::command]
pub async fn get_backup_status(
    state: State<'_, crate::startup_backup::BackupState>,
) -> Result<crate::startup_backup::BackupStatus, AppError> {
    Ok(state.status())
}

#[tauri::command]
pub async fn delete_unencrypted_backups(
    runtime_paths: State<'_, crate::runtime_paths::RuntimePaths>,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<usize, AppError> {
    inner_delete_unencrypted_backups(&runtime_paths.db_path, &pool).await
}

#[cfg(test)]
mod tests {
    use super::*;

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
        let legacy = r#"{"customers":[],"projects":[],"issues":[],"time_entries":[],"todos":[],"travel":[]}"#;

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
        sqlx::query(
            "INSERT INTO scratchpad (id, Body, UpdatedAt, Kind) VALUES (1, '[]', 'x', 'json')",
        )
        .execute(&pool)
        .await
        .unwrap();
        let json = inner_backup_data(&pool).await.unwrap();
        let original: BackupData = serde_json::from_str(&json).unwrap();
        let kinds: Vec<&str> = original.notes.iter().map(|n| n.kind.as_str()).collect();
        assert_eq!(kinds, ["markdown", "json", "json"]);
        assert_eq!(original.scratchpad.as_ref().unwrap().kind, "json");

        sqlx::raw_sql(
            "UPDATE notes SET Kind = 'markdown'; UPDATE scratchpad SET Kind = 'markdown';",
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

    #[test]
    fn encode_backup_writes_gzip_that_decodes_to_the_json() {
        let json = r#"{"customers":[],"notes":[{"title":"Å ö 🦡"}]}"#;

        let bytes = encode_backup(json).unwrap();
        assert_eq!(&bytes[..2], &[0x1f, 0x8b], "gzip magic");

        let mut plain = String::new();
        std::io::Read::read_to_string(
            &mut flate2::read::GzDecoder::new(bytes.as_slice()),
            &mut plain,
        )
        .unwrap();
        assert_eq!(plain, json);
        assert_eq!(decode_backup(bytes).unwrap(), json);
    }

    #[test]
    fn decode_backup_passes_plain_json_through() {
        let json = r#"{"customers":[]}"#;
        assert_eq!(decode_backup(json.as_bytes().to_vec()).unwrap(), json);
    }

    #[test]
    fn decode_backup_reads_every_gzip_member() {
        let mut bytes = encode_backup(r#"{"customers":"#).unwrap();
        bytes.extend(encode_backup("[]}").unwrap());
        assert_eq!(decode_backup(bytes).unwrap(), r#"{"customers":[]}"#);
    }

    #[test]
    fn decode_backup_rejects_corrupt_gzip() {
        let mut bytes = encode_backup(r#"{"customers":[]}"#).unwrap();
        bytes.truncate(bytes.len() / 2);
        let err = decode_backup(bytes).unwrap_err();
        assert_eq!(err.to_string(), NOT_A_BACKUP);

        let err = decode_backup(vec![0x1f, 0x8b, 0x00, 0x01, 0x02]).unwrap_err();
        assert_eq!(err.to_string(), NOT_A_BACKUP);
    }

    #[test]
    fn decode_backup_rejects_non_utf8_bytes() {
        let err = decode_backup(vec![0xff, 0xfe, 0x00, 0x80]).unwrap_err();
        assert_eq!(err.to_string(), NOT_A_BACKUP);

        let gz_non_utf8 = {
            let mut encoder =
                flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
            std::io::Write::write_all(&mut encoder, &[0xff, 0xfe, 0x80]).unwrap();
            encoder.finish().unwrap()
        };
        let err = decode_backup(gz_non_utf8).unwrap_err();
        assert_eq!(err.to_string(), NOT_A_BACKUP);
    }

    #[tokio::test]
    async fn test_restore_from_gzip_file_roundtrip() {
        let pool = crate::test_db().await;
        seed_test_data(&pool).await;
        let json = inner_backup_data(&pool).await.unwrap();

        let dir = std::env::temp_dir().join(format!(
            "badger-gz-backup-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let gz_path = dir.join("backup.json.gz");
        inner_write_backup_file(&json, &gz_path).unwrap();
        let json_path = dir.join("legacy.json");
        std::fs::write(&json_path, &json).unwrap();

        assert_eq!(inner_read_backup_file(&gz_path, None).unwrap(), json);
        assert_eq!(inner_read_backup_file(&json_path, None).unwrap(), json);
        assert!(!inner_is_encrypted_backup_file(&gz_path).unwrap());

        let restore = crate::test_db().await;
        inner_restore_data(&inner_read_backup_file(&gz_path, None).unwrap(), &restore)
            .await
            .unwrap();
        let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM customers")
            .fetch_one(&restore)
            .await
            .unwrap();
        assert_eq!(count.0, 1);

        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[tokio::test]
    async fn test_startup_backup_retention_get_set_roundtrip() {
        let pool = crate::test_db().await;

        let default_retention = inner_get_startup_backup_retention(&pool)
            .await
            .expect("reading default retention should succeed");
        assert_eq!(default_retention, 3);

        let saved = inner_set_startup_backup_retention(7, &pool)
            .await
            .expect("setting retention to 7 should succeed");
        assert_eq!(saved, 7);

        let read_back = inner_get_startup_backup_retention(&pool)
            .await
            .expect("reading updated retention should succeed");
        assert_eq!(read_back, 7);

        let saved_zero = inner_set_startup_backup_retention(0, &pool)
            .await
            .expect("setting retention to 0 should succeed");
        assert_eq!(saved_zero, 0);

        let read_zero = inner_get_startup_backup_retention(&pool)
            .await
            .expect("reading retention of 0 should succeed");
        assert_eq!(read_zero, 0);
    }

    fn unique_test_dir(name: &str) -> std::path::PathBuf {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("system clock before unix epoch")
            .as_nanos();
        let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("target")
            .join("test-artifacts")
            .join(format!("{name}-{unique}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[tokio::test]
    async fn test_list_startup_backups_reads_the_configured_folder() {
        let root = unique_test_dir("list-backups");
        let db_path = root.join("badger.db");
        let custom = root.join("custom");
        std::fs::create_dir_all(&custom).unwrap();
        let pool = crate::test_db().await;
        let day = chrono::NaiveDate::from_ymd_opt(2026, 5, 9).unwrap();
        crate::startup_backup::write_daily_backup(&custom, day, b"x", false).unwrap();

        assert!(inner_list_startup_backups(&db_path, &pool)
            .await
            .unwrap()
            .is_empty());
        inner_set_backup_dir(Some(custom.to_str().unwrap()), &db_path, &pool)
            .await
            .unwrap();
        let summaries = inner_list_startup_backups(&db_path, &pool).await.unwrap();
        assert_eq!(summaries.len(), 1);
        assert_eq!(summaries[0].date, "2026-05-09");

        std::fs::remove_dir_all(&root).unwrap();
    }

    #[tokio::test]
    async fn test_backup_dir_setting_validates_and_resets() {
        let root = unique_test_dir("backup-dir-setting");
        let db_path = root.join("badger.db");
        let pool = crate::test_db().await;

        let settings = inner_get_backup_settings(&db_path, &pool).await.unwrap();
        assert!(settings.is_default_dir);
        assert_eq!(settings.dir, root.join("backups").to_string_lossy());
        assert_eq!(settings.public_key, None);

        let missing = root.join("missing");
        let err = inner_set_backup_dir(Some(missing.to_str().unwrap()), &db_path, &pool)
            .await
            .unwrap_err();
        assert!(err.to_string().starts_with("Backup folder not found"));
        assert!(
            inner_get_backup_settings(&db_path, &pool)
                .await
                .unwrap()
                .is_default_dir
        );

        let settings = inner_set_backup_dir(Some(root.to_str().unwrap()), &db_path, &pool)
            .await
            .unwrap();
        assert!(!settings.is_default_dir);
        assert_eq!(settings.dir, root.to_string_lossy());

        let settings = inner_set_backup_dir(None, &db_path, &pool).await.unwrap();
        assert!(settings.is_default_dir);
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[tokio::test]
    async fn test_enable_encryption_requires_matching_secret_and_never_stores_it() {
        let db_path = Path::new("/tmp/unused/badger.db");
        let pool = crate::test_db().await;
        let key = crate::backup_crypto::generate_key();
        let other = crate::backup_crypto::generate_key();

        assert!(inner_enable_backup_encryption(
            &key.public_key,
            Some(&other.secret_key),
            db_path,
            &pool
        )
        .await
        .is_err());
        let truncated = &key.secret_key[..20];
        assert!(
            inner_enable_backup_encryption(&key.public_key, Some(truncated), db_path, &pool)
                .await
                .is_err()
        );
        assert_eq!(
            inner_get_backup_settings(db_path, &pool)
                .await
                .unwrap()
                .public_key,
            None,
            "still off after failed confirmations"
        );

        let settings =
            inner_enable_backup_encryption(&key.public_key, Some(&key.secret_key), db_path, &pool)
                .await
                .unwrap();
        assert_eq!(
            settings.public_key.as_deref(),
            Some(key.public_key.as_str())
        );

        let values: Vec<String> = sqlx::query_scalar("SELECT Value FROM app_settings")
            .fetch_all(&pool)
            .await
            .unwrap();
        assert!(values.iter().all(|v| !v.contains("AGE-SECRET-KEY")));

        let settings = inner_disable_backup_encryption(db_path, &pool)
            .await
            .unwrap();
        assert_eq!(settings.public_key, None);
    }

    #[tokio::test]
    async fn test_enable_encryption_with_own_public_key_and_rejects_invalid() {
        let db_path = Path::new("/tmp/unused/badger.db");
        let pool = crate::test_db().await;
        let key = crate::backup_crypto::generate_key();

        let err = inner_enable_backup_encryption("age1nope", None, db_path, &pool)
            .await
            .unwrap_err();
        assert!(err.to_string().starts_with("Not a valid age public key"));

        let settings =
            inner_enable_backup_encryption(&format!(" {}\n", key.public_key), None, db_path, &pool)
                .await
                .unwrap();
        assert_eq!(
            settings.public_key.as_deref(),
            Some(key.public_key.as_str()),
            "trimmed"
        );
    }

    #[tokio::test]
    async fn test_restore_encrypted_backup_file_with_key() {
        let pool = crate::test_db().await;
        seed_test_data(&pool).await;
        let json = inner_backup_data(&pool).await.unwrap();
        let key = crate::backup_crypto::generate_key();
        let other = crate::backup_crypto::generate_key();
        let dir = unique_test_dir("encrypted-restore");
        let path = dir.join("badger-2026-11-12.json.gz.age");
        let bytes =
            crate::backup_crypto::encrypt(&key.public_key, &encode_backup(&json).unwrap()).unwrap();
        std::fs::write(&path, bytes).unwrap();

        assert!(inner_is_encrypted_backup_file(&path).unwrap());
        let err = inner_read_backup_file(&path, None).unwrap_err();
        assert_eq!(err.to_string(), ENCRYPTED_BACKUP);
        let err = inner_read_backup_file(&path, Some(&other.secret_key)).unwrap_err();
        assert_eq!(err.to_string(), crate::backup_crypto::WRONG_KEY);
        assert_eq!(
            inner_read_backup_file(&path, Some(&key.secret_key)).unwrap(),
            json
        );

        let restore = crate::test_db().await;
        inner_restore_data(
            &inner_read_backup_file(&path, Some(&key.secret_key)).unwrap(),
            &restore,
        )
        .await
        .unwrap();
        let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM customers")
            .fetch_one(&restore)
            .await
            .unwrap();
        assert_eq!(count.0, 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[tokio::test]
    async fn test_delete_unencrypted_backups_in_configured_folder() {
        let root = unique_test_dir("delete-unencrypted");
        let db_path = root.join("badger.db");
        let pool = crate::test_db().await;
        inner_set_backup_dir(Some(root.to_str().unwrap()), &db_path, &pool)
            .await
            .unwrap();
        let day = |d| chrono::NaiveDate::from_ymd_opt(2026, 5, d).unwrap();
        crate::startup_backup::write_daily_backup(&root, day(8), b"plain", false).unwrap();
        crate::startup_backup::write_daily_backup(&root, day(9), b"age", true).unwrap();

        assert_eq!(
            inner_delete_unencrypted_backups(&db_path, &pool)
                .await
                .unwrap(),
            1
        );
        let summaries = inner_list_startup_backups(&db_path, &pool).await.unwrap();
        assert_eq!(summaries.len(), 1);
        assert!(summaries[0].encrypted);
        std::fs::remove_dir_all(&root).unwrap();
    }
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
}
