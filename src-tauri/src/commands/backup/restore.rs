//! Validating a backup and replacing all data with it.

use super::{
    BackupData, BackupFolder, BackupHandover, BackupNote, BackupTask, BackupTaskReminder,
    BackupTravel,
};
use crate::AppError;
use serde::{Deserialize, Serialize};
use sqlx::{Pool, Sqlite};

/// Shown when a restored handover's date is not a real YYYY-MM-DD date.
const INVALID_HANDOVER_DATE: &str = "Backup is invalid: a handover has an invalid date";

/// Shown when two restored handovers share a date.
const DUPLICATE_HANDOVER_DATE: &str = "Backup is invalid: duplicate handover date";

/// Shown when a restored task links an issue or note that is not in the backup.
pub(super) const INVALID_TASK_REF: &str =
    "Backup is invalid: a task refers to a missing issue or note";

/// Shown when a restored task reminder belongs to a task that is not in the backup.
pub(super) const INVALID_TASK_REMINDER_REF: &str =
    "Backup is invalid: a task reminder refers to a missing task";

/// Shown when a restored folder or note points at a folder that is not in the backup.
pub(super) const INVALID_FOLDER_REF: &str =
    "Backup is invalid: a folder or note refers to a missing folder";

/// Shown when restored folders are their own ancestors.
pub(super) const FOLDER_CYCLE: &str = "Backup is invalid: folders form a cycle";

/// Shown when two restored notes have titles that differ only in case.
pub(super) const DUPLICATE_NOTE_TITLE: &str = "Backup is invalid: duplicate note title";

/// A backed-up note or pad kind as stored: unknown values (a newer build's kinds, hand
/// edits) restore as markdown. Restore does not enforce the JSON size limit.
fn restored_kind(kind: &str) -> &'static str {
    if kind == crate::commands::notes::KIND_JSON {
        crate::commands::notes::KIND_JSON
    } else {
        crate::commands::notes::KIND_MARKDOWN
    }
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
pub(super) fn check_folder_tree(folders: &[BackupFolder]) -> Result<(), AppError> {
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
