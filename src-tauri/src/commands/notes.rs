use crate::note_links;
use crate::semantic::SemanticState;
use crate::AppError;
use serde::{Deserialize, Serialize};
use sqlx::{FromRow, Pool, Sqlite, SqliteConnection, SqliteExecutor};
use tauri::State;

mod excerpt;
mod links;
mod search;

pub use excerpt::excerpt;
use excerpt::strip_marker;
pub(crate) use links::load_aliases;
pub use links::{
    inner_get_link_targets, inner_list_backlinks, inner_list_tag_suggestions, Backlink,
    IssueTarget, LinkTargets, NoteTarget, TagSuggestion, TaskTarget,
};
pub(crate) use search::{index_note, rebuild_index};
pub use search::{
    inner_rebuild_search_index, inner_search_index_stats, inner_search_notes,
    inner_search_notes_hybrid, NoteHit, SearchIndexStats, HIT_END, HIT_START,
};

/// Maximum title length in characters (not bytes).
pub const MAX_TITLE_CHARS: usize = 200;
/// Maximum excerpt length in characters (not bytes).
pub const MAX_EXCERPT_CHARS: usize = 120;
/// Characters that would break `[[wikilinks]]` and `#tags`.
/// A backtick could pair with another and turn a rewritten `[[link]]` into code.
const FORBIDDEN_TITLE_CHARS: [char; 5] = ['[', ']', '|', '#', '`'];
const UNTITLED: &str = "Untitled";
/// Version of the link extraction rules. Bump it when they change: the next start
/// rebuilds `note_refs` and `notes_fts` (see `db::backfill_note_refs`). 2: JSON notes are
/// title-only. 3: `#task/<id>` chips replace `#todo/<id>` (the tasks migration). Older builds
/// reset it to their own value when they rebuild, so after a downgrade (which indexes JSON
/// bodies as markdown) the next start of this build rebuilds again. 4: frontmatter `tags:`.
pub const NOTE_REFS_VERSION: &str = "4";
pub const NOTE_REFS_VERSION_KEY: &str = "note_refs_version";
/// Note (and scratchpad) kinds: the editor mode stored in `Kind`.
pub const KIND_MARKDOWN: &str = "markdown";
pub const KIND_JSON: &str = "json";
/// Largest JSON body in UTF-8 bytes. Markdown bodies have no limit.
pub const MAX_JSON_BYTES: usize = 5 * 1024 * 1024;
pub const JSON_TOO_LARGE: &str = "JSON notes are limited to 5 MB";

/// Serde default for `kind` fields: rows and backups from before JSON notes.
pub fn default_kind() -> String {
    KIND_MARKDOWN.to_string()
}

/// Rejects anything but `markdown` and `json`.
pub fn check_kind(kind: &str) -> Result<(), AppError> {
    if kind == KIND_MARKDOWN || kind == KIND_JSON {
        Ok(())
    } else {
        Err(AppError::Custom(format!("Unknown note kind \"{kind}\"")))
    }
}

/// Rejects a JSON body over [`MAX_JSON_BYTES`].
pub fn check_json_size(kind: &str, body: &str) -> Result<(), AppError> {
    if kind == KIND_JSON && body.len() > MAX_JSON_BYTES {
        Err(AppError::Custom(JSON_TOO_LARGE.to_string()))
    } else {
        Ok(())
    }
}

/// A full note, including its body.
#[derive(Debug, Clone, Serialize, Deserialize, FromRow, PartialEq)]
pub struct Note {
    pub id: i64,
    pub folder_id: Option<i64>,
    pub title: String,
    pub body: String,
    pub pinned: bool,
    pub created_at: String,
    pub updated_at: String,
    /// Manual order within the folder (display: pinned first, then `position`, then id).
    pub position: i64,
    /// `markdown` or `json`.
    #[serde(default = "default_kind")]
    pub kind: String,
}

