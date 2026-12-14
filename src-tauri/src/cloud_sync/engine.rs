//! One sync pass: fetch everything new, apply it with last-write-wins, then send local
//! changes (`sync_outbox`) and deletes (`sync_tombstones`). Depends only on
//! [`CloudSyncTransport`] and the pool, so every rule is tested with the fake.
use super::records::{self, ApplyError, Changed};
use super::transport::*;
use crate::commands::notes::MAX_TITLE_CHARS;
use crate::db::{APPLYING_REMOTE_KEY, RESTORE_PENDING_KEY};
use sqlx::{Connection, Pool, Sqlite, SqliteConnection};
use std::collections::{HashMap, HashSet};

/// `sync_meta` keys.
pub const STATE_KEY: &str = "ck_state";
pub const INITIAL_DONE_KEY: &str = "initial_sync_done";
pub const LAST_SYNC_KEY: &str = "last_sync_at_utc";
pub const LAST_ERROR_KEY: &str = "last_error";

/// Guards against a transport that keeps saying "more coming".
const MAX_FETCH_ROUNDS: usize = 10_000;
/// Sends per pass: the first, and re-sends of saves that lost a conflict to an older copy.
const MAX_SEND_ROUNDS: usize = 3;

#[derive(Debug, Default, Clone, PartialEq)]
pub struct PassOutcome {
    pub folders: bool,
    /// Notes written by inbound sync (to re-embed).
    pub notes: Vec<i64>,
    /// Notes deleted by inbound sync (to evict from the semantic cache).
    pub deleted_notes: Vec<i64>,
    pub tasks: bool,
    pub handovers: bool,
    pub scratchpad: bool,
    pub settings: bool,
    /// Inbound records applied, and local records sent.
    pub applied: usize,
    pub sent: usize,
    /// Records skipped or rejected, for the log and the status line.
    pub problems: Vec<String>,
}

impl PassOutcome {
    fn record(&mut self, changed: Changed) {
        self.applied += 1;
        match changed {
            Changed::Folder => self.folders = true,
            Changed::Note(id) => self.notes.push(id),
            Changed::Task => self.tasks = true,
            Changed::Handover => self.handovers = true,
            Changed::Scratchpad => self.scratchpad = true,
            Changed::Settings => self.settings = true,
        }
    }
}

#[derive(Debug)]
pub enum SyncError {
    Transport(TransportError),
    Db(sqlx::Error),
}

impl std::fmt::Display for SyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SyncError::Transport(e) => write!(f, "{e}"),
            SyncError::Db(e) => write!(f, "Database error: {e}"),
        }
    }
}

impl From<TransportError> for SyncError {
    fn from(e: TransportError) -> Self {
        SyncError::Transport(e)
    }
}

impl From<sqlx::Error> for SyncError {
    fn from(e: sqlx::Error) -> Self {
        SyncError::Db(e)
    }
}

pub async fn get_meta(
    exec: impl sqlx::SqliteExecutor<'_>,
    key: &str,
) -> Result<Option<String>, sqlx::Error> {
    sqlx::query_scalar("SELECT Value FROM sync_meta WHERE Key = ?")
        .bind(key)
        .fetch_optional(exec)
        .await
}

pub async fn set_meta(
    exec: impl sqlx::SqliteExecutor<'_>,
    key: &str,
    value: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO sync_meta (Key, Value) VALUES (?, ?)
         ON CONFLICT (Key) DO UPDATE SET Value = excluded.Value",
    )
    .bind(key)
    .bind(value)
    .execute(exec)
    .await?;
    Ok(())
}

pub async fn delete_meta(
    exec: impl sqlx::SqliteExecutor<'_>,
    key: &str,
) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM sync_meta WHERE Key = ?")
        .bind(key)
        .execute(exec)
        .await?;
    Ok(())
}

/// Whether `a` is a later instant than `b` (RFC 3339; text order when either doesn't parse).
pub fn is_newer(a: &str, b: &str) -> bool {
    match (
        chrono::DateTime::parse_from_rfc3339(a),
        chrono::DateTime::parse_from_rfc3339(b),
    ) {
        (Ok(a), Ok(b)) => a > b,
        _ => a > b,
    }
}

