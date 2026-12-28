/// Backup and restore commands for exporting/importing all app data as (gzipped) JSON.
use crate::AppError;
use sqlx::{Pool, Sqlite};
use std::path::Path;
use tauri::State;

mod data;
mod file;
mod restore;
mod settings;

pub use data::{
    BackupCustomer, BackupData, BackupFolder, BackupHandover, BackupIssue, BackupNote,
    BackupProject, BackupScratchpad, BackupScript, BackupTask, BackupTaskReminder, BackupTimeEntry,
    BackupTravel,
};
pub use file::{
    decode_backup, encode_backup, inner_is_encrypted_backup_file, inner_read_backup_file,
    inner_write_backup_file,
};
pub use restore::{inner_restore_data, RestoreReport};
pub use settings::{
    inner_delete_unencrypted_backups, inner_disable_backup_encryption,
    inner_enable_backup_encryption, inner_get_backup_settings, inner_get_startup_backup_retention,
    inner_list_startup_backups, inner_set_backup_dir, inner_set_startup_backup_retention,
    BackupSettings,
};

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
mod tests;