/// A note for the list: the body is replaced by a short plain-text excerpt.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct NoteSummary {
    pub id: i64,
    pub folder_id: Option<i64>,
    pub title: String,
    pub excerpt: String,
    pub pinned: bool,
    pub created_at: String,
    pub updated_at: String,
    pub position: i64,
    #[serde(default = "default_kind")]
    pub kind: String,
}

impl From<Note> for NoteSummary {
    /// JSON notes have no excerpt.
    fn from(n: Note) -> Self {
        NoteSummary {
            excerpt: if n.kind == KIND_JSON {
                String::new()
            } else {
                excerpt(&n.body, &n.title)
            },
            id: n.id,
            folder_id: n.folder_id,
            title: n.title,
            pinned: n.pinned,
            created_at: n.created_at,
            updated_at: n.updated_at,
            position: n.position,
            kind: n.kind,
        }
    }
}

/// Full notes (`get_note`): every column, the whole body.
const SELECT_NOTES: &str = "SELECT id,
        FolderId  AS folder_id,
        Title     AS title,
        Body      AS body,
        Pinned    AS pinned,
        CreatedAt AS created_at,
        UpdatedAt AS updated_at,
        Position  AS position,
        Kind      AS kind
 FROM notes";

/// The list (`list_notes` only): JSON bodies are never read, their excerpt is empty.
const SELECT_NOTE_LIST: &str = "SELECT id,
        FolderId  AS folder_id,
        Title     AS title,
        CASE WHEN Kind = 'json' THEN '' ELSE Body END AS body,
        Pinned    AS pinned,
        CreatedAt AS created_at,
        UpdatedAt AS updated_at,
        Position  AS position,
        Kind      AS kind
 FROM notes";

// ── Helpers ───────────────────────────────────────────────────────────────────

fn not_found() -> AppError {
    AppError::Custom("Note not found".to_string())
}

fn duplicate(title: &str) -> AppError {
    AppError::Custom(format!("A note named \"{title}\" already exists"))
}

/// Local time as stored in `CreatedAt`/`UpdatedAt` (notes, scripts).
pub(crate) fn now() -> String {
    chrono::Local::now()
        .format("%Y-%m-%dT%H:%M:%S%.3f")
        .to_string()
}

/// Maps a unique-index violation (a race past the Rust-side check) to the duplicate message.
fn map_unique(err: sqlx::Error, title: &str) -> AppError {
    match &err {
        sqlx::Error::Database(db) if db.is_unique_violation() => duplicate(title),
        _ => AppError::Database(err),
    }
}

fn clean_title(title: &str) -> Result<String, AppError> {
    let t = title.trim();
    if t.is_empty() {
        return Err(AppError::Custom("Title is required".to_string()));
    }
    if t.chars().count() > MAX_TITLE_CHARS {
        return Err(AppError::Custom("Title is too long".to_string()));
    }
    if t.contains(FORBIDDEN_TITLE_CHARS) {
        return Err(AppError::Custom(
            "Title can't contain [ ] | # or `".to_string(),
        ));
    }
    Ok(t.to_string())
}

/// Lowercased titles of all notes except `except_id`. Rust's `to_lowercase` folds
/// non-ASCII letters too (`Å` → `å`), which SQLite's NOCASE does not.
async fn lowercase_titles(
    except_id: Option<i64>,
    executor: impl SqliteExecutor<'_>,
) -> Result<std::collections::HashSet<String>, AppError> {
    let rows: Vec<(String,)> = sqlx::query_as("SELECT Title FROM notes WHERE id IS NOT ?")
        .bind(except_id)
        .fetch_all(executor)
        .await?;
    Ok(rows.into_iter().map(|(t,)| t.to_lowercase()).collect())
}

/// First free title in `Untitled`, `Untitled 2`, `Untitled 3`, …
fn first_free_untitled(taken: &std::collections::HashSet<String>) -> String {
    if !taken.contains(&UNTITLED.to_lowercase()) {
        return UNTITLED.to_string();
    }
    (2..)
        .map(|n| format!("{UNTITLED} {n}"))
        .find(|t| !taken.contains(&t.to_lowercase()))
        .unwrap_or_else(|| UNTITLED.to_string())
}

