//! Runs sync passes in the background while iCloud Sync is on. Local writes need no nudge:
//! the SQLite triggers fill `sync_outbox`, and the runner sends when its signature moves
//! (polled every 2 s). Inbound changes arrive on the 60 s tick, on Sync now, and with every
//! send. Sync's own writes reach the UI through the same events the commands emit.
use super::engine::{self, PassOutcome, SyncError};
use super::swift::SwiftTransport;
use super::transport::{CloudSyncTransport, TransportError};
use crate::commands::tasks::UNDO_WINDOW_SECS;
use serde::Serialize;
use sqlx::{Pool, Sqlite};
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};
use tokio::sync::Notify;

/// `app_settings` key; local to this Mac (not a synced setting).
pub const ENABLED_KEY: &str = "cloud_sync_enabled";
pub const STATUS_EVENT: &str = "cloud-sync-status";
const POLL: Duration = Duration::from_secs(2);
const TICK: Duration = Duration::from_secs(60);

/// Managed state shared by the runner and the commands.
#[derive(Default)]
pub struct CloudSync {
    /// Held for a whole pass, and by restore so a pass never sees half a restore.
    pub pass: tokio::sync::Mutex<()>,
    wake: Notify,
    syncing: AtomicBool,
    /// Tasks completed within the Undo window, by `SyncId`: not sent until it closes.
    completed: Mutex<HashMap<String, Instant>>,
}

impl CloudSync {
    pub fn nudge(&self) {
        self.wake.notify_one();
    }

    pub fn hold(&self, sync_id: String) {
        if let Ok(mut held) = self.completed.lock() {
            held.insert(sync_id, Instant::now());
        }
    }

