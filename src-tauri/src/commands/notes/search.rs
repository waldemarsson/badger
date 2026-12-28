use super::{
    inner_get_note, Note, NoteSummary, KIND_JSON, NOTE_REFS_VERSION, NOTE_REFS_VERSION_KEY,
};
use crate::note_links;
use crate::AppError;
use serde::{Deserialize, Serialize};
use sqlx::{FromRow, Pool, Sqlite, SqliteConnection};

// ── Search ────────────────────────────────────────────────────────────────────

/// Search result: a list row plus the title and a body snippet with hits wrapped in
/// `HIT_START`/`HIT_END`. `snippet` is empty when the body has no highlighted hit.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct NoteHit {
    #[serde(flatten)]
    pub note: NoteSummary,
    pub title_marked: String,
    pub snippet: String,
    /// A semantic-only hit (no keyword match): `snippet` is its best chunk, unmarked.
    #[serde(default)]
    pub related: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SearchIndexStats {
    pub notes: i64,
    pub bytes: i64,
}

/// Highlight delimiters (STX/ETX). Stripped from indexed text, so they only ever come
/// from FTS5 and user content can't fake a highlight.
pub const HIT_START: char = '\u{2}';
pub const HIT_END: char = '\u{3}';
/// The trigram tokenizer can't match terms shorter than this.
const MIN_TRIGRAM_CHARS: usize = 3;
/// Snippet length in tokens; trigram tokens are roughly one character each.
const SNIPPET_TOKENS: i64 = 64;
/// bm25 column weights: a title hit counts ten times a body hit.
const TITLE_WEIGHT: f64 = 10.0;

fn strip_hit_markers(text: &str) -> String {
    text.replace([HIT_START, HIT_END], "")
}

/// Body as the derived indexes read it: JSON bodies are skipped (never loaded).
const INDEXED_BODY: &str = "CASE WHEN Kind = 'json' THEN '' ELSE Body END";

/// Writes (or rewrites) one note's index rows (search and links) from its stored title,
/// body and kind.
pub(crate) async fn index_note(id: i64, conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM notes_fts WHERE rowid = ?")
        .bind(id)
        .execute(&mut *conn)
        .await?;
    let row: Option<(String, String, String)> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT Title, {INDEXED_BODY}, Kind FROM notes WHERE id = ?"
    )))
    .bind(id)
    .fetch_optional(&mut *conn)
    .await?;
    if let Some((title, body, kind)) = row {
        insert_index_row(id, &title, &body, &kind, conn).await?;
        index_refs(id, &body, &kind, conn).await?;
    }
    Ok(())
}

/// Replaces one note's rows in `note_refs` with the tags and links in `body`. JSON notes
/// have none.
async fn index_refs(
    id: i64,
    body: &str,
    kind: &str,
    conn: &mut SqliteConnection,
) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM note_refs WHERE NoteId = ?")
        .bind(id)
        .execute(&mut *conn)
        .await?;
    if kind == KIND_JSON {
        return Ok(());
    }
    let mut seen = std::collections::HashSet::new();
    for r in note_links::extract(body) {
        if !seen.insert((r.kind, r.target.clone())) {
            continue;
        }
        sqlx::query("INSERT INTO note_refs (NoteId, Kind, Target) VALUES (?, ?, ?)")
            .bind(id)
            .bind(r.kind.as_str())
            .bind(&r.target)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

/// Replaces the whole link index with rows built from `notes` and records its version.
pub(crate) async fn rebuild_refs(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM note_refs")
        .execute(&mut *conn)
        .await?;
    let notes: Vec<(i64, String, String)> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT id, {INDEXED_BODY}, Kind FROM notes"
    )))
    .fetch_all(&mut *conn)
    .await?;
    for (id, body, kind) in notes {
        index_refs(id, &body, &kind, conn).await?;
    }
    sqlx::query(
        "INSERT INTO app_settings (Key, Value) VALUES (?, ?)
         ON CONFLICT(Key) DO UPDATE SET Value = excluded.Value",
    )
    .bind(NOTE_REFS_VERSION_KEY)
    .bind(NOTE_REFS_VERSION)
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// One `notes_fts` row: the title and the body as plain text. JSON notes are title-only.
async fn insert_index_row(
    id: i64,
    title: &str,
    body: &str,
    kind: &str,
    conn: &mut SqliteConnection,
) -> Result<(), sqlx::Error> {
    let plain = if kind == KIND_JSON {
        String::new()
    } else {
        strip_hit_markers(&crate::commands::markdown::to_plain_text(body))
    };
    sqlx::query("INSERT INTO notes_fts (rowid, Title, Body) VALUES (?, ?, ?)")
        .bind(id)
        .bind(strip_hit_markers(title))
        .bind(plain)
        .execute(conn)
        .await?;
    Ok(())
}