/// A stamp for a repair the engine makes: now, or just after `latest` when this Mac's clock
/// is behind it. A repair older than the edits it overrides would lose to them on the other
/// device, which would repair again, forever.
pub fn stamp_after(latest: &str) -> String {
    let now = chrono::Utc::now();
    let after = chrono::DateTime::parse_from_rfc3339(latest)
        .map(|t| t.with_timezone(&chrono::Utc) + chrono::Duration::milliseconds(1))
        .unwrap_or(now);
    now.max(after).format("%Y-%m-%dT%H:%M:%S%.3fZ").to_string()
}

/// Runs one pass. `holdback` holds the `SyncId`s of tasks completed within the Undo
/// window: they (and their reminders) wait for the next pass.
///
/// After a restore (`cloud_sync_restore_pending`) the pass is Mac-authoritative: it fetches
/// everything without applying it, sends every local row stamped later than anything it
/// fetched (so other devices take it, even with clocks ahead of this one), and deletes
/// remote records the restored data doesn't have. The flag stays until a pass settles.
pub async fn run_pass<T: CloudSyncTransport>(
    pool: &Pool<Sqlite>,
    transport: &T,
    holdback: &HashSet<String>,
) -> Result<PassOutcome, SyncError> {
    let mut out = PassOutcome::default();
    let restore = get_meta(pool, RESTORE_PENDING_KEY).await?.as_deref() == Some("true");
    if restore {
        prepare_restore(pool).await?;
    } else if get_meta(pool, INITIAL_DONE_KEY).await?.is_none() {
        queue_everything(&mut *pool.acquire().await?).await?;
    }
    let mut state = get_meta(pool, STATE_KEY).await?;
    let mut seen: HashSet<RecordRef> = HashSet::new();
    let mut latest_remote = String::new();

    for _ in 0..MAX_FETCH_ROUNDS {
        let request = SyncRequest {
            state_serialization: state.clone(),
            ..Default::default()
        };
        let response = transport.sync(request).await?;
        let more = response.more_coming;
        for record in &response.fetched {
            if is_newer(record.updated_at_utc(), &latest_remote) {
                latest_remote = record.updated_at_utc().to_string();
            }
        }
        state = absorb(pool, response, state, restore, &mut seen, &mut out).await?;
        if !more {
            break;
        }
    }

    let mut remote_only: Vec<RecordRef> = Vec::new();
    if restore {
        stamp_restored(pool, &stamp_after(&latest_remote)).await?;
        let mut conn = pool.acquire().await?;
        for reference in &seen {
            if reference.record_type != RecordType::Settings
                && records::local_updated_at(reference, &mut conn)
                    .await?
                    .is_none()
            {
                remote_only.push(reference.clone());
            }
        }
    }
    let mut settled = false;
    for _ in 0..MAX_SEND_ROUNDS {
        let outgoing = collect(pool, holdback).await?;
        let mut deletes: Vec<RecordRef> = outgoing.tombstones.keys().cloned().collect();
        deletes.append(&mut remote_only);
        if outgoing.saves.is_empty() && deletes.is_empty() {
            settled = true;
            break;
        }
        out.sent += outgoing.saves.len();
        let request = SyncRequest {
            state_serialization: state.clone(),
            saves: outgoing.saves,
            deletes,
        };
        let response = transport.sync(request).await?;
        let saved = response.saved.clone();
        let failed: HashSet<RecordRef> = response.failed.iter().map(|f| f.record.clone()).collect();
        for f in &response.failed {
            out.problems.push(format!(
                "{} {}: {}",
                f.record.record_type.as_str(),
                f.record.name,
                f.message
            ));
        }
        let lost_conflicts = !response.conflicts.is_empty();
        // Absorbed while the tombstones still exist, so an echo of a record deleted here
        // can't bring it back.
        state = absorb(pool, response, state, restore, &mut seen, &mut out).await?;
        let mut tx = pool.begin().await?;
        for reference in &saved {
            if let Some(rev) = outgoing.revs.get(reference) {
                sqlx::query(
                    "DELETE FROM sync_outbox WHERE RecordType = ? AND SyncId = ? AND Rev = ?",
                )
                .bind(reference.record_type.as_str())
                .bind(&reference.name)
                .bind(rev)
                .execute(&mut *tx)
                .await?;
            }
        }
        for (reference, deleted_at) in &outgoing.tombstones {
            if !failed.contains(reference) {
                sqlx::query(
                    "DELETE FROM sync_tombstones WHERE RecordType = ? AND SyncId = ? AND DeletedAtUtc = ?",
                )
                .bind(reference.record_type.as_str())
                .bind(&reference.name)
                .bind(deleted_at)
                .execute(&mut *tx)
                .await?;
            }
        }
        tx.commit().await?;
        if !lost_conflicts {
            settled = true;
            break;
        }
    }

    if restore && settled && out.problems.is_empty() {
        delete_meta(pool, RESTORE_PENDING_KEY).await?;
    }
    set_meta(pool, INITIAL_DONE_KEY, "1").await?;
    Ok(out)
}

