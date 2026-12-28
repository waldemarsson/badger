use super::search::rebuild_refs;
use super::*;

mod links;
mod search;

const OLD: &str = "2000-01-01T00:00:00.000";

fn err_msg<T: std::fmt::Debug>(r: Result<T, AppError>) -> String {
    r.unwrap_err().to_string()
}

async fn titles(pool: &Pool<Sqlite>) -> Vec<String> {
    inner_list_notes(pool)
        .await
        .unwrap()
        .into_iter()
        .map(|n| n.title)
        .collect()
}

async fn set_updated_at(id: i64, ts: &str, pool: &Pool<Sqlite>) {
    sqlx::query("UPDATE notes SET UpdatedAt = ? WHERE id = ?")
        .bind(ts)
        .bind(id)
        .execute(pool)
        .await
        .unwrap();
}

async fn note_titled(title: &str, pool: &Pool<Sqlite>) -> Note {
    let n = inner_create_note(None, pool).await.unwrap();
    inner_rename_note(n.id, title, pool).await.unwrap();
    inner_get_note(n.id, pool).await.unwrap()
}

#[tokio::test]
async fn create_numbers_untitled_and_refills_gaps() {
    let pool = crate::test_db().await;
    let a = inner_create_note(None, &pool).await.unwrap();
    let b = inner_create_note(None, &pool).await.unwrap();
    let c = inner_create_note(None, &pool).await.unwrap();
    assert_eq!(
        (a.title.as_str(), b.title.as_str(), c.title.as_str()),
        ("Untitled", "Untitled 2", "Untitled 3")
    );
    assert_eq!(a.body, "");
    assert!(!a.pinned);
    assert_eq!(a.folder_id, None);
    assert_eq!(a.created_at, a.updated_at);
    assert_eq!(a.created_at.len(), "2026-01-01T00:00:00.000".len());

    inner_delete_note(b.id, &pool).await.unwrap();
    let d = inner_create_note(None, &pool).await.unwrap();
    assert_eq!(d.title, "Untitled 2", "first free number is reused");

    // case-insensitive: a note named "untitled 4" blocks "Untitled 4"
    inner_rename_note(d.id, "untitled 4", &pool).await.unwrap();
    let e = inner_create_note(None, &pool).await.unwrap();
    assert_eq!(e.title, "Untitled 2");
    let f = inner_create_note(None, &pool).await.unwrap();
    assert_eq!(f.title, "Untitled 5");
}

#[tokio::test]
async fn rename_validates_title() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    let rename = |t: String| {
        let pool = pool.clone();
        async move { inner_rename_note(n.id, &t, &pool).await }
    };
    assert_eq!(err_msg(rename("".into()).await), "Title is required");
    assert_eq!(err_msg(rename("  \t ".into()).await), "Title is required");
    assert_eq!(err_msg(rename("x".repeat(201)).await), "Title is too long");
    // 200 multi-byte chars are fine (limit counts chars, not bytes)
    let long = "å".repeat(200);
    assert_eq!(rename(long.clone()).await.unwrap().note.title, long);
    for bad in ["a[b", "a]b", "a|b", "#tag", "a`b"] {
        assert_eq!(
            err_msg(rename(bad.into()).await),
            "Title can't contain [ ] | # or `",
            "{bad}"
        );
    }
    let ok = rename("  Meeting notes 🎉  ".into()).await.unwrap().note;
    assert_eq!(ok.title, "Meeting notes 🎉");
}

#[tokio::test]
async fn rename_rejects_case_insensitive_duplicates_including_non_ascii() {
    let pool = crate::test_db().await;
    note_titled("Åsa", &pool).await;
    note_titled("Plan", &pool).await;
    let n = inner_create_note(None, &pool).await.unwrap();

    assert_eq!(
        err_msg(inner_rename_note(n.id, "åsa", &pool).await),
        "A note named \"åsa\" already exists"
    );
    assert_eq!(
        err_msg(inner_rename_note(n.id, " PLAN ", &pool).await),
        "A note named \"PLAN\" already exists"
    );
    assert_eq!(titles(&pool).await.len(), 3);
}

#[tokio::test]
async fn rename_to_own_title_with_case_change_succeeds() {
    let pool = crate::test_db().await;
    let n = note_titled("åsa", &pool).await;
    set_updated_at(n.id, OLD, &pool).await;

    let same = inner_rename_note(n.id, "åsa", &pool).await.unwrap().note;
    assert_eq!(same.updated_at, OLD, "unchanged title must not bump");

    let renamed = inner_rename_note(n.id, "Åsa", &pool).await.unwrap().note;
    assert_eq!(renamed.title, "Åsa");
    assert_ne!(renamed.updated_at, OLD, "title change bumps UpdatedAt");
}