/// Replaces both derived indexes (search and links) with rows built from `notes`.
/// Callers own the transaction, so restore and seeding rebuild atomically with their writes.
pub(crate) async fn rebuild_index(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM notes_fts")
        .execute(&mut *conn)
        .await?;
    let notes: Vec<(i64, String, String, String)> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT id, Title, {INDEXED_BODY}, Kind FROM notes"
    )))
    .fetch_all(&mut *conn)
    .await?;
    for (id, title, body, kind) in notes {
        insert_index_row(id, &title, &body, &kind, conn).await?;
    }
    rebuild_refs(conn).await
}

/// Quotes a term as an FTS5 string so operators and punctuation are literal.
fn fts_phrase(term: &str) -> String {
    format!("\"{}\"", term.replace('"', "\"\""))
}

#[derive(FromRow)]
struct HitRow {
    #[sqlx(flatten)]
    note: Note,
    plain_title: String,
    plain_body: String,
    title_marked: String,
    snippet: String,
}

/// Search over titles and plain-text bodies. A `#tag` term filters by tag (itself or
/// nested below it); every other whitespace-separated term must occur as a
/// case-insensitive substring. All filters must match. Terms of 3+ chars use the trigram
/// index (ranked, highlighted); shorter terms filter the rows in Rust. Without a 3+ char
/// term: no ranking or highlights, title matches first, then most recently updated.
/// A blank query returns nothing; `limit` caps the result count.
pub async fn inner_search_notes(
    query: &str,
    limit: Option<i64>,
    pool: &Pool<Sqlite>,
) -> Result<Vec<NoteHit>, AppError> {
    let mut tags: Vec<String> = Vec::new();
    let mut terms: Vec<String> = Vec::new();
    for term in query.split_whitespace() {
        match note_links::tag_term(term) {
            Some(tag) => tags.push(tag),
            None => terms.push(strip_hit_markers(term)),
        }
    }
    terms.retain(|t| !t.is_empty());
    if terms.is_empty() && tags.is_empty() {
        return Ok(Vec::new());
    }
    let (long, short): (Vec<&String>, Vec<&String>) = terms
        .iter()
        .partition(|t| t.chars().count() >= MIN_TRIGRAM_CHARS);

    let mut sql = String::from(
        "SELECT n.id, n.FolderId AS folder_id, n.Title AS title,
                CASE WHEN n.Kind = 'json' THEN '' ELSE n.Body END AS body,
                n.Pinned AS pinned, n.CreatedAt AS created_at, n.UpdatedAt AS updated_at,
                n.Position AS position, n.Kind AS kind,
                notes_fts.Title AS plain_title, notes_fts.Body AS plain_body,",
    );
    if long.is_empty() {
        sql.push_str(" n.Title AS title_marked, '' AS snippet");
    } else {
        sql.push_str(&format!(
            " highlight(notes_fts, 0, char(2), char(3)) AS title_marked,
              snippet(notes_fts, 1, char(2), char(3), '…', {SNIPPET_TOKENS}) AS snippet"
        ));
    }
    sql.push_str(" FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid");
    let mut filters: Vec<&str> = Vec::new();
    if !long.is_empty() {
        filters.push("notes_fts MATCH ?");
    }
    // Nested match without LIKE wildcards: the tag itself or `tag/…`.
    filters.extend(tags.iter().map(|_| {
        "n.id IN (SELECT NoteId FROM note_refs WHERE Kind = 'tag' \
         AND (Target = ? OR substr(Target, 1, ?) = ? || '/'))"
    }));
    if !filters.is_empty() {
        sql.push_str(" WHERE ");
        sql.push_str(&filters.join(" AND "));
    }
    if long.is_empty() {
        sql.push_str(" ORDER BY n.UpdatedAt DESC, n.id");
    } else {
        sql.push_str(&format!(
            " ORDER BY bm25(notes_fts, {TITLE_WEIGHT}, 1.0), n.UpdatedAt DESC, n.id"
        ));
    }
    // Short terms filter in Rust (Unicode case folding; SQLite's LIKE folds ASCII only),
    // so the limit applies after filtering.
    let sql_limit = if short.is_empty() { limit } else { None };
    sql.push_str(" LIMIT ?");

    let mut q = sqlx::query_as::<_, HitRow>(sqlx::AssertSqlSafe(sql));
    if !long.is_empty() {
        let phrases: Vec<String> = long.iter().map(|t| fts_phrase(t)).collect();
        q = q.bind(phrases.join(" "));
    }
    for tag in &tags {
        let len = i64::try_from(tag.chars().count()).unwrap_or(i64::MAX - 1);
        q = q.bind(tag).bind(len + 1).bind(tag);
    }
    q = q.bind(sql_limit.unwrap_or(-1));
    let rows = q.fetch_all(pool).await?;

    let short: Vec<String> = short.iter().map(|t| t.to_lowercase()).collect();
    let mut rows: Vec<(HitRow, String)> = rows
        .into_iter()
        .map(|r| {
            let title = r.plain_title.to_lowercase();
            (r, title)
        })
        .filter(|(r, title)| {
            let body = r.plain_body.to_lowercase();
            short.iter().all(|t| title.contains(t) || body.contains(t))
        })
        .collect();
    if let (true, Some(first)) = (long.is_empty(), short.first()) {
        // No ranking without MATCH: title matches first (stable, so most recent next).
        rows.sort_by_key(|(_, title)| !title.contains(first));
    }
    let cap = limit
        .and_then(|l| usize::try_from(l).ok())
        .unwrap_or(usize::MAX);
    Ok(rows
        .into_iter()
        .take(cap)
        .map(|(r, _)| NoteHit {
            note: NoteSummary::from(r.note),
            title_marked: r.title_marked,
            snippet: if r.snippet.contains(HIT_START) {
                r.snippet
            } else {
                String::new()
            },
            related: false,
        })
        .collect())
}