/// Writes a title and retargets `[[old title]]` links in all notes (this one included)
/// at it, in one transaction. Skips the Rust-side duplicate check; the unique index is
/// the backstop. Returns the ids of the notes whose bodies were rewritten.
async fn store_title(
    id: i64,
    old_title: &str,
    title: &str,
    pool: &Pool<Sqlite>,
) -> Result<Vec<i64>, AppError> {
    let mut tx = pool.begin().await?;
    // The write comes first, so the transaction holds the write lock before it reads.
    let result =
        sqlx::query("UPDATE notes SET Title = ?, UpdatedAt = ? WHERE id = ? AND Title IS NOT ?")
            .bind(title)
            .bind(now())
            .bind(id)
            .bind(title)
            .execute(&mut *tx)
            .await
            .map_err(|e| map_unique(e, title))?;
    let mut rewritten = Vec::new();
    if result.rows_affected() > 0 {
        index_note(id, &mut tx).await?;
        rewritten = rewrite_link_refs(&old_title.to_lowercase(), title, &mut tx).await?;
    }
    tx.commit().await?;
    Ok(rewritten)
}

/// Stores a body rewritten by a rename (not a user edit, so `UpdatedAt` stays) and
/// re-indexes it.
async fn store_rewritten_body(
    id: i64,
    body: &str,
    conn: &mut SqliteConnection,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE notes SET Body = ? WHERE id = ?")
        .bind(body)
        .bind(id)
        .execute(&mut *conn)
        .await?;
    index_note(id, conn).await
}

/// Retargets wikilinks to `old_target` (lowercased title) at `new_title` in every note.
/// Returns the ids of the rewritten notes.
async fn rewrite_link_refs(
    old_target: &str,
    new_title: &str,
    conn: &mut SqliteConnection,
) -> Result<Vec<i64>, sqlx::Error> {
    let ids: Vec<i64> = sqlx::query_scalar(
        "SELECT NoteId FROM note_refs WHERE Kind = 'link' AND Target = ? ORDER BY NoteId",
    )
    .bind(old_target)
    .fetch_all(&mut *conn)
    .await?;
    let mut rewritten = Vec::new();
    for id in ids {
        let body: String = sqlx::query_scalar("SELECT Body FROM notes WHERE id = ?")
            .bind(id)
            .fetch_one(&mut *conn)
            .await?;
        if let Some(body) = note_links::rewrite_links(&body, old_target, new_title) {
            store_rewritten_body(id, &body, conn).await?;
            rewritten.push(id);
        }
    }
    Ok(rewritten)
}

/// Rewrites tags at or below `old_path` (e.g. `acme` or `acme/web`) in every note so the
/// path's last segment becomes `new_segment`. For customer/project renames; the caller
/// owns the transaction and has already written the rename. Returns the rewritten ids.
pub(crate) async fn rewrite_tag_refs(
    old_path: &str,
    new_segment: &str,
    conn: &mut SqliteConnection,
) -> Result<Vec<i64>, sqlx::Error> {
    let len = i64::try_from(old_path.chars().count()).unwrap_or(i64::MAX - 1);
    let ids: Vec<i64> = sqlx::query_scalar(
        "SELECT DISTINCT NoteId FROM note_refs WHERE Kind = 'tag' \
         AND (Target = ? OR substr(Target, 1, ?) = ? || '/') ORDER BY NoteId",
    )
    .bind(old_path)
    .bind(len + 1)
    .bind(old_path)
    .fetch_all(&mut *conn)
    .await?;
    let mut rewritten = Vec::new();
    for id in ids {
        let body: String = sqlx::query_scalar("SELECT Body FROM notes WHERE id = ?")
            .bind(id)
            .fetch_one(&mut *conn)
            .await?;
        if let Some(body) = note_links::rewrite_tags(&body, old_path, new_segment) {
            store_rewritten_body(id, &body, conn).await?;
            rewritten.push(id);
        }
    }
    Ok(rewritten)
}