#[tokio::test]
async fn unique_violation_race_maps_to_duplicate_message() {
    let pool = crate::test_db().await;
    let a = note_titled("Plan", &pool).await;
    let b = inner_create_note(None, &pool).await.unwrap();

    // Skip the Rust-side check, as a concurrent writer would: the index catches it.
    assert_eq!(
        err_msg(store_title(b.id, &b.title, "plan", &pool).await),
        "A note named \"plan\" already exists"
    );
    assert_eq!(
        err_msg(insert_note("PLAN", None, &pool).await),
        "A note named \"PLAN\" already exists"
    );
    assert_eq!(inner_get_note(a.id, &pool).await.unwrap().title, "Plan");
}

#[tokio::test]
async fn update_body_bumps_updated_at_and_returns_excerpt() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    set_updated_at(n.id, OLD, &pool).await;

    let s = inner_update_note_body(n.id, "\n\n  # Hello *world*\nmore", &pool)
        .await
        .unwrap();
    assert_ne!(s.updated_at, OLD);
    assert_eq!(s.excerpt, "Hello *world*");
    assert_eq!(s.title, "Untitled");
    assert_eq!(
        inner_get_note(n.id, &pool).await.unwrap().body,
        "\n\n  # Hello *world*\nmore"
    );
}

#[tokio::test]
async fn identical_body_leaves_updated_at() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    inner_update_note_body(n.id, "same", &pool).await.unwrap();
    set_updated_at(n.id, OLD, &pool).await;

    let s = inner_update_note_body(n.id, "same", &pool).await.unwrap();
    assert_eq!(s.updated_at, OLD);
    assert_eq!(s.excerpt, "same");
}

#[tokio::test]
async fn pinning_does_not_bump_updated_at() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    set_updated_at(n.id, OLD, &pool).await;

    let s = inner_set_note_pinned(n.id, true, &pool).await.unwrap();
    assert!(s.pinned);
    assert_eq!(s.updated_at, OLD);
    let s = inner_set_note_pinned(n.id, false, &pool).await.unwrap();
    assert!(!s.pinned);
    assert_eq!(s.updated_at, OLD);
}

#[tokio::test]
async fn list_orders_pinned_then_position_then_id() {
    let pool = crate::test_db().await;
    let a = note_titled("a", &pool).await;
    let b = note_titled("b", &pool).await;
    let c = note_titled("c", &pool).await;
    let d = note_titled("d", &pool).await;
    // Update times don't matter; new notes go on top, pinning to the pinned group.
    set_updated_at(b.id, "2026-03-01T00:00:00.000", &pool).await;
    inner_set_note_pinned(a.id, true, &pool).await.unwrap();
    assert_eq!(titles(&pool).await, vec!["a", "d", "c", "b"]);
    let list = inner_list_notes(&pool).await.unwrap();
    assert!(list[0].pinned);

    // Equal positions fall back to id.
    sqlx::query("UPDATE notes SET Position = 5 WHERE id IN (?, ?)")
        .bind(c.id)
        .bind(d.id)
        .execute(&pool)
        .await
        .unwrap();
    assert_eq!(titles(&pool).await, vec!["a", "b", "c", "d"]);
}

#[tokio::test]
async fn missing_note_reports_not_found() {
    let pool = crate::test_db().await;
    let nf = "Note not found";
    assert_eq!(err_msg(inner_get_note(42, &pool).await), nf);
    assert_eq!(err_msg(inner_rename_note(42, "x", &pool).await), nf);
    assert_eq!(err_msg(inner_update_note_body(42, "x", &pool).await), nf);
    assert_eq!(err_msg(inner_set_note_pinned(42, true, &pool).await), nf);
    assert_eq!(err_msg(inner_delete_note(42, &pool).await), nf);
}

#[tokio::test]
async fn delete_removes_note() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    inner_delete_note(n.id, &pool).await.unwrap();
    assert!(inner_list_notes(&pool).await.unwrap().is_empty());
}

#[test]
fn excerpt_skips_blank_fence_and_delimiter_lines() {
    assert_eq!(excerpt("", ""), "");
    assert_eq!(excerpt("\n  \n\t\n", ""), "");
    assert_eq!(excerpt("\n\nfirst\nsecond", ""), "first");
    assert_eq!(excerpt("```rust\nlet x = 1;\n```", ""), "let x = 1;");
    assert_eq!(excerpt("~~~\ncode\n~~~", ""), "code");
    assert_eq!(excerpt("|---|:-:|\n| a | b |", ""), "a | b");
    assert_eq!(excerpt("---\nafter rule", ""), "after rule");
}