/// Maximum length of a semantic (chunk) snippet in characters.
pub(super) const SEMANTIC_SNIPPET_CHARS: usize = 160;

/// Shortens chunk text for a snippet: whole words, `…` when cut.
pub(super) fn semantic_snippet(text: &str) -> String {
    let text = strip_hit_markers(text);
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if text.chars().count() <= SEMANTIC_SNIPPET_CHARS {
        return text;
    }
    let cut: String = text.chars().take(SEMANTIC_SNIPPET_CHARS).collect();
    let cut = match cut.rfind(' ') {
        Some(i) if i > SEMANTIC_SNIPPET_CHARS / 2 => &cut[..i],
        _ => cut.as_str(),
    };
    format!("{}…", cut.trim_end())
}

/// Ids among `ids` that are still notes, in the given order.
async fn existing_note_ids(ids: Vec<i64>, pool: &Pool<Sqlite>) -> Result<Vec<i64>, AppError> {
    if ids.is_empty() {
        return Ok(ids);
    }
    let json = format!(
        "[{}]",
        ids.iter().map(i64::to_string).collect::<Vec<_>>().join(",")
    );
    let existing: std::collections::HashSet<i64> =
        sqlx::query_scalar("SELECT id FROM notes WHERE id IN (SELECT value FROM json_each(?))")
            .bind(json)
            .fetch_all(pool)
            .await?
            .into_iter()
            .collect();
    Ok(ids.into_iter().filter(|id| existing.contains(id)).collect())
}

/// Ids among `ids` tagged with every tag in `tags` (or below it), like the keyword filter.
async fn filter_by_tags(
    ids: Vec<i64>,
    tags: &[String],
    pool: &Pool<Sqlite>,
) -> Result<Vec<i64>, AppError> {
    if tags.is_empty() || ids.is_empty() {
        return Ok(ids);
    }
    let mut keep: std::collections::HashSet<i64> = ids.iter().copied().collect();
    for tag in tags {
        let len = i64::try_from(tag.chars().count()).unwrap_or(i64::MAX - 1);
        let tagged: std::collections::HashSet<i64> = sqlx::query_scalar(
            "SELECT DISTINCT NoteId FROM note_refs WHERE Kind = 'tag' \
             AND (Target = ? OR substr(Target, 1, ?) = ? || '/')",
        )
        .bind(tag)
        .bind(len + 1)
        .bind(tag)
        .fetch_all(pool)
        .await?
        .into_iter()
        .collect();
        keep.retain(|id| tagged.contains(id));
    }
    Ok(ids.into_iter().filter(|id| keep.contains(id)).collect())
}

