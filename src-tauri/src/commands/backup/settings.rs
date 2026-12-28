//! Backup folder, retention and encryption settings.

use crate::AppError;
use serde::Serialize;
use sqlx::{Pool, Sqlite};
use std::path::Path;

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
