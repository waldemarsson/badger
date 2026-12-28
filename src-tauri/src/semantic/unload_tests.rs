//! Idle unload and reload, with fake models and short idle times.

use super::embedder::FakeEmbedder;
use super::index::run_worker;
use super::model_files::tests::{fake_files, TempDir};
use super::*;
use crate::commands::notes::{self, NoteHit};
use crate::commands::semantic::{
    after_restore, inner_enable_semantic_search, inner_rebuild_semantic_index,
    inner_remove_semantic_model, inner_semantic_status, state_name,
};
use sqlx::{Pool, Sqlite};
use std::path::Path;
use std::sync::atomic::AtomicUsize;

const IDLE: Duration = Duration::from_millis(100);
/// Scores above the similarity floor against the `Budget` note, but "garden" keeps it out
/// of the keyword results.
const RELATED_QUERY: &str = "plan money budget garden";

fn fake() -> Result<Arc<dyn Embedder>, String> {
    Ok(Arc::new(FakeEmbedder::new(model_files::MODEL_ID)))
}

/// Semantic search on, with one indexed note.
async fn enabled(
    dir: &TempDir,
    load: crate::commands::semantic::Loader,
) -> (SemanticState, Pool<Sqlite>, i64) {
    let pool = crate::test_db().await;
    let state = SemanticState::new(dir.0.clone());
    let id = write_note("Budget", "money plan", &pool).await;
    enable(&state, &pool, load).await.unwrap();
    state.drain(&pool).await;
    (state, pool, id)
}

async fn enable(
    state: &SemanticState,
    pool: &Pool<Sqlite>,
    load: crate::commands::semantic::Loader,
) -> Result<(), crate::AppError> {
    let (files, source) = fake_files();
    inner_enable_semantic_search(state, pool, &source, &files, load).await
}

async fn write_note(title: &str, body: &str, pool: &Pool<Sqlite>) -> i64 {
    let id = notes::inner_create_note_titled(title, None, pool)
        .await
        .unwrap()
        .id;
    notes::inner_update_note_body(id, body, pool).await.unwrap();
    id
}

async fn search(state: &SemanticState, pool: &Pool<Sqlite>, query: &str) -> Vec<NoteHit> {
    notes::inner_search_notes_hybrid(query, None, pool, state)
        .await
        .unwrap()
}

async fn indexed(pool: &Pool<Sqlite>) -> Vec<i64> {
    sqlx::query_scalar("SELECT DISTINCT NoteId FROM note_embeddings ORDER BY NoteId")
        .fetch_all(pool)
        .await
        .unwrap()
}

async fn unload(state: &SemanticState) {
    state.unload_idle(Duration::ZERO).await;
    assert!(!state.is_loaded());
}

/// Makes the model look unused for `IDLE`.
fn age(state: &SemanticState) {
    *state.0.last_used.lock().unwrap() = Instant::now() - IDLE;
}

async fn until(what: &str, mut done: impl FnMut() -> bool) {
    let start = Instant::now();
    while !done() {
        assert!(start.elapsed() < Duration::from_secs(10), "never {what}");
        tokio::time::sleep(Duration::from_millis(2)).await;
    }
}

#[tokio::test]
async fn unloads_only_after_the_idle_time_and_every_use_restarts_it() {
    assert_eq!(IDLE_UNLOAD, Duration::from_secs(300));
    let tmp = TempDir::new("unload-idle");
    let (state, pool, id) = enabled(&tmp, |_| fake()).await;
    let idle = Duration::from_secs(60);
    let nearly = || {
        *state.0.last_used.lock().unwrap() = Instant::now() - IDLE;
        assert!(state.idle_left(idle) <= idle - IDLE);
    };

    nearly();
    state.unload_idle(idle).await;
    assert!(state.is_loaded(), "not idle long enough");

    nearly();
    state.embed(vec!["query".into()]).await.unwrap();
    assert!(state.idle_left(idle) > idle - IDLE, "a query restarts it");

    nearly();
    notes::inner_update_note_body(id, "changed", &pool)
        .await
        .unwrap();
    state.enqueue([id]);
    state.drain(&pool).await;
    assert!(state.idle_left(idle) > idle - IDLE, "indexing restarts it");

    age(&state);
    state.unload_idle(IDLE).await;
    assert!(!state.is_loaded());
    assert_eq!(state.indexed_notes(), 1, "the vectors stay cached");
}

#[tokio::test]
async fn never_unloads_with_notes_queued_or_during_a_lifecycle_change() {
    let tmp = TempDir::new("unload-busy");
    let (state, pool, id) = enabled(&tmp, |_| fake()).await;

    state.enqueue([id]);
    age(&state);
    state.unload_idle(IDLE).await;
    assert!(state.is_loaded(), "a note is queued");
    state.drain(&pool).await;

    // Enable, Remove and Rebuild all hold this lock while they run.
    let lifecycle = state.0.lifecycle.lock().await;
    age(&state);
    let waiting = tokio::spawn({
        let state = state.clone();
        async move { state.unload_idle(IDLE).await }
    });
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert!(state.is_loaded(), "a lifecycle change is running");
    drop(lifecycle);
    waiting.await.unwrap();
    assert!(!state.is_loaded());
}