/// Keyword search fused with semantic search (RRF, k = 60, depth 50 per leg). Falls back
/// to exactly `inner_search_notes` when semantic search isn't ready, the query (without
/// `#tag` terms) is under 4 characters, or the query can't be embedded. `#tag` terms
/// filter both legs. Semantic-only hits carry `related` and their best chunk as snippet;
/// keyword hits past the fusion depth follow the fused list in keyword order.
pub async fn inner_search_notes_hybrid(
    query: &str,
    limit: Option<i64>,
    pool: &Pool<Sqlite>,
    semantic: &crate::semantic::SemanticState,
) -> Result<Vec<NoteHit>, AppError> {
    use crate::semantic::{embedder::query_text, fusion};

    let text = match fusion::semantic_query(&strip_hit_markers(query)) {
        Some(text) if semantic.is_ready() => text,
        _ => return inner_search_notes(query, limit, pool).await,
    };
    let cap = limit
        .and_then(|l| usize::try_from(l).ok())
        .unwrap_or(usize::MAX);
    let keyword_limit = limit.map(|l| l.max(fusion::DEPTH as i64));
    let keyword = inner_search_notes(query, keyword_limit, pool).await?;

    let vector = match semantic.embed(vec![query_text(&text)]).await {
        Ok(mut v) if !v.is_empty() => v.swap_remove(0),
        Ok(_) => return Ok(keyword.into_iter().take(cap).collect()),
        Err(e) => {
            tracing::error!("Semantic search: couldn't embed the query: {e}");
            return Ok(keyword.into_iter().take(cap).collect());
        }
    };
    // The floor is relative to the median over every indexed note, so it is taken before
    // the tag filter and the depth cut.
    let nearest = semantic.nearest(&vector);
    let best_chunk: std::collections::HashMap<i64, i64> =
        nearest.iter().map(|(id, chunk, _)| (*id, *chunk)).collect();
    let tags: Vec<String> = query
        .split_whitespace()
        .filter_map(note_links::tag_term)
        .collect();
    let nearest_ids =
        existing_note_ids(nearest.iter().map(|(id, _, _)| *id).collect(), pool).await?;
    if nearest_ids.len() < nearest.len() {
        // Cached vectors of a note deleted under the worker: drop them so they don't take
        // a slot within the fusion depth or count as indexed.
        let kept: std::collections::HashSet<i64> = nearest_ids.iter().copied().collect();
        for (id, _, _) in nearest.iter().filter(|(id, _, _)| !kept.contains(id)) {
            semantic.evict_cache(*id);
        }
    }
    let mut semantic_ids = filter_by_tags(nearest_ids, &tags, pool).await?;
    semantic_ids.truncate(fusion::DEPTH);

    let keyword_ids: Vec<i64> = keyword.iter().map(|h| h.note.id).collect();
    let mut order = fusion::rrf(&keyword_ids, &semantic_ids);
    let fused: std::collections::HashSet<i64> = order.iter().copied().collect();
    order.extend(keyword_ids.iter().filter(|id| !fused.contains(id)));

    let mut by_id: std::collections::HashMap<i64, NoteHit> =
        keyword.into_iter().map(|h| (h.note.id, h)).collect();
    let mut hits = Vec::new();
    for id in order {
        if hits.len() >= cap {
            break;
        }
        if let Some(hit) = by_id.remove(&id) {
            hits.push(hit);
            continue;
        }
        // Semantic only: the note may have been deleted since it was embedded.
        let Ok(note) = inner_get_note(id, pool).await else {
            continue;
        };
        let chunk: Option<String> = sqlx::query_scalar(
            "SELECT ChunkText FROM note_embeddings WHERE NoteId = ? AND ChunkIndex = ?",
        )
        .bind(id)
        .bind(best_chunk.get(&id).copied().unwrap_or(0))
        .fetch_optional(pool)
        .await?;
        hits.push(NoteHit {
            title_marked: strip_hit_markers(&note.title),
            snippet: semantic_snippet(chunk.as_deref().unwrap_or("")),
            note: NoteSummary::from(note),
            related: true,
        });
    }
    Ok(hits)
}

pub async fn inner_search_index_stats(pool: &Pool<Sqlite>) -> Result<SearchIndexStats, AppError> {
    let (notes,): (i64,) = sqlx::query_as("SELECT COUNT(*) FROM notes_fts")
        .fetch_one(pool)
        .await?;
    let (bytes,): (i64,) = sqlx::query_as(
        "SELECT COALESCE(SUM(pgsize), 0) FROM dbstat WHERE name LIKE 'notes\\_fts%' ESCAPE '\\'",
    )
    .fetch_one(pool)
    .await?;
    Ok(SearchIndexStats { notes, bytes })
}

pub async fn inner_rebuild_search_index(pool: &Pool<Sqlite>) -> Result<SearchIndexStats, AppError> {
    let mut tx = pool.begin().await?;
    rebuild_index(&mut tx).await?;
    tx.commit().await?;
    inner_search_index_stats(pool).await
}