/// Marks every local row as changed (first sync, or after the zone was reset). Untouched
/// singletons stay out: no scratchpad row, or settings never written, means nothing to send.
async fn queue_everything(exec: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    sqlx::raw_sql(
        "INSERT INTO sync_outbox (RecordType, SyncId, Rev)
             SELECT 'BadgerFolder', SyncId, 1 FROM folders WHERE SyncId IS NOT NULL
             UNION ALL SELECT 'BadgerNote', SyncId, 1 FROM notes WHERE SyncId IS NOT NULL
             UNION ALL SELECT 'BadgerTask', SyncId, 1 FROM tasks WHERE SyncId IS NOT NULL
             UNION ALL SELECT 'BadgerTaskReminder', SyncId, 1 FROM task_reminders WHERE SyncId IS NOT NULL
             UNION ALL SELECT 'BadgerHandover', Date, 1 FROM handovers
             UNION ALL SELECT 'BadgerScratchpad', 'singleton', 1 FROM scratchpad WHERE id = 1
             UNION ALL SELECT 'BadgerSettings', 'singleton', 1 FROM sync_meta WHERE Key = 'settings_updated_at_utc'
         ON CONFLICT (RecordType, SyncId) DO NOTHING",
    )
    .execute(exec)
    .await?;
    Ok(())
}

/// A restore's changes must win everywhere: every restored row is queued, and the next
/// fetch starts from scratch (to see everything iCloud holds).
async fn prepare_restore(pool: &Pool<Sqlite>) -> Result<(), sqlx::Error> {
    let mut tx = pool.begin().await?;
    delete_meta(&mut *tx, STATE_KEY).await?;
    queue_everything(&mut tx).await?;
    tx.commit().await
}