#[test]
fn excerpt_skips_callout_markers() {
    assert_eq!(excerpt("> [!note]\n> Body line", ""), "Body line");
    assert_eq!(excerpt("> [!note] The title\n> Body", ""), "The title");
    assert_eq!(excerpt("> [!FOO]-\n> \n> - item", ""), "item");
    assert_eq!(excerpt("- > [!tip]\n  > in a list", ""), "in a list");
    assert_eq!(excerpt("> > [!tip]\n> > nested", ""), "nested");
    assert_eq!(excerpt("> [!note]\n\nafter", ""), "after");
    assert_eq!(excerpt("---\na: b\n---\n> [!note]\n> Body", ""), "Body");
    assert_eq!(excerpt("> \\[!note] kept", ""), "\\[!note] kept");
    assert_eq!(excerpt("> first\n> [!note]", ""), "first");
    assert_eq!(excerpt("```\n> [!note]\n```", ""), "[!note]");
    assert_eq!(excerpt("[!note] no quote", ""), "[!note] no quote");
}

#[test]
fn excerpt_strips_leading_markers() {
    assert_eq!(excerpt("# Heading", ""), "Heading");
    assert_eq!(excerpt("###### Deep", ""), "Deep");
    assert_eq!(excerpt("#tag stays", ""), "#tag stays");
    assert_eq!(excerpt("> quoted", ""), "quoted");
    assert_eq!(excerpt("> > nested", ""), "nested");
    assert_eq!(excerpt("- item", ""), "item");
    assert_eq!(excerpt("* item", ""), "item");
    assert_eq!(excerpt("+ item", ""), "item");
    assert_eq!(excerpt("1. first", ""), "first");
    assert_eq!(excerpt("12) twelfth", ""), "twelfth");
    assert_eq!(excerpt("- [ ] todo", ""), "todo");
    assert_eq!(excerpt("- [x] done", ""), "done");
    assert_eq!(excerpt("> - [X] quoted task", ""), "quoted task");
    assert_eq!(excerpt("| Name | Age |", ""), "Name | Age");
    assert_eq!(
        excerpt("-\n#\n> \nreal", ""),
        "real",
        "marker-only lines skip"
    );
    assert_eq!(excerpt("2024 was a year", ""), "2024 was a year");
    assert_eq!(excerpt("-dash text", ""), "-dash text");
}

#[test]
fn excerpt_skips_leading_heading_that_repeats_the_title() {
    assert_eq!(
        excerpt("# Project kickoff\nNotes here", "Project kickoff"),
        "Notes here"
    );
    assert_eq!(
        excerpt("# project KICKOFF\nNotes", "Project kickoff"),
        "Notes"
    );
    assert_eq!(
        excerpt("Kickoff\n===\nBody", "Kickoff"),
        "Body",
        "setext H1"
    );
    assert_eq!(
        excerpt("Kickoff\n---\nBody", "Kickoff"),
        "Body",
        "setext H2"
    );
    assert_eq!(
        excerpt("# Other\nBody", "Kickoff"),
        "Other",
        "different heading kept"
    );
    assert_eq!(
        excerpt("Kickoff\nBody", "Kickoff"),
        "Kickoff",
        "plain line kept"
    );
    assert_eq!(
        excerpt("Intro\n# Kickoff", "Kickoff"),
        "Intro",
        "only the first line"
    );
    assert_eq!(excerpt("# Kickoff", "Kickoff"), "", "heading only");
}

#[test]
fn excerpt_truncates_at_120_chars_on_char_boundary() {
    let ascii = "a".repeat(200);
    assert_eq!(excerpt(&ascii, ""), "a".repeat(120));
    let multi = "å🎉".repeat(100); // multi-byte chars around the cut
    let e = excerpt(&multi, "");
    assert_eq!(e.chars().count(), 120);
    assert_eq!(e, "å🎉".repeat(60));
    let short = "é".repeat(120);
    assert_eq!(excerpt(&short, ""), short);
}

async fn note_with(title: &str, body: &str, pool: &Pool<Sqlite>) -> i64 {
    let n = note_titled(title, pool).await;
    inner_update_note_body(n.id, body, pool).await.unwrap();
    n.id
}

async fn hit_ids(query: &str, pool: &Pool<Sqlite>) -> Vec<i64> {
    inner_search_notes(query, None, pool)
        .await
        .unwrap()
        .into_iter()
        .map(|h| h.note.id)
        .collect()
}

// ── Link index ────────────────────────────────────────────────────────────

async fn refs_of(id: i64, pool: &Pool<Sqlite>) -> Vec<(String, String)> {
    sqlx::query_as("SELECT Kind, Target FROM note_refs WHERE NoteId = ? ORDER BY Kind, Target")
        .bind(id)
        .fetch_all(pool)
        .await
        .unwrap()
}

fn rows(pairs: &[(&str, &str)]) -> Vec<(String, String)> {
    pairs
        .iter()
        .map(|(k, t)| (k.to_string(), t.to_string()))
        .collect()
}