/// The notes in `folder_id` (root = None) other than `except_id`, in display order, as
/// (pinned, unpinned) id lists.
pub(crate) async fn note_groups(
    folder_id: Option<i64>,
    except_id: Option<i64>,
    conn: &mut SqliteConnection,
) -> Result<(Vec<i64>, Vec<i64>), sqlx::Error> {
    let rows: Vec<(i64, bool)> = sqlx::query_as(
        "SELECT id, Pinned FROM notes WHERE FolderId IS ? AND id IS NOT ? \
         ORDER BY Pinned DESC, Position, id",
    )
    .bind(folder_id)
    .bind(except_id)
    .fetch_all(conn)
    .await?;
    let (pinned, unpinned): (Vec<_>, Vec<_>) = rows.into_iter().partition(|(_, p)| *p);
    Ok((
        pinned.into_iter().map(|(id, _)| id).collect(),
        unpinned.into_iter().map(|(id, _)| id).collect(),
    ))
}

/// Numbers the given notes 0..n in order (one folder's notes, pinned group first).
pub(crate) async fn write_note_positions(
    ids: &[i64],
    conn: &mut SqliteConnection,
) -> Result<(), sqlx::Error> {
    for (position, id) in (0_i64..).zip(ids) {
        sqlx::query("UPDATE notes SET Position = ? WHERE id = ?")
            .bind(position)
            .bind(id)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

/// Inserts an empty note without the Rust-side duplicate check; the unique index is the
/// backstop.
async fn insert_note(
    title: &str,
    folder_id: Option<i64>,
    pool: &Pool<Sqlite>,
) -> Result<i64, AppError> {
    let mut tx = pool.begin().await?;
    let id = insert_note_in(title, "", KIND_MARKDOWN, folder_id, &mut tx).await?;
    tx.commit().await?;
    Ok(id)
}

/// Inserts a note of `kind` with `body` and indexes it (search and links) inside the
/// caller's transaction, without the Rust-side duplicate check. The note goes to the top
/// of its folder (pinned notes still show above it). JSON bodies obey the size limit.
async fn insert_note_in(
    title: &str,
    body: &str,
    kind: &str,
    folder_id: Option<i64>,
    conn: &mut SqliteConnection,
) -> Result<i64, AppError> {
    check_kind(kind)?;
    check_json_size(kind, body)?;
    let ts = now();
    super::folders::ensure_folder_exists(folder_id, &mut *conn).await?;
    let row: (i64,) = sqlx::query_as(
        "INSERT INTO notes (FolderId, Title, Body, Kind, Pinned, CreatedAt, UpdatedAt, Position) \
         VALUES (?, ?, ?, ?, 0, ?, ?, \
                 (SELECT COALESCE(MIN(Position) - 1, 0) FROM notes WHERE FolderId IS ?)) \
         RETURNING id",
    )
    .bind(folder_id)
    .bind(title)
    .bind(body)
    .bind(kind)
    .bind(&ts)
    .bind(&ts)
    .bind(folder_id)
    .fetch_one(&mut *conn)
    .await
    .map_err(|e| map_unique(e, title))?;
    index_note(row.0, conn).await?;
    Ok(row.0)
}

/// Creates a note of `kind` titled `title` with `body` inside the caller's transaction:
/// the title is validated and must be unique case-insensitively (non-ASCII too). Returns
/// its id. The caller queues it for the semantic index after committing.
pub(crate) async fn insert_titled_note(
    title: &str,
    body: &str,
    kind: &str,
    folder_id: Option<i64>,
    conn: &mut SqliteConnection,
) -> Result<i64, AppError> {
    let title = clean_title(title)?;
    if lowercase_titles(None, &mut *conn)
        .await?
        .contains(&title.to_lowercase())
    {
        return Err(duplicate(&title));
    }
    insert_note_in(&title, body, kind, folder_id, conn).await
}

// ── Inner functions (testable without Tauri) ──────────────────────────────────

/// All notes without bodies: pinned first, then manual position, then id (the tree order
/// within each folder).
pub async fn inner_list_notes(pool: &Pool<Sqlite>) -> Result<Vec<NoteSummary>, AppError> {
    let sql = format!("{SELECT_NOTE_LIST} ORDER BY Pinned DESC, Position, id");
    let notes = sqlx::query_as::<_, Note>(sqlx::AssertSqlSafe(sql))
        .fetch_all(pool)
        .await?;
    Ok(notes.into_iter().map(NoteSummary::from).collect())
}

pub async fn inner_get_note(id: i64, pool: &Pool<Sqlite>) -> Result<Note, AppError> {
    let sql = format!("{SELECT_NOTES} WHERE id = ?");
    sqlx::query_as::<_, Note>(sqlx::AssertSqlSafe(sql))
        .bind(id)
        .fetch_optional(pool)
        .await?
        .ok_or_else(not_found)
}

async fn get_summary(id: i64, pool: &Pool<Sqlite>) -> Result<NoteSummary, AppError> {
    inner_get_note(id, pool).await.map(NoteSummary::from)
}

/// Creates an empty note in `folder_id` (root = None) titled with the first free
/// `Untitled[ n]`.
pub async fn inner_create_note(
    folder_id: Option<i64>,
    pool: &Pool<Sqlite>,
) -> Result<Note, AppError> {
    let title = first_free_untitled(&lowercase_titles(None, pool).await?);
    let id = insert_note(&title, folder_id, pool).await?;
    inner_get_note(id, pool).await
}

/// Creates an empty note with `title` in `folder_id` (following an unresolved
/// `[[wikilink]]`; the frontend passes the linking note's folder).
pub async fn inner_create_note_titled(
    title: &str,
    folder_id: Option<i64>,
    pool: &Pool<Sqlite>,
) -> Result<Note, AppError> {
    let mut tx = pool.begin().await?;
    let id = insert_titled_note(title, "", KIND_MARKDOWN, folder_id, &mut tx).await?;
    tx.commit().await?;
    inner_get_note(id, pool).await
}

/// `rename_note` result: the renamed note and the notes whose `[[links]]` to the old
/// title were rewritten (the renamed note itself included when it links to itself).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RenamedNote {
    pub note: NoteSummary,
    pub rewritten_ids: Vec<i64>,
}

/// Renames a note and retargets wikilinks to its old title, keeping aliases. Titles are
/// unique case-insensitively (including non-ASCII). An unchanged title is a no-op that
/// keeps `UpdatedAt`.
pub async fn inner_rename_note(
    id: i64,
    title: &str,
    pool: &Pool<Sqlite>,
) -> Result<RenamedNote, AppError> {
    let title = clean_title(title)?;
    let old = inner_get_note(id, pool).await?;
    if lowercase_titles(Some(id), pool)
        .await?
        .contains(&title.to_lowercase())
    {
        return Err(duplicate(&title));
    }
    let rewritten_ids = store_title(id, &old.title, &title, pool).await?;
    Ok(RenamedNote {
        note: get_summary(id, pool).await?,
        rewritten_ids,
    })
}

/// Replaces the body. An identical body is a no-op that keeps `UpdatedAt`. A JSON
/// note's body is limited to [`MAX_JSON_BYTES`].
pub async fn inner_update_note_body(
    id: i64,
    body: &str,
    pool: &Pool<Sqlite>,
) -> Result<NoteSummary, AppError> {
    // 0 rows affected means unchanged, missing or over the JSON limit; the kind check and
    // get_summary tell them apart. The limit is in the statement, so a concurrent kind
    // switch can't slip an oversized body past it.
    let over_json_limit = body.len() > MAX_JSON_BYTES;
    let mut tx = pool.begin().await?;
    let result = sqlx::query(
        "UPDATE notes SET Body = ?, UpdatedAt = ? \
         WHERE id = ? AND Body IS NOT ? AND NOT (? AND Kind = 'json')",
    )
    .bind(body)
    .bind(now())
    .bind(id)
    .bind(body)
    .bind(over_json_limit)
    .execute(&mut *tx)
    .await?;
    if result.rows_affected() > 0 {
        index_note(id, &mut tx).await?;
    } else if over_json_limit {
        let kind: Option<String> = sqlx::query_scalar("SELECT Kind FROM notes WHERE id = ?")
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?;
        if kind.as_deref() == Some(KIND_JSON) {
            return Err(AppError::Custom(JSON_TOO_LARGE.to_string()));
        }
    }
    tx.commit().await?;
    get_summary(id, pool).await
}

/// Switches a note between markdown and JSON, first storing `body` (the editor's pending
/// text, so a switch can't fail on a separate flush) when given. The body is never
/// converted. Switching to JSON checks the size limit, makes the note title-only in the
/// search index, drops its tags and links and deletes its embeddings; switching to
/// markdown indexes the body again. One transaction; `UpdatedAt` only moves with the body.
pub async fn inner_set_note_kind(
    id: i64,
    kind: &str,
    body: Option<&str>,
    pool: &Pool<Sqlite>,
) -> Result<NoteSummary, AppError> {
    check_kind(kind)?;
    if let Some(body) = body {
        check_json_size(kind, body)?;
    }
    let mut tx = pool.begin().await?;
    let mut changed = false;
    if let Some(body) = body {
        let result =
            sqlx::query("UPDATE notes SET Body = ?, UpdatedAt = ? WHERE id = ? AND Body IS NOT ?")
                .bind(body)
                .bind(now())
                .bind(id)
                .bind(body)
                .execute(&mut *tx)
                .await?;
        changed |= result.rows_affected() > 0;
    }
    let result = sqlx::query("UPDATE notes SET Kind = ? WHERE id = ? AND Kind IS NOT ?")
        .bind(kind)
        .bind(id)
        .bind(kind)
        .execute(&mut *tx)
        .await?;
    changed |= result.rows_affected() > 0;
    // Bytes, not characters: SQLite's length() of a BLOB.
    let stored_bytes: Option<i64> =
        sqlx::query_scalar("SELECT length(CAST(Body AS BLOB)) FROM notes WHERE id = ?")
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?;
    let Some(stored_bytes) = stored_bytes else {
        return Err(not_found());
    };
    if kind == KIND_JSON {
        if usize::try_from(stored_bytes).unwrap_or(usize::MAX) > MAX_JSON_BYTES {
            return Err(AppError::Custom(JSON_TOO_LARGE.to_string()));
        }
        // Eviction alone would leave rows that the next start loads into the cache.
        sqlx::query("DELETE FROM note_embeddings WHERE NoteId = ?")
            .bind(id)
            .execute(&mut *tx)
            .await?;
    }
    if changed {
        index_note(id, &mut tx).await?;
    }
    tx.commit().await?;
    get_summary(id, pool).await
}

/// Pins or unpins a note without touching `UpdatedAt`. It lands on the boundary between
/// the groups: pinning puts it at the bottom of the pinned notes, unpinning at the top of
/// the unpinned ones. Its folder's positions are renumbered densely.
pub async fn inner_set_note_pinned(
    id: i64,
    pinned: bool,
    pool: &Pool<Sqlite>,
) -> Result<NoteSummary, AppError> {
    let mut tx = pool.begin().await?;
    let row: Option<(Option<i64>, bool)> =
        sqlx::query_as("SELECT FolderId, Pinned FROM notes WHERE id = ?")
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?;
    let Some((folder_id, was_pinned)) = row else {
        return Err(not_found());
    };
    if was_pinned != pinned {
        sqlx::query("UPDATE notes SET Pinned = ? WHERE id = ?")
            .bind(pinned)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        let (mut order, unpinned) = note_groups(folder_id, Some(id), &mut tx).await?;
        order.push(id);
        order.extend(unpinned);
        write_note_positions(&order, &mut tx).await?;
    }
    tx.commit().await?;
    get_summary(id, pool).await
}

pub async fn inner_delete_note(id: i64, pool: &Pool<Sqlite>) -> Result<(), AppError> {
    let mut tx = pool.begin().await?;
    let result = sqlx::query("DELETE FROM notes WHERE id = ?")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    if result.rows_affected() == 0 {
        return Err(not_found());
    }
    sqlx::query("DELETE FROM notes_fts WHERE rowid = ?")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

// ── Semantic index hooks ──────────────────────────────────────────────────────
// Note writes that change embedded text queue the note(s) after their transaction
// commits; delete evicts the cached vectors (the rows go with the note via cascade).

pub async fn create_note_and_queue(
    folder_id: Option<i64>,
    pool: &Pool<Sqlite>,
    semantic: &SemanticState,
) -> Result<Note, AppError> {
    let note = inner_create_note(folder_id, pool).await?;
    semantic.enqueue([note.id]);
    Ok(note)
}

pub async fn create_note_titled_and_queue(
    title: &str,
    folder_id: Option<i64>,
    pool: &Pool<Sqlite>,
    semantic: &SemanticState,
) -> Result<Note, AppError> {
    let note = inner_create_note_titled(title, folder_id, pool).await?;
    semantic.enqueue([note.id]);
    Ok(note)
}

/// Queues the renamed note and every note whose links were rewritten.
pub async fn rename_note_and_queue(
    id: i64,
    title: &str,
    pool: &Pool<Sqlite>,
    semantic: &SemanticState,
) -> Result<RenamedNote, AppError> {
    let renamed = inner_rename_note(id, title, pool).await?;
    semantic.enqueue(std::iter::once(id).chain(renamed.rewritten_ids.iter().copied()));
    Ok(renamed)
}

pub async fn update_note_body_and_queue(
    id: i64,
    body: &str,
    pool: &Pool<Sqlite>,
    semantic: &SemanticState,
) -> Result<NoteSummary, AppError> {
    let summary = inner_update_note_body(id, body, pool).await?;
    if summary.kind != KIND_JSON {
        semantic.enqueue([id]);
    }
    Ok(summary)
}

/// After a switch to JSON the note leaves the vector cache and the queue (its rows were
/// deleted in the switch); after a switch to markdown it is queued for embedding.
pub async fn set_note_kind_and_queue(
    id: i64,
    kind: &str,
    body: Option<&str>,
    pool: &Pool<Sqlite>,
    semantic: &SemanticState,
) -> Result<NoteSummary, AppError> {
    let summary = inner_set_note_kind(id, kind, body, pool).await?;
    if summary.kind == KIND_JSON {
        semantic.evict(id);
    } else {
        semantic.enqueue([id]);
    }
    Ok(summary)
}

pub async fn delete_note_and_evict(
    id: i64,
    pool: &Pool<Sqlite>,
    semantic: &SemanticState,
) -> Result<(), AppError> {
    inner_delete_note(id, pool).await?;
    semantic.evict(id);
    Ok(())
}

/// After a customer or project rename that may have rewritten `#tags` in note bodies:
/// queue every note (unchanged ones are skipped by hash). The rename has committed, so
/// a failure here is logged, not returned.
pub async fn queue_all_after_tag_rename(pool: &Pool<Sqlite>, semantic: &SemanticState) {
    if !semantic.is_enabled() {
        return;
    }
    if let Err(e) = semantic.enqueue_all(pool).await {
        tracing::error!("Semantic search: couldn't queue notes after a rename: {e}");
    }
}

// ── Tauri command wrappers ────────────────────────────────────────────────────

#[tauri::command]
pub async fn list_notes(pool: State<'_, Pool<Sqlite>>) -> Result<Vec<NoteSummary>, AppError> {
    inner_list_notes(pool.inner()).await
}

#[tauri::command]
pub async fn get_note(id: i64, pool: State<'_, Pool<Sqlite>>) -> Result<Note, AppError> {
    inner_get_note(id, pool.inner()).await
}

#[tauri::command]
pub async fn create_note(
    folder_id: Option<i64>,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<Note, AppError> {
    create_note_and_queue(folder_id, pool.inner(), semantic.inner()).await
}

#[tauri::command]
pub async fn create_note_titled(
    title: String,
    folder_id: Option<i64>,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<Note, AppError> {
    create_note_titled_and_queue(&title, folder_id, pool.inner(), semantic.inner()).await
}

#[tauri::command]
pub async fn rename_note(
    id: i64,
    title: String,
    app: tauri::AppHandle,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<RenamedNote, AppError> {
    let renamed = rename_note_and_queue(id, &title, pool.inner(), semantic.inner()).await?;
    // Linked tasks show the note's title.
    crate::task_scheduler::tasks_changed(&app, pool.inner()).await;
    Ok(renamed)
}

#[tauri::command]
pub async fn update_note_body(
    id: i64,
    body: String,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<NoteSummary, AppError> {
    update_note_body_and_queue(id, &body, pool.inner(), semantic.inner()).await
}

/// `body`: the editor's unsaved text, stored in the same transaction.
#[tauri::command]
pub async fn set_note_kind(
    id: i64,
    kind: String,
    body: Option<String>,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<NoteSummary, AppError> {
    set_note_kind_and_queue(id, &kind, body.as_deref(), pool.inner(), semantic.inner()).await
}

#[tauri::command]
pub async fn set_note_pinned(
    id: i64,
    pinned: bool,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<NoteSummary, AppError> {
    inner_set_note_pinned(id, pinned, pool.inner()).await
}

#[tauri::command]
pub async fn delete_note(
    id: i64,
    app: tauri::AppHandle,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<(), AppError> {
    delete_note_and_evict(id, pool.inner(), semantic.inner()).await?;
    // Linked tasks are unlinked (never deleted).
    crate::task_scheduler::tasks_changed(&app, pool.inner()).await;
    Ok(())
}

/// `hybrid` (default false) adds semantic hits when semantic search is ready.
#[tauri::command]
pub async fn search_notes(
    query: String,
    limit: Option<i64>,
    hybrid: Option<bool>,
    pool: State<'_, Pool<Sqlite>>,
    semantic: State<'_, SemanticState>,
) -> Result<Vec<NoteHit>, AppError> {
    if hybrid.unwrap_or(false) {
        inner_search_notes_hybrid(&query, limit, pool.inner(), semantic.inner()).await
    } else {
        inner_search_notes(&query, limit, pool.inner()).await
    }
}

#[tauri::command]
pub async fn search_index_stats(
    pool: State<'_, Pool<Sqlite>>,
) -> Result<SearchIndexStats, AppError> {
    inner_search_index_stats(pool.inner()).await
}

#[tauri::command]
pub async fn rebuild_search_index(
    pool: State<'_, Pool<Sqlite>>,
) -> Result<SearchIndexStats, AppError> {
    inner_rebuild_search_index(pool.inner()).await
}

#[tauri::command]
pub async fn list_tag_suggestions(
    pool: State<'_, Pool<Sqlite>>,
) -> Result<Vec<TagSuggestion>, AppError> {
    inner_list_tag_suggestions(pool.inner()).await
}

#[tauri::command]
pub async fn get_link_targets(pool: State<'_, Pool<Sqlite>>) -> Result<LinkTargets, AppError> {
    inner_get_link_targets(pool.inner()).await
}

#[tauri::command]
pub async fn list_backlinks(
    id: i64,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<Vec<Backlink>, AppError> {
    inner_list_backlinks(id, pool.inner()).await
}

// ── Unit tests ────────────────────────────────────────────────────────────────

#[cfg(test)]
mod tests;