/// Stamps every restored row `stamp`: later than anything iCloud holds, so it wins there.
async fn stamp_restored(pool: &Pool<Sqlite>, stamp: &str) -> Result<(), sqlx::Error> {
    let mut tx = pool.begin().await?;
    for table in [
        "folders",
        "notes",
        "tasks",
        "task_reminders",
        "handovers",
        "scratchpad",
    ] {
        sqlx::query(sqlx::AssertSqlSafe(format!(
            "UPDATE {table} SET UpdatedAtUtc = ?"
        )))
        .bind(stamp)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await
}

struct Outgoing {
    saves: Vec<SyncRecord>,
    revs: HashMap<RecordRef, i64>,
    /// Tombstones with their `DeletedAtUtc`, so a delete re-done meanwhile isn't cleared.
    tombstones: HashMap<RecordRef, String>,
}

/// The records to send now: the outbox (minus held-back completions) and the tombstones.
async fn collect(pool: &Pool<Sqlite>, holdback: &HashSet<String>) -> Result<Outgoing, sqlx::Error> {
    let mut conn = pool.acquire().await?;
    let queued: Vec<(String, String, i64)> = sqlx::query_as(
        "SELECT RecordType, SyncId, Rev FROM sync_outbox ORDER BY RecordType, SyncId",
    )
    .fetch_all(&mut *conn)
    .await?;
    let mut saves = Vec::new();
    let mut revs = HashMap::new();
    for (record_type, name, rev) in queued {
        let Some(record_type) = RecordType::parse(&record_type) else {
            continue;
        };
        let reference = RecordRef { record_type, name };
        let held = |id: Option<&str>| id.is_some_and(|id| holdback.contains(id));
        if record_type == RecordType::Task && held(Some(&reference.name)) {
            continue;
        }
        match records::load(&reference, &mut conn).await? {
            Some(record) => {
                if record_type == RecordType::TaskReminder && held(record.str("taskSyncId")) {
                    continue;
                }
                revs.insert(reference, rev);
                saves.push(record);
            }
            // Gone since it was queued (its delete trigger normally clears it).
            None => {
                sqlx::query(
                    "DELETE FROM sync_outbox WHERE RecordType = ? AND SyncId = ? AND Rev = ?",
                )
                .bind(record_type.as_str())
                .bind(&reference.name)
                .bind(rev)
                .execute(&mut *conn)
                .await?;
            }
        }
    }
    let rows: Vec<(String, String, String)> =
        sqlx::query_as("SELECT RecordType, SyncId, DeletedAtUtc FROM sync_tombstones")
            .fetch_all(&mut *conn)
            .await?;
    let tombstones = rows
        .into_iter()
        .filter_map(|(t, name, at)| {
            RecordType::parse(&t).map(|record_type| (RecordRef { record_type, name }, at))
        })
        .collect();
    Ok(Outgoing {
        saves,
        revs,
        tombstones,
    })
}

/// Applies one response in one transaction and returns the state to resume from.
async fn absorb(
    pool: &Pool<Sqlite>,
    response: SyncResponse,
    previous_state: Option<String>,
    restore: bool,
    seen: &mut HashSet<RecordRef>,
    out: &mut PassOutcome,
) -> Result<Option<String>, sqlx::Error> {
    let mut tx = pool.begin().await?;
    sqlx::query("PRAGMA defer_foreign_keys = ON")
        .execute(&mut *tx)
        .await?;
    set_meta(&mut *tx, APPLYING_REMOTE_KEY, "1").await?;
    let folders_before = out.folders;
    out.folders = false;
    if restore {
        seen.extend(response.fetched.iter().map(SyncRecord::reference));
    } else {
        let mut incoming: Vec<SyncRecord> = response.fetched;
        incoming.extend(response.conflicts);
        incoming.sort_by_key(|r| r.record_type);
        for record in incoming {
            apply_one(record, &mut tx, out).await?;
        }
        for reference in &response.deleted {
            apply_delete(reference, &mut tx, out).await?;
        }
        retry_pending(&mut tx, out).await?;
    }
    let state = if response.zone_reset {
        delete_meta(&mut *tx, STATE_KEY).await?;
        queue_everything(&mut tx).await?;
        None
    } else {
        let state = response.state_serialization.or(previous_state);
        if let Some(state) = &state {
            set_meta(&mut *tx, STATE_KEY, state).await?;
        }
        state
    };
    delete_meta(&mut *tx, APPLYING_REMOTE_KEY).await?;
    // Repairs are local edits: the triggers stamp and queue them.
    if out.folders {
        repair_folders(&mut tx).await?;
    }
    out.folders |= folders_before;
    tx.commit().await?;
    Ok(state)
}

enum Applied {
    Yes,
    Skipped,
    Staged,
}

/// Last-write-wins: an inbound record replaces the local row only when it is newer.
async fn apply_one(
    mut record: SyncRecord,
    conn: &mut SqliteConnection,
    out: &mut PassOutcome,
) -> Result<Applied, sqlx::Error> {
    let reference = record.reference();
    // Deleted here and not yet sent: only a change made after the delete brings it back.
    let deleted_at: Option<String> = sqlx::query_scalar(
        "SELECT DeletedAtUtc FROM sync_tombstones WHERE RecordType = ? AND SyncId = ?",
    )
    .bind(reference.record_type.as_str())
    .bind(&reference.name)
    .fetch_optional(&mut *conn)
    .await?;
    if deleted_at.is_some_and(|at| !is_newer(record.updated_at_utc(), &at)) {
        return Ok(Applied::Skipped);
    }
    if let Some(local) = records::local_updated_at(&reference, conn).await? {
        if !is_newer(record.updated_at_utc(), &local) {
            return Ok(Applied::Skipped);
        }
    }
    let renamed = if record.record_type == RecordType::Note {
        resolve_title_clash(&mut record, conn, out).await?
    } else {
        false
    };
    let mut savepoint = conn.begin().await?;
    match records::apply(&record, &mut savepoint).await {
        Ok(changed) => {
            savepoint.commit().await?;
            out.record(changed);
            for table in ["sync_outbox", "sync_pending_inbound"] {
                sqlx::query(sqlx::AssertSqlSafe(format!(
                    "DELETE FROM {table} WHERE RecordType = ? AND SyncId = ?"
                )))
                .bind(reference.record_type.as_str())
                .bind(&reference.name)
                .execute(&mut *conn)
                .await?;
            }
            if renamed {
                mark_changed(&reference, &stamp_after(record.updated_at_utc()), conn).await?;
            }
            Ok(Applied::Yes)
        }
        Err(ApplyError::MissingParent) => {
            savepoint.rollback().await?;
            let payload = serde_json::to_string(&record).unwrap_or_default();
            sqlx::query(
                "INSERT INTO sync_pending_inbound (RecordType, SyncId, PayloadJson, UpdatedAtUtc)
                 VALUES (?, ?, ?, ?)
                 ON CONFLICT (RecordType, SyncId) DO UPDATE SET PayloadJson = excluded.PayloadJson,
                     UpdatedAtUtc = excluded.UpdatedAtUtc",
            )
            .bind(reference.record_type.as_str())
            .bind(&reference.name)
            .bind(payload)
            .bind(record.updated_at_utc())
            .execute(&mut *conn)
            .await?;
            Ok(Applied::Staged)
        }
        Err(ApplyError::Invalid(message)) => {
            savepoint.rollback().await?;
            out.problems.push(message);
            Ok(Applied::Skipped)
        }
        Err(ApplyError::Db(e)) => {
            savepoint.rollback().await?;
            out.problems.push(format!(
                "{} {}: {e}",
                reference.record_type.as_str(),
                reference.name
            ));
            Ok(Applied::Skipped)
        }
    }
}

/// A delete from another device. A row changed here since (still queued) wins and is sent
/// again, recreating the record.
async fn apply_delete(
    reference: &RecordRef,
    conn: &mut SqliteConnection,
    out: &mut PassOutcome,
) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM sync_pending_inbound WHERE RecordType = ? AND SyncId = ?")
        .bind(reference.record_type.as_str())
        .bind(&reference.name)
        .execute(&mut *conn)
        .await?;
    let dirty: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM sync_outbox WHERE RecordType = ? AND SyncId = ?)",
    )
    .bind(reference.record_type.as_str())
    .bind(&reference.name)
    .fetch_one(&mut *conn)
    .await?;
    if dirty {
        return Ok(());
    }
    match records::delete(reference, conn).await? {
        Some(Changed::Note(id)) => {
            out.applied += 1;
            out.deleted_notes.push(id);
        }
        Some(changed) => out.record(changed),
        None => {}
    }
    Ok(())
}

