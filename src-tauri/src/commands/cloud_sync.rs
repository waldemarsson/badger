//! Settings › Preferences › iCloud Sync. The engine and runner live in `crate::cloud_sync`.
use crate::cloud_sync::runner::{self, CloudSync, CloudSyncStatus};
use crate::cloud_sync::swift::SwiftTransport;
use crate::AppError;
use sqlx::{Pool, Sqlite};
use tauri::{AppHandle, State};

#[tauri::command]
pub async fn get_cloud_sync_status(
    pool: State<'_, Pool<Sqlite>>,
    sync: State<'_, CloudSync>,
) -> Result<CloudSyncStatus, AppError> {
    Ok(runner::status(pool.inner(), runner::is_syncing(&sync)).await?)
}

/// Turning it on fails with the reason (no iCloud account, unsigned build) as the error.
#[tauri::command]
pub async fn set_cloud_sync_enabled(
    enabled: bool,
    pool: State<'_, Pool<Sqlite>>,
    sync: State<'_, CloudSync>,
) -> Result<CloudSyncStatus, AppError> {
    runner::set_enabled(enabled, &SwiftTransport, pool.inner()).await?;
    if enabled {
        sync.nudge();
    }
    Ok(runner::status(pool.inner(), runner::is_syncing(&sync)).await?)
}

/// Runs a pass now and returns the status after it.
#[tauri::command]
pub async fn sync_cloud_now(
    app: AppHandle,
    pool: State<'_, Pool<Sqlite>>,
    sync: State<'_, CloudSync>,
) -> Result<CloudSyncStatus, AppError> {
    if !runner::is_enabled(pool.inner()).await? {
        return Err(AppError::Custom("Turn on iCloud Sync first".to_string()));
    }
    runner::pass(&app, pool.inner(), &sync, &runner::holdback(&sync)).await;
    Ok(runner::status(pool.inner(), false).await?)
}