#[tokio::test]
async fn saving_a_body_updates_its_refs_and_delete_cascades() {
    let pool = crate::test_db().await;
    let id = note_with(
        "Refs",
        "#Acme #acme/web [[Plan]] [[plan|again]] `#code` #acme",
        &pool,
    )
    .await;
    assert_eq!(
        refs_of(id, &pool).await,
        rows(&[("link", "plan"), ("tag", "acme"), ("tag", "acme/web")])
    );

    inner_update_note_body(id, "only #other", &pool)
        .await
        .unwrap();
    assert_eq!(refs_of(id, &pool).await, rows(&[("tag", "other")]));
    inner_rename_note(id, "Renamed", &pool).await.unwrap();
    assert_eq!(refs_of(id, &pool).await, rows(&[("tag", "other")]));

    inner_delete_note(id, &pool).await.unwrap();
    let (left,): (i64,) = sqlx::query_as("SELECT COUNT(*) FROM note_refs")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(left, 0, "refs cascade with the note");
}

#[tokio::test]
async fn rebuild_restores_both_indexes() {
    let pool = crate::test_db().await;
    let id = note_with("Kept", "searchable #tag [[Other]]", &pool).await;
    sqlx::raw_sql("DELETE FROM notes_fts; DELETE FROM note_refs;")
        .execute(&pool)
        .await
        .unwrap();
    inner_rebuild_search_index(&pool).await.unwrap();
    assert_eq!(hit_ids("searchable", &pool).await, vec![id]);
    assert_eq!(
        refs_of(id, &pool).await,
        rows(&[("link", "other"), ("tag", "tag")])
    );
    let version: String = sqlx::query_scalar("SELECT Value FROM app_settings WHERE Key = ?")
        .bind(NOTE_REFS_VERSION_KEY)
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(version, NOTE_REFS_VERSION);
}

// ── Rename rewriting ──────────────────────────────────────────────────────

async fn body_of(id: i64, pool: &Pool<Sqlite>) -> String {
    inner_get_note(id, pool).await.unwrap().body
}

#[tokio::test]
async fn rename_rewrites_links_in_all_notes_but_not_in_code() {
    let pool = crate::test_db().await;
    let target = note_with("Old plan", "self [[old plan]]", &pool).await;
    let a = note_with(
        "A",
        "[[Old plan]] and [[old PLAN|the plan]] `[[Old plan]]`\n\n```\n[[Old plan]]\n```\n[[Old planning]]",
        &pool,
    )
    .await;
    let b = note_with("B", "[[Other]]", &pool).await;
    for id in [target, a, b] {
        set_updated_at(id, OLD, &pool).await;
    }

    let renamed = inner_rename_note(target, "New plan", &pool).await.unwrap();
    assert_eq!(renamed.note.title, "New plan");
    assert_eq!(renamed.rewritten_ids, vec![target, a]);
    assert_eq!(
        body_of(a, &pool).await,
        "[[New plan]] and [[New plan|the plan]] `[[Old plan]]`\n\n```\n[[Old plan]]\n```\n[[Old planning]]"
    );
    assert_eq!(body_of(target, &pool).await, "self [[New plan]]");
    assert_eq!(body_of(b, &pool).await, "[[Other]]");
    let a_note = inner_get_note(a, &pool).await.unwrap();
    assert_eq!(a_note.updated_at, OLD, "a rewrite is not a user edit");
    // refs and search follow the rewrite
    assert_eq!(
        refs_of(a, &pool).await,
        rows(&[("link", "new plan"), ("link", "old planning")])
    );
    let backlinks = inner_list_backlinks(target, &pool).await.unwrap();
    assert_eq!(backlinks.iter().map(|l| l.id).collect::<Vec<_>>(), vec![a]);
    assert_eq!(hit_ids("the plan", &pool).await, vec![a]);

    // A case-only rename still rewrites; an unchanged title rewrites nothing.
    let recased = inner_rename_note(target, "new Plan", &pool).await.unwrap();
    assert_eq!(recased.rewritten_ids, vec![target, a]);
    assert!(body_of(a, &pool)
        .await
        .starts_with("[[new Plan]] and [[new Plan|the plan]]"));
    let same = inner_rename_note(target, "new Plan", &pool).await.unwrap();
    assert!(same.rewritten_ids.is_empty());
}

#[tokio::test]
async fn failed_rename_rewrites_nothing() {
    let pool = crate::test_db().await;
    let target = note_with("Old", "", &pool).await;
    let a = note_with("A", "[[Old]]", &pool).await;
    let b = note_titled("Taken", &pool).await;
    // Past the Rust-side check, the unique index rejects the title: nothing is written.
    assert!(store_title(target, "Old", "taken", &pool).await.is_err());
    assert_eq!(body_of(a, &pool).await, "[[Old]]");
    assert_eq!(inner_get_note(b.id, &pool).await.unwrap().title, "Taken");
}

#[test]
fn excerpt_skips_frontmatter() {
    assert_eq!(excerpt("---\ntags: [a]\n---\n\nBody line", ""), "Body line");
    assert_eq!(excerpt("---\nno close", ""), "no close");
}