/// Applies staged records whose parent has arrived, until nothing more resolves.
async fn retry_pending(
    conn: &mut SqliteConnection,
    out: &mut PassOutcome,
) -> Result<(), sqlx::Error> {
    loop {
        let rows: Vec<(String,)> = sqlx::query_as("SELECT PayloadJson FROM sync_pending_inbound")
            .fetch_all(&mut *conn)
            .await?;
        let mut pending: Vec<SyncRecord> = Vec::new();
        for (payload,) in rows {
            match serde_json::from_str::<SyncRecord>(&payload) {
                Ok(record) => pending.push(record),
                Err(e) => out.problems.push(format!("Unreadable staged record: {e}")),
            }
        }
        pending.sort_by_key(|r| r.record_type);
        let mut progress = false;
        for record in pending {
            let reference = record.reference();
            match apply_one(record, conn, out).await? {
                Applied::Yes => progress = true,
                Applied::Skipped => {
                    sqlx::query(
                        "DELETE FROM sync_pending_inbound WHERE RecordType = ? AND SyncId = ?",
                    )
                    .bind(reference.record_type.as_str())
                    .bind(&reference.name)
                    .execute(&mut *conn)
                    .await?;
                }
                Applied::Staged => {}
            }
        }
        if !progress {
            return Ok(());
        }
    }
}