#[tokio::test]
async fn never_unloads_during_an_inference() {
    struct Slow(Arc<AtomicBool>);
    impl Embedder for Slow {
        fn model_id(&self) -> &str {
            "slow"
        }
        fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>, String> {
            self.0.store(true, Ordering::SeqCst);
            while self.0.load(Ordering::SeqCst) {
                std::thread::sleep(Duration::from_millis(1));
            }
            Ok(texts.iter().map(|t| FakeEmbedder::vector(t)).collect())
        }
        fn count_tokens(&self, _: &str) -> usize {
            1
        }
    }
    let running = Arc::new(AtomicBool::new(false));
    let state = SemanticState::new("/nonexistent".into());
    state.set_enabled(true);
    state.set_embedder(Some(Arc::new(Slow(running.clone()))));
    let query = tokio::spawn({
        let state = state.clone();
        async move { state.embed(vec!["query".into()]).await }
    });
    until("embedding", || running.load(Ordering::SeqCst)).await;

    age(&state);
    state.unload_idle(IDLE).await;
    let loaded = state.is_loaded();
    running.store(false, Ordering::SeqCst); // lets the query finish, also on failure
    assert!(loaded);
    query.await.unwrap().unwrap();
    unload(&state).await;
}

#[tokio::test]
async fn worker_unloads_when_idle_and_a_written_note_reloads_invisibly() {
    static LOADS: AtomicUsize = AtomicUsize::new(0);
    fn load(_: &Path) -> Result<Arc<dyn Embedder>, String> {
        LOADS.fetch_add(1, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(30));
        fake()
    }
    let tmp = TempDir::new("unload-worker");
    let (state, pool, first) = enabled(&tmp, load).await;
    let seen = Arc::new(Mutex::new(HashSet::new()));
    state.set_emitter({
        let (state, seen) = (state.clone(), seen.clone());
        move || {
            seen.lock().unwrap().insert(state_name(&state).0);
        }
    });
    let worker = tokio::spawn(run_worker(state.clone(), pool.clone(), IDLE));
    until("unloaded", || !state.is_loaded()).await;
    let status = inner_semantic_status(&state, &pool).await.unwrap();
    assert_eq!((status.state.as_str(), status.indexed_notes), ("ready", 1));
    assert_eq!(LOADS.load(Ordering::SeqCst), 1);

    let second = write_note("Garden", "tomatoes", &pool).await;
    state.enqueue([second]);
    assert_eq!(state_name(&state).0, "indexing");
    until("reloading", || LOADS.load(Ordering::SeqCst) == 2).await;
    assert_eq!(state_name(&state).0, "indexing", "while reloading");
    until("indexed", || state.indexed_notes() == 2).await;
    until("unloaded again", || !state.is_loaded()).await;
    assert_eq!(indexed(&pool).await, vec![first, second]);
    assert_eq!(LOADS.load(Ordering::SeqCst), 2, "stays unloaded");
    assert_eq!(state_name(&state).0, "ready");
    assert_eq!(
        *seen.lock().unwrap(),
        HashSet::from(["ready", "indexing"]),
        "no other status was ever sent"
    );
    worker.abort();
}