// ── Semantic index hooks ──────────────────────────────────────────────────

#[tokio::test]
async fn note_writes_queue_for_the_semantic_index() {
    let pool = crate::test_db().await;
    let (state, _) = crate::semantic::index::tests::ready_state(&pool).await;

    let a = create_note_and_queue(None, &pool, &state).await.unwrap();
    let b = create_note_titled_and_queue("Old plan", None, &pool, &state)
        .await
        .unwrap();
    assert_eq!(state.queued(), vec![a.id, b.id], "create");
    state.drain(&pool).await;

    update_note_body_and_queue(a.id, "See [[Old plan]].", &pool, &state)
        .await
        .unwrap();
    assert_eq!(state.queued(), vec![a.id], "body update");
    state.drain(&pool).await;

    // Rename queues the note and the notes whose links were rewritten.
    rename_note_and_queue(b.id, "New plan", &pool, &state)
        .await
        .unwrap();
    assert_eq!(state.queued(), vec![b.id, a.id], "rename + link rewrite");

    // A failed write queues nothing.
    state.drain(&pool).await;
    assert!(update_note_body_and_queue(999, "x", &pool, &state)
        .await
        .is_err());
    assert!(state.queued().is_empty());
}

#[tokio::test]
async fn note_delete_evicts_cached_vectors_and_queue_entry() {
    let pool = crate::test_db().await;
    let (state, _) = crate::semantic::index::tests::ready_state(&pool).await;
    let a = create_note_and_queue(None, &pool, &state).await.unwrap();
    let b = create_note_and_queue(None, &pool, &state).await.unwrap();
    state.drain(&pool).await;
    assert_eq!(state.indexed_notes(), 2);

    delete_note_and_evict(a.id, &pool, &state).await.unwrap();
    assert_eq!(state.indexed_notes(), 1);
    // Queued then deleted: the queue entry goes too.
    state.enqueue([b.id]);
    delete_note_and_evict(b.id, &pool, &state).await.unwrap();
    assert_eq!(state.indexed_notes(), 0);
    assert!(state.queued().is_empty());
    let rows: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM note_embeddings")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(rows, 0, "cascade");
}

#[tokio::test]
async fn tag_rename_catch_up_queues_all_notes_and_only_logs_failures() {
    let pool = crate::test_db().await;
    let a = note_with("A", "#acme", &pool).await;
    let b = note_with("B", "plain", &pool).await;
    let off = SemanticState::new("/nonexistent".into());
    queue_all_after_tag_rename(&pool, &off).await;
    assert!(off.queued().is_empty(), "disabled: nothing queued");

    let (state, _) = crate::semantic::index::tests::ready_state(&pool).await;
    queue_all_after_tag_rename(&pool, &state).await;
    let mut queued = state.queued();
    queued.sort();
    assert_eq!(queued, vec![a, b]);

    // The query fails (closed pool): logged, no panic, nothing queued.
    let (state, _) = crate::semantic::index::tests::ready_state(&pool).await;
    pool.close().await;
    queue_all_after_tag_rename(&pool, &state).await;
    assert!(state.queued().is_empty());
}

// ── JSON notes ────────────────────────────────────────────────────────────

async fn fts_body(id: i64, pool: &Pool<Sqlite>) -> String {
    sqlx::query_scalar("SELECT Body FROM notes_fts WHERE rowid = ?")
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
}

async fn embedding_rows(id: i64, pool: &Pool<Sqlite>) -> i64 {
    sqlx::query_scalar("SELECT COUNT(*) FROM note_embeddings WHERE NoteId = ?")
        .bind(id)
        .fetch_one(pool)
        .await
        .unwrap()
}

const JSON_BODY: &str = "{\"q\": \"zebracorn #jsontag [[Target]]\"}";

#[tokio::test]
async fn new_notes_are_markdown_and_set_kind_validates() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    assert_eq!(n.kind, "markdown");
    assert_eq!(
        err_msg(inner_set_note_kind(n.id, "yaml", None, &pool).await),
        "Unknown note kind \"yaml\""
    );
    assert_eq!(
        err_msg(inner_set_note_kind(999, "json", None, &pool).await),
        "Note not found"
    );
    let s = inner_set_note_kind(n.id, "json", None, &pool)
        .await
        .unwrap();
    assert_eq!(s.kind, "json");
    assert_eq!(inner_get_note(n.id, &pool).await.unwrap().kind, "json");
    assert_eq!(
        inner_set_note_kind(n.id, "markdown", None, &pool)
            .await
            .unwrap()
            .kind,
        "markdown"
    );
}