/// Stamps a row and queues it, for inbound-pass edits the triggers can't see.
async fn mark_changed(
    reference: &RecordRef,
    stamp: &str,
    conn: &mut SqliteConnection,
) -> Result<(), sqlx::Error> {
    if reference.record_type == RecordType::Note {
        sqlx::query("UPDATE notes SET UpdatedAtUtc = ? WHERE SyncId = ?")
            .bind(stamp)
            .bind(&reference.name)
            .execute(&mut *conn)
            .await?;
    }
    sqlx::query(
        "INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES (?, ?, 1)
         ON CONFLICT (RecordType, SyncId) DO UPDATE SET Rev = Rev + 1",
    )
    .bind(reference.record_type.as_str())
    .bind(&reference.name)
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// `base (2)`, `base (3)`, … — the first title not in `taken` (lowercased), with `base`
/// shortened so the whole title fits in [`MAX_TITLE_CHARS`].
pub fn free_note_title(base: &str, taken: &HashSet<String>) -> String {
    (2..)
        .map(|n| {
            let suffix = format!(" ({n})");
            let keep = MAX_TITLE_CHARS.saturating_sub(suffix.chars().count());
            let stem: String = base.chars().take(keep).collect();
            format!("{}{suffix}", stem.trim_end())
        })
        .find(|candidate| !taken.contains(&candidate.to_lowercase()))
        .unwrap_or_else(|| base.to_string())
}

/// Two devices created notes with the same title (case-insensitively) while offline. The
/// older of the two gets `(2)`; returns whether that was the incoming one.
async fn resolve_title_clash(
    record: &mut SyncRecord,
    conn: &mut SqliteConnection,
    out: &mut PassOutcome,
) -> Result<bool, sqlx::Error> {
    let Some(title) = record.str("title").map(str::to_string) else {
        return Ok(false);
    };
    let others: Vec<(i64, String, Option<String>)> =
        sqlx::query_as("SELECT id, Title, UpdatedAtUtc FROM notes WHERE SyncId IS NOT ?")
            .bind(&record.name)
            .fetch_all(&mut *conn)
            .await?;
    let lower = title.to_lowercase();
    let Some((clash_id, clash_title, clash_utc)) =
        others.iter().find(|(_, t, _)| t.to_lowercase() == lower)
    else {
        return Ok(false);
    };
    let mut taken: HashSet<String> = others.iter().map(|(_, t, _)| t.to_lowercase()).collect();
    taken.insert(lower);
    if is_newer(record.updated_at_utc(), clash_utc.as_deref().unwrap_or("")) {
        let renamed = free_note_title(clash_title, &taken);
        let stamp = stamp_after(record.updated_at_utc());
        sqlx::query("UPDATE notes SET Title = ?, UpdatedAtUtc = ? WHERE id = ?")
            .bind(&renamed)
            .bind(&stamp)
            .bind(clash_id)
            .execute(&mut *conn)
            .await?;
        crate::commands::notes::index_note(*clash_id, conn).await?;
        let sync_id: String = sqlx::query_scalar("SELECT SyncId FROM notes WHERE id = ?")
            .bind(clash_id)
            .fetch_one(&mut *conn)
            .await?;
        mark_changed(
            &RecordRef {
                record_type: RecordType::Note,
                name: sync_id,
            },
            &stamp,
            conn,
        )
        .await?;
        out.notes.push(*clash_id);
        Ok(false)
    } else {
        let renamed = free_note_title(&title, &taken);
        record
            .fields
            .insert("title".into(), serde_json::Value::String(renamed));
        Ok(true)
    }
}

/// `(id, ParentId, Name, UpdatedAtUtc)`.
type FolderRow = (i64, Option<i64>, String, Option<String>);

/// After inbound folder changes: breaks parent cycles (the older folder of the cycle moves
/// to the root) and makes sibling names unique (older duplicates get ` 2`, ` 3`, …).
async fn repair_folders(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    let latest: Option<String> = sqlx::query_scalar("SELECT MAX(UpdatedAtUtc) FROM folders")
        .fetch_one(&mut *conn)
        .await?;
    let stamp = stamp_after(latest.as_deref().unwrap_or(""));
    loop {
        let folders: Vec<FolderRow> =
            sqlx::query_as("SELECT id, ParentId, Name, UpdatedAtUtc FROM folders")
                .fetch_all(&mut *conn)
                .await?;
        let parents: HashMap<i64, Option<i64>> = folders.iter().map(|f| (f.0, f.1)).collect();
        let stamps: HashMap<i64, String> = folders
            .iter()
            .map(|f| (f.0, f.3.clone().unwrap_or_default()))
            .collect();
        let cycle = folders.iter().find_map(|f| {
            let mut path = vec![f.0];
            let mut current = f.1;
            while let Some(id) = current {
                if id == f.0 {
                    return Some(path);
                }
                if path.contains(&id) || path.len() > parents.len() {
                    return None;
                }
                path.push(id);
                current = parents.get(&id).copied().flatten();
            }
            None
        });
        let Some(cycle) = cycle else { break };
        let older = cycle
            .iter()
            .copied()
            .min_by(|a, b| {
                let (sa, sb) = (&stamps[a], &stamps[b]);
                if is_newer(sa, sb) {
                    std::cmp::Ordering::Greater
                } else if is_newer(sb, sa) {
                    std::cmp::Ordering::Less
                } else {
                    a.cmp(b)
                }
            })
            .unwrap_or(cycle[0]);
        sqlx::query("UPDATE folders SET ParentId = NULL, UpdatedAtUtc = ? WHERE id = ?")
            .bind(&stamp)
            .bind(older)
            .execute(&mut *conn)
            .await?;
    }

    let folders: Vec<FolderRow> =
        sqlx::query_as("SELECT id, ParentId, Name, UpdatedAtUtc FROM folders")
            .fetch_all(&mut *conn)
            .await?;
    let mut siblings: HashMap<Option<i64>, Vec<&FolderRow>> = HashMap::new();
    for f in &folders {
        siblings.entry(f.1).or_default().push(f);
    }
    for group in siblings.values_mut() {
        let mut taken: HashSet<String> = group.iter().map(|f| f.2.to_lowercase()).collect();
        // Newest first: it keeps the name.
        group.sort_by(|a, b| {
            let (sa, sb) = (a.3.as_deref().unwrap_or(""), b.3.as_deref().unwrap_or(""));
            if is_newer(sa, sb) {
                std::cmp::Ordering::Less
            } else if is_newer(sb, sa) {
                std::cmp::Ordering::Greater
            } else {
                b.0.cmp(&a.0)
            }
        });
        let mut kept: HashSet<String> = HashSet::new();
        for f in group.iter() {
            if kept.insert(f.2.to_lowercase()) {
                continue;
            }
            let name = crate::commands::folders::first_free_name(&f.2, &taken);
            taken.insert(name.to_lowercase());
            kept.insert(name.to_lowercase());
            sqlx::query("UPDATE folders SET Name = ?, UpdatedAtUtc = ? WHERE id = ?")
                .bind(&name)
                .bind(&stamp)
                .bind(f.0)
                .execute(&mut *conn)
                .await?;
        }
    }
    Ok(())
}
