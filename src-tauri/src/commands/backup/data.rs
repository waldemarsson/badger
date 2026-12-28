//! The backup file format.

use serde::{Deserialize, Serialize};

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