#[tokio::test]
async fn switching_never_converts_the_body_and_only_a_new_body_bumps_updated_at() {
    let pool = crate::test_db().await;
    let id = note_with("Data", "not json at all", &pool).await;
    set_updated_at(id, OLD, &pool).await;
    inner_set_note_kind(id, "json", None, &pool).await.unwrap();
    let n = inner_get_note(id, &pool).await.unwrap();
    assert_eq!(
        (n.body.as_str(), n.updated_at.as_str()),
        ("not json at all", OLD)
    );

    // The pending body is stored with the switch.
    let s = inner_set_note_kind(id, "markdown", Some("[1, 2]"), &pool)
        .await
        .unwrap();
    assert_ne!(s.updated_at, OLD);
    assert_eq!(inner_get_note(id, &pool).await.unwrap().body, "[1, 2]");
}

#[tokio::test]
async fn json_limit_is_5_mb_in_bytes_and_markdown_has_none() {
    let pool = crate::test_db().await;
    let id = note_titled("Big", &pool).await.id;
    let exact = "x".repeat(MAX_JSON_BYTES);
    let over = "x".repeat(MAX_JSON_BYTES + 1);
    // Multi-byte: fewer characters than the limit, more bytes.
    let multibyte = "å".repeat(MAX_JSON_BYTES / 2 + 1);
    assert!(multibyte.chars().count() < MAX_JSON_BYTES);

    // Markdown: no limit.
    inner_update_note_body(id, &over, &pool).await.unwrap();
    // Switching an oversized note to JSON fails and changes nothing.
    assert_eq!(
        err_msg(inner_set_note_kind(id, "json", None, &pool).await),
        JSON_TOO_LARGE
    );
    assert_eq!(inner_get_note(id, &pool).await.unwrap().kind, "markdown");
    assert_eq!(
        err_msg(inner_set_note_kind(id, "json", Some(&multibyte), &pool).await),
        JSON_TOO_LARGE
    );
    assert_eq!(inner_get_note(id, &pool).await.unwrap().body, over);

    // Exactly 5 MB is allowed, as a pending body and as a save.
    inner_set_note_kind(id, "json", Some(&exact), &pool)
        .await
        .unwrap();
    set_updated_at(id, OLD, &pool).await;
    assert_eq!(
        err_msg(inner_update_note_body(id, &over, &pool).await),
        JSON_TOO_LARGE
    );
    assert_eq!(
        err_msg(inner_update_note_body(id, &multibyte, &pool).await),
        JSON_TOO_LARGE
    );
    let n = inner_get_note(id, &pool).await.unwrap();
    assert_eq!((n.body.len(), n.updated_at.as_str()), (MAX_JSON_BYTES, OLD));
    inner_update_note_body(id, "[]", &pool).await.unwrap();
    inner_update_note_body(id, &exact, &pool).await.unwrap();
    assert_eq!(
        err_msg(inner_update_note_body(999, &over, &pool).await),
        "Note not found"
    );

    // An oversized JSON note (restore) can switch to markdown with its pending body.
    sqlx::query("UPDATE notes SET Body = ? WHERE id = ?")
        .bind(&over)
        .bind(id)
        .execute(&pool)
        .await
        .unwrap();
    let s = inner_set_note_kind(id, "markdown", Some(&format!("{over}y")), &pool)
        .await
        .unwrap();
    assert_eq!(s.kind, "markdown");
}

#[tokio::test]
async fn json_notes_are_title_only_without_refs_and_switching_back_restores_both() {
    let pool = crate::test_db().await;
    let target = note_titled("Target", &pool).await.id;
    let id = note_with("Payload", JSON_BODY, &pool).await;
    assert_eq!(hit_ids("zebracorn", &pool).await, vec![id]);
    assert_eq!(refs_of(id, &pool).await.len(), 2);

    inner_set_note_kind(id, "json", None, &pool).await.unwrap();
    assert!(
        hit_ids("zebracorn", &pool).await.is_empty(),
        "body not indexed"
    );
    assert!(hit_ids("#jsontag", &pool).await.is_empty());
    assert_eq!(hit_ids("payload", &pool).await, vec![id], "title still is");
    assert_eq!(fts_body(id, &pool).await, "");
    assert!(refs_of(id, &pool).await.is_empty());
    assert!(inner_list_backlinks(target, &pool)
        .await
        .unwrap()
        .is_empty());

    // Saving a JSON body keeps it out too.
    inner_update_note_body(id, "{\"q\": \"quokka #other [[Target]]\"}", &pool)
        .await
        .unwrap();
    assert!(hit_ids("quokka", &pool).await.is_empty());
    assert!(refs_of(id, &pool).await.is_empty());
    let hits = inner_search_notes("payload", None, &pool).await.unwrap();
    assert_eq!(hits[0].note.excerpt, "");
    assert_eq!(hits[0].note.kind, "json");

    // Rebuilds keep it title-only.
    let mut conn = pool.acquire().await.unwrap();
    rebuild_index(&mut conn).await.unwrap();
    rebuild_refs(&mut conn).await.unwrap();
    drop(conn);
    inner_rebuild_search_index(&pool).await.unwrap();
    assert_eq!(fts_body(id, &pool).await, "");
    assert!(refs_of(id, &pool).await.is_empty());
    assert_eq!(hit_ids("payload", &pool).await, vec![id]);

    // Back to markdown: body and refs indexed again.
    inner_set_note_kind(id, "markdown", None, &pool)
        .await
        .unwrap();
    assert_eq!(hit_ids("quokka", &pool).await, vec![id]);
    assert_eq!(
        refs_of(id, &pool).await,
        rows(&[("link", "target"), ("tag", "other")])
    );
    assert_eq!(inner_list_backlinks(target, &pool).await.unwrap().len(), 1);
}