#[tokio::test]
async fn concurrent_searches_share_one_reload_and_find_the_same_notes() {
    static LOADS: AtomicUsize = AtomicUsize::new(0);
    fn load(_: &Path) -> Result<Arc<dyn Embedder>, String> {
        LOADS.fetch_add(1, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(100));
        fake()
    }
    let tmp = TempDir::new("unload-search");
    let (state, pool, id) = enabled(&tmp, load).await;
    let before = search(&state, &pool, RELATED_QUERY).await;
    assert_eq!(before.len(), 1);
    assert_eq!((before[0].note.id, before[0].related), (id, true));

    unload(&state).await;
    let during = async {
        until("reloading", || LOADS.load(Ordering::SeqCst) == 2).await;
        state_name(&state).0
    };
    let (a, b, status) = tokio::join!(
        search(&state, &pool, RELATED_QUERY),
        search(&state, &pool, RELATED_QUERY),
        during
    );
    assert_eq!((&a, &b), (&before, &before));
    assert_eq!(status, "ready");
    assert_eq!(LOADS.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn rebuild_and_restore_work_while_unloaded() {
    let tmp = TempDir::new("unload-rebuild");
    let (state, pool, id) = enabled(&tmp, |_| fake()).await;

    unload(&state).await;
    inner_rebuild_semantic_index(&state, &pool).await.unwrap();
    assert!(indexed(&pool).await.is_empty());
    state.drain(&pool).await;
    assert_eq!(indexed(&pool).await, vec![id]);

    unload(&state).await;
    // Restore replaces the notes, which cascades to their vectors.
    sqlx::query("DELETE FROM note_embeddings")
        .execute(&pool)
        .await
        .unwrap();
    after_restore(&state, &pool).await;
    state.drain(&pool).await;
    assert_eq!(indexed(&pool).await, vec![id]);
    assert_eq!(state.indexed_notes(), 1);
}

#[tokio::test]
async fn failed_reload_keeps_keyword_results_and_waits_for_retry() {
    static LOADS: AtomicUsize = AtomicUsize::new(0);
    fn load(_: &Path) -> Result<Arc<dyn Embedder>, String> {
        match LOADS.fetch_add(1, Ordering::SeqCst) {
            1 => Err("Couldn't load the model: broken".into()),
            _ => fake(),
        }
    }
    let tmp = TempDir::new("unload-fail");
    let (state, pool, first) = enabled(&tmp, load).await;
    unload(&state).await;

    let worker = tokio::spawn(run_worker(
        state.clone(),
        pool.clone(),
        Duration::from_secs(60),
    ));
    let keyword = notes::inner_search_notes("budget", None, &pool)
        .await
        .unwrap();
    assert_eq!(keyword.len(), 1);
    assert_eq!(search(&state, &pool, "budget").await, keyword);
    let status = inner_semantic_status(&state, &pool).await.unwrap();
    assert_eq!(status.state, "error");
    assert_eq!(
        status.error.as_deref(),
        Some("Couldn't load the model: broken")
    );
    assert!(status.model_bytes > 0, "Settings offers Retry");

    // Neither searches nor new notes try again.
    let second = write_note("Garden", "tomatoes", &pool).await;
    state.enqueue([second]);
    assert_eq!(search(&state, &pool, "budget").await, keyword);
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(LOADS.load(Ordering::SeqCst), 2);
    assert_eq!(state_name(&state).0, "error");
    assert_eq!(state.queued(), vec![second]);

    enable(&state, &pool, load).await.unwrap(); // the Retry button
    until("caught up", || state.progress() == (0, 0)).await;
    assert_eq!(indexed(&pool).await, vec![first, second]);
    assert_eq!(state_name(&state).0, "ready");
    worker.abort();
}

#[tokio::test]
async fn reload_with_missing_files_offers_the_download() {
    let tmp = TempDir::new("unload-missing");
    let (state, pool, _) = enabled(&tmp, |_| fake()).await;
    unload(&state).await;
    std::fs::remove_dir_all(model_files::model_dir(&tmp.0)).unwrap();
    assert!(search(&state, &pool, RELATED_QUERY).await.is_empty());
    let status = inner_semantic_status(&state, &pool).await.unwrap();
    assert_eq!((status.state.as_str(), status.model_bytes), ("error", 0));
    assert_eq!(
        status.error.as_deref(),
        Some("The model files are missing. Download them again.")
    );
}

#[tokio::test]
async fn remove_during_a_reload_ends_off() {
    static LOADS: AtomicUsize = AtomicUsize::new(0);
    fn load(_: &Path) -> Result<Arc<dyn Embedder>, String> {
        LOADS.fetch_add(1, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(100));
        fake()
    }
    let tmp = TempDir::new("unload-remove");
    let (state, pool, _) = enabled(&tmp, load).await;
    unload(&state).await;
    let second = write_note("Garden", "tomatoes", &pool).await;
    state.enqueue([second]);

    let remove = async {
        until("reloading", || LOADS.load(Ordering::SeqCst) == 2).await;
        inner_remove_semantic_model(&state, &pool).await.unwrap();
    };
    // A search and a queued note both wait for the reload when Remove arrives.
    tokio::join!(
        search(&state, &pool, RELATED_QUERY),
        state.drain(&pool),
        remove
    );
    let status = inner_semantic_status(&state, &pool).await.unwrap();
    assert_eq!((status.state.as_str(), status.enabled), ("off", false));
    assert!(!state.is_loaded());
    assert!(!model_files::model_dir(&tmp.0).exists());
    assert!(indexed(&pool).await.is_empty());
    assert_eq!((state.progress(), state.queued()), ((0, 0), vec![]));

    // Nothing brings it back.
    assert!(search(&state, &pool, RELATED_QUERY).await.is_empty());
    assert!(!state.is_loaded());
    assert_eq!(LOADS.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn a_note_waiting_behind_remove_is_not_queued_again() {
    let tmp = TempDir::new("unload-remove-queue");
    let (state, pool, id) = enabled(&tmp, |_| fake()).await;
    unload(&state).await;
    state.enqueue([id]);

    let lifecycle = state.0.lifecycle.lock().await;
    let release = async {
        // Remove and then the note are both waiting by now.
        tokio::time::sleep(Duration::from_millis(100)).await;
        drop(lifecycle);
    };
    let indexing = async {
        tokio::time::sleep(Duration::from_millis(50)).await;
        state.drain(&pool).await;
    };
    let (removed, (), ()) = tokio::join!(
        inner_remove_semantic_model(&state, &pool),
        indexing,
        release
    );
    removed.unwrap();
    assert!(!state.is_loaded());
    assert_eq!(state.queued(), Vec::<i64>::new());
}