    fn holdback(&self) -> HashSet<String> {
        let window = Duration::from_secs(UNDO_WINDOW_SECS.unsigned_abs());
        match self.completed.lock() {
            Ok(mut held) => {
                held.retain(|_, at| at.elapsed() < window);
                held.keys().cloned().collect()
            }
            Err(_) => HashSet::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct CloudSyncStatus {
    pub enabled: bool,
    pub syncing: bool,
    pub last_sync_at: Option<String>,
    pub error: Option<String>,
    /// `error` is a network failure.
    pub offline: bool,
    /// Local changes not sent yet.
    pub pending: i64,
}

pub async fn is_enabled(pool: &Pool<Sqlite>) -> Result<bool, sqlx::Error> {
    let value: Option<String> = sqlx::query_scalar("SELECT Value FROM app_settings WHERE Key = ?")
        .bind(ENABLED_KEY)
        .fetch_optional(pool)
        .await?;
    Ok(value.as_deref() == Some("true"))
}

pub async fn status(pool: &Pool<Sqlite>, syncing: bool) -> Result<CloudSyncStatus, sqlx::Error> {
    let pending = sqlx::query_scalar(
        "SELECT (SELECT COUNT(*) FROM sync_outbox) + (SELECT COUNT(*) FROM sync_tombstones)",
    )
    .fetch_one(pool)
    .await?;
    Ok(CloudSyncStatus {
        enabled: is_enabled(pool).await?,
        syncing,
        last_sync_at: engine::get_meta(pool, engine::LAST_SYNC_KEY).await?,
        error: engine::get_meta(pool, engine::LAST_ERROR_KEY).await?,
        offline: engine::get_meta(pool, engine::LAST_ERROR_OFFLINE_KEY)
            .await?
            .is_some(),
        pending,
    })
}

/// Turns sync on (only when iCloud is usable: otherwise the reason, for an inline error)
/// or off. Turning it off keeps the sync state, so turning it on again resumes.
pub async fn set_enabled<T: CloudSyncTransport>(
    enabled: bool,
    transport: &T,
    pool: &Pool<Sqlite>,
) -> Result<(), crate::error::AppError> {
    if enabled {
        if let Some(problem) = transport.account_status().await.problem() {
            return Err(crate::error::AppError::Custom(problem.to_string()));
        }
    }
    sqlx::query(
        "INSERT INTO app_settings (Key, Value) VALUES (?, ?)
         ON CONFLICT(Key) DO UPDATE SET Value = excluded.Value",
    )
    .bind(ENABLED_KEY)
    .bind(if enabled { "true" } else { "false" })
    .execute(pool)
    .await?;
    if !enabled {
        engine::delete_meta(pool, engine::LAST_ERROR_KEY).await?;
        engine::delete_meta(pool, engine::LAST_ERROR_OFFLINE_KEY).await?;
    }
    Ok(())
}

/// One pass, recording when it last succeeded and what last went wrong.
pub async fn sync_once<T: CloudSyncTransport>(
    pool: &Pool<Sqlite>,
    transport: &T,
    holdback: &HashSet<String>,
) -> Result<PassOutcome, SyncError> {
    match engine::run_pass(pool, transport, holdback).await {
        Ok(outcome) => {
            let now = chrono::Utc::now()
                .format("%Y-%m-%dT%H:%M:%S%.3fZ")
                .to_string();
            engine::set_meta(pool, engine::LAST_SYNC_KEY, &now).await?;
            engine::delete_meta(pool, engine::LAST_ERROR_OFFLINE_KEY).await?;
            match outcome.problems.as_slice() {
                [] => engine::delete_meta(pool, engine::LAST_ERROR_KEY).await?,
                [first, rest @ ..] => {
                    for problem in &outcome.problems {
                        tracing::warn!("iCloud Sync: {}", problem);
                    }
                    let message = match rest.len() {
                        0 => format!("A change couldn't sync: {first}"),
                        n => format!("{} changes couldn't sync: {first}", n + 1),
                    };
                    engine::set_meta(pool, engine::LAST_ERROR_KEY, &message).await?
                }
            }
            Ok(outcome)
        }
        Err(e) => {
            tracing::warn!("iCloud Sync: pass failed: {}", e);
            engine::set_meta(pool, engine::LAST_ERROR_KEY, &e.to_string()).await?;
            if matches!(e, SyncError::Transport(TransportError::Offline(_))) {
                engine::set_meta(pool, engine::LAST_ERROR_OFFLINE_KEY, "true").await?;
            } else {
                engine::delete_meta(pool, engine::LAST_ERROR_OFFLINE_KEY).await?;
            }
            Err(e)
        }
    }
}

/// Changes waiting to be sent; a pass is due when it moves.
async fn outbox_signature(pool: &Pool<Sqlite>) -> Option<(i64, i64, i64, String)> {
    sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(Rev), 0),
                (SELECT COUNT(*) FROM sync_tombstones),
                (SELECT COALESCE(MAX(DeletedAtUtc), '') FROM sync_tombstones)
         FROM sync_outbox",
    )
    .fetch_one(pool)
    .await
    .ok()
}

pub async fn run(app: AppHandle, pool: Pool<Sqlite>) {
    let sync = app.state::<CloudSync>();
    let mut sent_signature = None;
    let mut last_pass: Option<Instant> = None;
    let mut held_before = 0;
    loop {
        let woken = tokio::select! {
            _ = sync.wake.notified() => true,
            _ = tokio::time::sleep(POLL) => false,
        };
        if !is_enabled(&pool).await.unwrap_or(false) {
            last_pass = None;
            continue;
        }
        let held = sync.holdback();
        let due = woken
            || outbox_signature(&pool).await != sent_signature
            || !matches!(last_pass, Some(at) if at.elapsed() < TICK)
            || held.len() < held_before;
        if !due {
            continue;
        }
        pass(&app, &pool, &sync, &held).await;
        sent_signature = outbox_signature(&pool).await;
        last_pass = Some(Instant::now());
        held_before = held.len();
    }
}

/// Runs a pass now (the runner, Sync now) and refreshes whatever it changed.
pub async fn pass(
    app: &AppHandle,
    pool: &Pool<Sqlite>,
    sync: &CloudSync,
    holdback: &HashSet<String>,
) {
    let _pass = sync.pass.lock().await;
    sync.syncing.store(true, Ordering::SeqCst);
    emit(app, STATUS_EVENT);
    let outcome = sync_once(pool, &SwiftTransport, holdback).await;
    sync.syncing.store(false, Ordering::SeqCst);
    if let Ok(outcome) = outcome {
        refresh(app, pool, &outcome).await;
    }
    emit(app, STATUS_EVENT);
}

pub fn is_syncing(sync: &CloudSync) -> bool {
    sync.syncing.load(Ordering::SeqCst)
}

pub fn holdback(sync: &CloudSync) -> HashSet<String> {
    sync.holdback()
}

async fn refresh(app: &AppHandle, pool: &Pool<Sqlite>, outcome: &PassOutcome) {
    if outcome.tasks {
        // Not tasks_changed: sync's own writes must not look like local edits.
        crate::task_scheduler::tasks_refreshed(app, pool).await;
    }
    if outcome.folders || !outcome.notes.is_empty() || !outcome.deleted_notes.is_empty() {
        if let Some(semantic) = app.try_state::<crate::semantic::SemanticState>() {
            semantic.enqueue(outcome.notes.iter().copied());
            for id in &outcome.deleted_notes {
                semantic.evict(*id);
            }
        }
        emit(app, "notes-changed");
    }
    for (changed, event) in [
        (outcome.handovers, "handovers-changed"),
        (outcome.settings, "settings-changed"),
    ] {
        if changed {
            emit(app, event);
        }
    }
}

fn emit(app: &AppHandle, event: &str) {
    if let Err(e) = app.emit(event, ()) {
        tracing::debug!("iCloud Sync: {} not sent: {}", event, e);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cloud_sync::fake::{FakeServer, FakeTransport};
    use crate::cloud_sync::transport::{AccountStatus, RecordType, SyncRecord, SINGLETON};

    #[tokio::test]
    async fn turning_sync_on_needs_a_usable_icloud_account() {
        let pool = crate::test_db().await;
        let cloud = FakeTransport::new(FakeServer::shared());
        *cloud.status.lock().unwrap() = AccountStatus::MissingEntitlement;
        let refused = set_enabled(true, &cloud, &pool).await.unwrap_err();
        assert!(
            refused.to_string().contains("signed Badger build"),
            "{refused}"
        );
        assert!(!is_enabled(&pool).await.unwrap());

        *cloud.status.lock().unwrap() = AccountStatus::Available;
        set_enabled(true, &cloud, &pool).await.unwrap();
        assert!(is_enabled(&pool).await.unwrap());
        set_enabled(false, &cloud, &pool).await.unwrap();
        assert!(!is_enabled(&pool).await.unwrap());
    }

    #[tokio::test]
    async fn a_pass_records_the_last_sync_and_the_last_error() {
        let pool = crate::test_db().await;
        let cloud = FakeTransport::new(FakeServer::shared());
        *cloud.fail_next.lock().unwrap() = Some(TransportError::Failed(
            "The network connection was lost".into(),
        ));
        assert!(sync_once(&pool, &cloud, &HashSet::new()).await.is_err());
        let failed = status(&pool, false).await.unwrap();
        assert_eq!(
            failed.error.as_deref(),
            Some("The network connection was lost")
        );
        assert_eq!(failed.last_sync_at, None);

        sync_once(&pool, &cloud, &HashSet::new()).await.unwrap();
        let synced = status(&pool, false).await.unwrap();
        assert_eq!(synced.error, None);
        assert!(synced.last_sync_at.is_some_and(|at| at.ends_with('Z')));
    }

    async fn exec(pool: &Pool<Sqlite>, sql: &'static str) {
        sqlx::raw_sql(sql).execute(pool).await.unwrap();
    }

    const TASK: &str = "INSERT INTO tasks (id, Title, CreatedAt, UpdatedAt)
        VALUES (1, 'Call', '2026-12-08T09:00:00.000', '2026-12-08T09:00:00.000')";

    #[tokio::test]
    async fn status_counts_local_edits_and_deletes_until_a_pass_sends_them() {
        let pool = crate::test_db().await;
        let cloud = FakeTransport::new(FakeServer::shared());
        let pending = || async { status(&pool, false).await.unwrap().pending };
        assert_eq!(pending().await, 0);

        exec(&pool, TASK).await;
        assert_eq!(pending().await, 1);
        sync_once(&pool, &cloud, &HashSet::new()).await.unwrap();
        assert_eq!(pending().await, 0);

        exec(&pool, "DELETE FROM tasks WHERE id = 1").await;
        assert_eq!(pending().await, 1);
        sync_once(&pool, &cloud, &HashSet::new()).await.unwrap();
        assert_eq!(pending().await, 0);
    }

    #[tokio::test]
    async fn a_rejected_record_stays_counted_and_is_not_offline() {
        let pool = crate::test_db().await;
        let server = FakeServer::shared();
        // iCloud holds a record of another type under the note's name, so its save is refused.
        server.lock().unwrap().put(SyncRecord {
            record_type: RecordType::Settings,
            name: SINGLETON.into(),
            fields: Default::default(),
        });
        let cloud = FakeTransport::new(server);
        exec(
            &pool,
            "INSERT INTO notes (id, Title, Body, CreatedAt, UpdatedAt, SyncId)
             VALUES (1, 'Plan', '', 'c', 'u', 'singleton')",
        )
        .await;

        sync_once(&pool, &cloud, &HashSet::new()).await.unwrap();
        let after = status(&pool, false).await.unwrap();
        assert_eq!(after.pending, 1);
        assert!(after.last_sync_at.is_some());
        assert!(after.error.is_some_and(|e| e.contains("couldn't sync")));
        assert!(!after.offline);
    }

    #[tokio::test]
    async fn only_a_network_failure_is_offline_and_a_clean_pass_clears_it() {
        let pool = crate::test_db().await;
        let cloud = FakeTransport::new(FakeServer::shared());
        let fail = |error: TransportError| *cloud.fail_next.lock().unwrap() = Some(error);
        sync_once(&pool, &cloud, &HashSet::new()).await.unwrap();
        let synced_at = status(&pool, false).await.unwrap().last_sync_at;

        fail(TransportError::Offline("No network".into()));
        assert!(sync_once(&pool, &cloud, &HashSet::new()).await.is_err());
        let offline = status(&pool, false).await.unwrap();
        assert!(offline.offline);
        assert_eq!(offline.error.as_deref(), Some("No network"));
        assert_eq!(offline.last_sync_at, synced_at);

        fail(TransportError::Failed("Quota exceeded".into()));
        assert!(sync_once(&pool, &cloud, &HashSet::new()).await.is_err());
        let failed = status(&pool, false).await.unwrap();
        assert!(!failed.offline);
        assert_eq!(failed.last_sync_at, synced_at);

        fail(TransportError::Offline("No network".into()));
        assert!(sync_once(&pool, &cloud, &HashSet::new()).await.is_err());
        sync_once(&pool, &cloud, &HashSet::new()).await.unwrap();
        let clean = status(&pool, false).await.unwrap();
        assert_eq!((clean.error, clean.offline), (None, false));

        fail(TransportError::Offline("No network".into()));
        assert!(sync_once(&pool, &cloud, &HashSet::new()).await.is_err());
        set_enabled(false, &cloud, &pool).await.unwrap();
        let off = status(&pool, false).await.unwrap();
        assert_eq!((off.error, off.offline), (None, false));
    }

    #[tokio::test]
    async fn an_error_stored_without_the_offline_marker_is_not_offline() {
        let pool = crate::test_db().await;
        engine::set_meta(&pool, engine::LAST_ERROR_KEY, "Network down")
            .await
            .unwrap();
        assert!(!status(&pool, false).await.unwrap().offline);
    }
}