#[tokio::test]
async fn renames_never_rewrite_json_bodies_and_links_still_reach_json_notes() {
    let pool = crate::test_db().await;
    let linker = note_with("Linker", "see [[Data]]", &pool).await;
    let data = note_with("Data", "{\"see\": \"[[Data]] [[Linker]]\"}", &pool).await;
    inner_set_note_kind(data, "json", None, &pool)
        .await
        .unwrap();

    // Renaming the JSON note retargets markdown links to it, not its own body.
    let renamed = inner_rename_note(data, "Dataset", &pool).await.unwrap();
    assert_eq!(renamed.rewritten_ids, vec![linker]);
    assert_eq!(body_of(linker, &pool).await, "see [[Dataset]]");
    assert_eq!(
        body_of(data, &pool).await,
        "{\"see\": \"[[Data]] [[Linker]]\"}"
    );
    assert_eq!(fts_body(data, &pool).await, "");
    assert!(refs_of(data, &pool).await.is_empty());
    // The new title is indexed (the linker's rewritten body matches too).
    assert_eq!(hit_ids("dataset", &pool).await, vec![data, linker]);
    // Backlinks to the JSON note come from markdown notes.
    let backlinks = inner_list_backlinks(data, &pool).await.unwrap();
    assert_eq!(
        backlinks.iter().map(|b| b.id).collect::<Vec<_>>(),
        vec![linker]
    );

    // Renaming a note a JSON body mentions leaves that body alone.
    let renamed = inner_rename_note(linker, "Linker 2", &pool).await.unwrap();
    assert!(renamed.rewritten_ids.is_empty());
    assert_eq!(
        body_of(data, &pool).await,
        "{\"see\": \"[[Data]] [[Linker]]\"}"
    );
}

#[tokio::test]
async fn list_has_no_json_excerpt_and_get_returns_the_full_body() {
    let pool = crate::test_db().await;
    let md = note_with("Md", "first line", &pool).await;
    let js = note_with("Js", "{\"first\": \"line\"}", &pool).await;
    inner_set_note_kind(js, "json", None, &pool).await.unwrap();
    let list = inner_list_notes(&pool).await.unwrap();
    let by_id = |id: i64| list.iter().find(|n| n.id == id).unwrap().clone();
    assert_eq!(
        (by_id(md).excerpt.as_str(), by_id(md).kind.as_str()),
        ("first line", "markdown")
    );
    assert_eq!(
        (by_id(js).excerpt.as_str(), by_id(js).kind.as_str()),
        ("", "json")
    );
    assert!(SELECT_NOTE_LIST.contains("CASE WHEN Kind = 'json' THEN '' ELSE Body END"));
    assert!(
        !SELECT_NOTES.contains("CASE"),
        "get_note reads the whole body"
    );
    let full = inner_get_note(js, &pool).await.unwrap();
    assert_eq!(full.body, "{\"first\": \"line\"}");
    assert_eq!(
        NoteSummary::from(full).excerpt,
        "",
        "same rule for search and get"
    );
}

#[tokio::test]
async fn json_switch_deletes_embeddings_and_back_queues_the_note() {
    let pool = crate::test_db().await;
    let (state, fake) = crate::semantic::index::tests::ready_state(&pool).await;
    let id = note_with("Data", "plain words", &pool).await;
    state.enqueue([id]);
    state.drain(&pool).await;
    assert_eq!(
        (embedding_rows(id, &pool).await, state.indexed_notes()),
        (1, 1)
    );

    state.enqueue([id]);
    set_note_kind_and_queue(id, "json", None, &pool, &state)
        .await
        .unwrap();
    assert_eq!(
        embedding_rows(id, &pool).await,
        0,
        "rows deleted in the switch"
    );
    assert_eq!(state.indexed_notes(), 0, "evicted");
    assert!(state.queued().is_empty(), "queue entry dropped");

    // A JSON body save doesn't queue it; queued anyway, the worker skips it.
    update_note_body_and_queue(id, "{\"a\": 1}", &pool, &state)
        .await
        .unwrap();
    assert!(state.queued().is_empty());
    state.enqueue([id]);
    let before = fake.embedded().len();
    assert_eq!(
        state.process_note(id, &pool).await,
        Ok(crate::semantic::index::Outcome::Skipped)
    );
    state.drain(&pool).await;
    assert_eq!(fake.embedded().len(), before, "never embedded");
    assert_eq!(embedding_rows(id, &pool).await, 0);
    state.enqueue_all(&pool).await.unwrap();
    state.drain(&pool).await;
    assert_eq!(fake.embedded().len(), before);

    // A failed switch queues and evicts nothing.
    assert!(set_note_kind_and_queue(id, "nope", None, &pool, &state)
        .await
        .is_err());
    set_note_kind_and_queue(id, "markdown", None, &pool, &state)
        .await
        .unwrap();
    assert_eq!(state.queued(), vec![id]);
    state.drain(&pool).await;
    assert_eq!(embedding_rows(id, &pool).await, 1);
    assert_eq!(fake.embedded().last().unwrap(), "Data\n\n{\"a\": 1}");
}

// ── Timing (ignored): cargo test -p badger perf_ -- --ignored --nocapture --test-threads=1 ──

/// One ~50-line markdown section: headings, setext, lists, a table, code, #tags, [[links]].
fn perf_section(i: usize) -> String {
    format!(
        "## Section {i}\n\nNotes for sprint {i} with #planning and #team/backend, see [[Roadmap]] and [[Meeting {i}]].\n\
         Follow-up on #issue/{} and #task/{}; **bold**, *italic*, `code` and a [link](https://example.com/{i}).\n\n\
         Setext heading {i}\n==================\n\n- first bullet with #tag{i}\n- second bullet [[Design doc|the design]]\n\
         \x20 - nested bullet\n- [ ] open task\n- [x] done task\n\n1. one\n2. two\n3. three\n\n\
         | Name | Owner | Status |\n| :--- | :---: | ---: |\n| Item {i}a | Alice | **open** |\n| Item {i}b | Bob | `done` |\n\n\
         > A quote with #quoted-tag and [[Quoted note]].\n\n```js\nconst section = {i};\n// #not-a-tag [[not a link]]\n```\n\n\
         Smaller heading {i}\n------------------\n\nPlain paragraph text that wraps around a bit to make the line long enough.\n\
         An escaped \\#nottag.\n\n### Details\n\n- alpha\n- beta\n- gamma\n\nFinal paragraph with #misc and [[Unresolved page]].\n\n---\n\n",
        i % 5 + 1,
        i % 3 + 1
    )
}

/// A body of at least `lines` lines.
fn perf_body(lines: usize) -> String {
    let mut body = String::from("# Perf note\n\n");
    let mut i = 1;
    while body.lines().count() < lines {
        body.push_str(&perf_section(i));
        i += 1;
    }
    body
}

fn perf_report(name: &str, mut ms: Vec<f64>) {
    ms.sort_by(f64::total_cmp);
    let p = |q: f64| ms[((q * ms.len() as f64).ceil() as usize).clamp(1, ms.len()) - 1];
    println!(
        "{name}: n={} p50={:.2} ms p95={:.2} ms max={:.2} ms",
        ms.len(),
        p(0.5),
        p(0.95),
        ms[ms.len() - 1]
    );
}

#[tokio::test]
#[ignore = "timing; run with --ignored --nocapture"]
async fn perf_update_note_body_5000_lines() {
    let pool = crate::test_db().await;
    let mut body = perf_body(5000);
    println!("body: {} lines, {} bytes", body.lines().count(), body.len());
    let id = note_with("Perf", &body, &pool).await;
    let mut ms = Vec::new();
    for i in 0..30 {
        body.push(if i % 2 == 0 { 'x' } else { ' ' });
        let start = std::time::Instant::now();
        inner_update_note_body(id, &body, &pool).await.unwrap();
        ms.push(start.elapsed().as_secs_f64() * 1000.0);
    }
    perf_report("update_note_body (5,000 lines)", ms);
    assert_eq!(inner_get_note(id, &pool).await.unwrap().body, body);
}

#[tokio::test]
#[ignore = "timing; run with --ignored --nocapture"]
async fn perf_list_notes_2000_notes() {
    let pool = crate::test_db().await;
    let body = perf_body(50);
    let mut tx = pool.begin().await.unwrap();
    for i in 0..2000 {
        insert_note_in(&format!("Note {i}"), &body, KIND_MARKDOWN, None, &mut tx)
            .await
            .unwrap();
    }
    tx.commit().await.unwrap();
    println!("2,000 notes, {} bytes each", body.len());
    let mut ms = Vec::new();
    for _ in 0..20 {
        let start = std::time::Instant::now();
        let notes = inner_list_notes(&pool).await.unwrap();
        ms.push(start.elapsed().as_secs_f64() * 1000.0);
        assert_eq!(notes.len(), 2000);
    }
    perf_report("list_notes (2,000 notes)", ms);
}
