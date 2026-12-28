use super::*;
use crate::commands::notes::search::{semantic_snippet, SEMANTIC_SNIPPET_CHARS};

#[tokio::test]
async fn search_follows_create_rename_update_and_delete() {
    let pool = crate::test_db().await;
    let n = inner_create_note(None, &pool).await.unwrap();
    assert_eq!(hit_ids("untitled", &pool).await, vec![n.id]);

    inner_rename_note(n.id, "Kickoff", &pool).await.unwrap();
    assert!(hit_ids("untitled", &pool).await.is_empty());
    assert_eq!(hit_ids("kickoff", &pool).await, vec![n.id]);

    inner_update_note_body(n.id, "agenda: budget", &pool)
        .await
        .unwrap();
    assert_eq!(hit_ids("budget", &pool).await, vec![n.id]);
    inner_update_note_body(n.id, "agenda: hiring", &pool)
        .await
        .unwrap();
    assert!(hit_ids("budget", &pool).await.is_empty());
    assert_eq!(hit_ids("hiring", &pool).await, vec![n.id]);

    inner_delete_note(n.id, &pool).await.unwrap();
    assert!(hit_ids("kickoff", &pool).await.is_empty());
    let stats = inner_search_index_stats(&pool).await.unwrap();
    assert_eq!(stats.notes, 0);
}

#[tokio::test]
async fn search_matches_substrings_case_insensitively_but_keeps_diacritics() {
    let pool = crate::test_db().await;
    let a = note_with("Tidrapport", "Veckans TIMMAR", &pool).await;
    let b = note_with("Mötet", "det är bra", &pool).await;
    assert_eq!(hit_ids("rapport", &pool).await, vec![a]);
    assert_eq!(hit_ids("timmar", &pool).await, vec![a]);
    assert_eq!(hit_ids("möt", &pool).await, vec![b]);
    assert!(hit_ids("mot", &pool).await.is_empty(), "ö stays distinct");
    assert!(
        hit_ids("ar bra", &pool).await.is_empty(),
        "ä stays distinct"
    );
    assert_eq!(hit_ids("är bra", &pool).await, vec![b]);
}

#[tokio::test]
async fn search_ignores_markdown_syntax_and_link_urls() {
    let pool = crate::test_db().await;
    let id = note_with(
        "Links",
        "**bold** see [docs](https://secret.example.com/path) and `code here`",
        &pool,
    )
    .await;
    assert!(hit_ids("secret.example", &pool).await.is_empty());
    assert!(hit_ids("**bold", &pool).await.is_empty());
    assert_eq!(hit_ids("bold see docs", &pool).await, vec![id]);
    assert_eq!(hit_ids("code here", &pool).await, vec![id]);
}

#[tokio::test]
async fn search_requires_all_terms_and_treats_operators_as_text() {
    let pool = crate::test_db().await;
    let a = note_with("Alpha", "apples and pears", &pool).await;
    note_with("Beta", "apples only", &pool).await;
    assert_eq!(hit_ids("apples pears", &pool).await, vec![a]);
    for q in [
        "\"",
        "apples\"",
        "*",
        "-x",
        "OR",
        "pears OR",
        "(",
        "a:b",
        "NEAR(x y)",
        "%",
        "_",
    ] {
        inner_search_notes(q, None, &pool).await.unwrap();
    }
    assert!(
        hit_ids("apples OR beta", &pool).await.is_empty(),
        "OR is literal"
    );
    assert!(hit_ids("   ", &pool).await.is_empty());
    assert!(hit_ids("", &pool).await.is_empty());
}

#[tokio::test]
async fn short_terms_use_like_without_highlights() {
    let pool = crate::test_db().await;
    let body_hit = note_with("Zeta", "xy in body", &pool).await;
    let title_hit = note_with("Axy", "nothing", &pool).await;
    note_with("Other", "none", &pool).await;
    note_with("Pct", "100_0", &pool).await;
    let hits = inner_search_notes("xy", None, &pool).await.unwrap();
    let ids: Vec<i64> = hits.iter().map(|h| h.note.id).collect();
    assert_eq!(ids, vec![title_hit, body_hit], "title matches first");
    assert!(hits
        .iter()
        .all(|h| h.snippet.is_empty() && !h.title_marked.contains(HIT_START)));
    // `_` is literal, not a wildcard
    assert!(hit_ids("y_", &pool).await.is_empty());
    // Unicode case folding for short terms too
    let a = note_with("Ärende", "x", &pool).await;
    assert_eq!(hit_ids("är", &pool).await, vec![a]);
    assert_eq!(hit_ids("ÄR", &pool).await, vec![a]);
    // mixed: long term via MATCH, short term filters
    assert_eq!(hit_ids("body xy", &pool).await, vec![body_hit]);
    assert!(hit_ids("body qq", &pool).await.is_empty());
}

#[tokio::test]
async fn title_hits_rank_above_body_hits_and_are_highlighted() {
    let pool = crate::test_db().await;
    let body = note_with("Notes", "talked about the budget at length", &pool).await;
    let title = note_with("Budget", "numbers", &pool).await;
    let hits = inner_search_notes("budget", None, &pool).await.unwrap();
    assert_eq!(
        hits.iter().map(|h| h.note.id).collect::<Vec<_>>(),
        vec![title, body]
    );
    assert_eq!(hits[0].title_marked, "\u{2}Budget\u{3}");
    assert!(hits[0].snippet.is_empty(), "no body hit → no snippet");
    assert!(hits[1].snippet.contains("\u{2}budget\u{3}"));
    assert_eq!(hits[1].title_marked, "Notes");

    let limited = inner_search_notes("budget", Some(1), &pool).await.unwrap();
    assert_eq!(limited.len(), 1);
}

#[tokio::test]
async fn marker_chars_in_content_cannot_fake_highlights() {
    let pool = crate::test_db().await;
    let id = note_with("Plain", "fake \u{2}mark\u{3} text", &pool).await;
    let hits = inner_search_notes("text", None, &pool).await.unwrap();
    assert_eq!(hits[0].note.id, id);
    assert_eq!(hits[0].snippet.matches(HIT_START).count(), 1);
    assert!(hits[0].snippet.contains("fake mark \u{2}text\u{3}"));
}

#[tokio::test]
async fn hash_terms_filter_by_tag_including_nested() {
    let pool = crate::test_db().await;
    let acme = note_with("Acme notes", "budget #Acme", &pool).await;
    let web = note_with("Web", "budget #acme/web", &pool).await;
    let co = note_with("Acmeco", "budget #acmeco", &pool).await;
    let code = note_with("Code", "budget `#acme`", &pool).await;
    let mut ids = hit_ids("#acme", &pool).await;
    ids.sort();
    assert_eq!(ids, vec![acme, web], "nested, not partial or in code");
    assert_eq!(hit_ids("#ACME/web", &pool).await, vec![web]);
    assert_eq!(hit_ids("#acmeco", &pool).await, vec![co]);
    // AND with text terms (long via FTS, short in Rust) and other tags
    assert_eq!(hit_ids("#acme/web budget", &pool).await, vec![web]);
    assert_eq!(hit_ids("notes #acme", &pool).await, vec![acme]);
    assert_eq!(hit_ids("#acme we", &pool).await, vec![web]);
    assert!(hit_ids("#acme #acmeco", &pool).await.is_empty());
    assert!(hit_ids("#missing", &pool).await.is_empty());
    // `#` alone or digits only is text, not a tag
    assert!(hit_ids("#123", &pool).await.is_empty());
    let mut all_budget = hit_ids("budget", &pool).await;
    all_budget.sort();
    assert_eq!(all_budget, vec![acme, web, co, code]);
    let limited = inner_search_notes("#acme", Some(1), &pool).await.unwrap();
    assert_eq!(limited.len(), 1);
    assert!(limited[0].snippet.is_empty());
}

#[tokio::test]
async fn rebuild_restores_a_drifted_index_and_reports_stats() {
    let pool = crate::test_db().await;
    let id = note_with("Kept", "searchable words", &pool).await;
    sqlx::query("DELETE FROM notes_fts")
        .execute(&pool)
        .await
        .unwrap();
    assert!(hit_ids("searchable", &pool).await.is_empty());
    let stats = inner_rebuild_search_index(&pool).await.unwrap();
    assert_eq!(stats.notes, 1);
    assert!(stats.bytes > 0);
    assert_eq!(hit_ids("searchable", &pool).await, vec![id]);
}

// ── Hybrid search ─────────────────────────────────────────────────────────

/// Test embedder with known geometry: one axis per concept (Swedish and English words
/// alike); words outside every concept add nothing, so such texts embed to zero.
struct ConceptEmbedder;

const CONCEPTS: [&[&str]; 2] = [
    &["budget", "money", "pengar", "kostnad", "costs"],
    &["garden", "tomato", "trädgård", "tomater"],
];

impl crate::semantic::embedder::Embedder for ConceptEmbedder {
    fn model_id(&self) -> &str {
        "concepts"
    }
    fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>, String> {
        Ok(texts
            .iter()
            .map(|t| {
                let mut v = vec![0f32; CONCEPTS.len()];
                for w in t.split(|c: char| !c.is_alphanumeric()) {
                    let w = w.to_lowercase();
                    for (axis, words) in CONCEPTS.iter().enumerate() {
                        if words.contains(&w.as_str()) {
                            v[axis] += 1.0;
                        }
                    }
                }
                crate::semantic::embedder::l2_normalize(&mut v);
                v
            })
            .collect())
    }
    fn count_tokens(&self, t: &str) -> usize {
        t.split_whitespace().count()
    }
}

async fn semantic_ready(pool: &Pool<Sqlite>) -> SemanticState {
    let state = SemanticState::new("/nonexistent".into());
    state.set_enabled(true);
    state.set_embedder(Some(std::sync::Arc::new(ConceptEmbedder)));
    state.enqueue_all(pool).await.unwrap();
    state.drain(pool).await;
    state
}

async fn hybrid(q: &str, state: &SemanticState, pool: &Pool<Sqlite>) -> Vec<(i64, bool)> {
    inner_search_notes_hybrid(q, None, pool, state)
        .await
        .unwrap()
        .into_iter()
        .map(|h| (h.note.id, h.related))
        .collect()
}

#[tokio::test]
async fn hybrid_adds_semantic_only_hits_with_marker_and_chunk_snippet() {
    let pool = crate::test_db().await;
    let budget = note_with("Budget", "More money for travel next year.", &pool).await;
    note_with("Garden", "Plant tomato seedlings.", &pool).await;
    let state = semantic_ready(&pool).await;

    // "pengar" (Swedish) matches no word but the money concept.
    let hits = inner_search_notes_hybrid("pengar", None, &pool, &state)
        .await
        .unwrap();
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].note.id, budget);
    assert!(hits[0].related);
    assert_eq!(hits[0].snippet, "More money for travel next year.");
    assert_eq!(hits[0].title_marked, "Budget", "no highlight markers");
}

#[tokio::test]
async fn hybrid_fuses_with_rrf_keyword_and_semantic() {
    let pool = crate::test_db().await;
    // Keyword-only: "costs" as a word in a garden note (semantically garden-heavy).
    let mixed = note_with("Garden costs", "tomato tomato garden trädgård costs", &pool).await;
    // Both legs: keyword "costs" and the money concept.
    let both = note_with("Costs", "costs and money", &pool).await;
    // Semantic only.
    let sem = note_with("Budget", "money pengar", &pool).await;
    let state = semantic_ready(&pool).await;

    let keyword: Vec<i64> = hit_ids("costs", &pool).await;
    assert_eq!(keyword.len(), 2);
    let fused = hybrid("costs", &state, &pool).await;
    // `both` is in both lists → first; then the better single ranks.
    assert_eq!(fused[0], (both, false));
    assert_eq!(fused.len(), 3);
    assert!(fused.contains(&(sem, true)));
    assert!(fused.contains(&(mixed, false)));
}

#[tokio::test]
async fn hybrid_excludes_hits_below_the_fixed_floor_in_small_indexes() {
    let pool = crate::test_db().await;
    let pure = note_with("Money", "money", &pool).await;
    // Half money, half garden: cosine ≈ 0.71 with a money query, under the floor.
    note_with("Mixed", "pengar tomater", &pool).await;
    let state = semantic_ready(&pool).await;
    assert!(crate::semantic::fusion::FIXED_FLOOR > 0.71);
    assert_eq!(hybrid("kostnad", &state, &pool).await, vec![(pure, true)]);
}

/// A note with `money` money words and `garden` garden words (neutral title): its
/// cosine with a money query is money / sqrt(money² + garden²).
async fn concept_note(money: usize, garden: usize, pool: &Pool<Sqlite>) -> i64 {
    concept_note_with(money, garden, "", pool).await
}

async fn concept_note_with(money: usize, garden: usize, extra: &str, pool: &Pool<Sqlite>) -> i64 {
    let body = format!(
        "{}{}{extra}",
        "money ".repeat(money),
        "tomato ".repeat(garden)
    );
    let (count,): (i64,) = sqlx::query_as("SELECT COUNT(*) FROM notes")
        .fetch_one(pool)
        .await
        .unwrap();
    note_with(&format!("Note {count}"), body.trim(), pool).await
}

fn sorted(mut hits: Vec<(i64, bool)>) -> Vec<(i64, bool)> {
    hits.sort();
    hits
}

#[tokio::test]
async fn hybrid_floor_is_relative_to_the_median_with_an_absolute_minimum() {
    use crate::semantic::fusion::{ABSOLUTE_FLOOR, FIXED_FLOOR, MARGIN};
    let pool = crate::test_db().await;
    for _ in 0..8 {
        concept_note(0, 1, &pool).await; // 0.0
    }
    let a = concept_note(3, 2, &pool).await; // 0.832
    let b = concept_note(4, 3, &pool).await; // 0.800
    let c = concept_note(5, 4, &pool).await; // 0.781
    concept_note(7, 6, &pool).await; // 0.759
    let state = semantic_ready(&pool).await;
    // Median 0 → the absolute floor decides; it keeps notes the fixed floor would drop.
    assert!(MARGIN < ABSOLUTE_FLOOR && ABSOLUTE_FLOOR > 0.7593 && ABSOLUTE_FLOOR <= 0.78);
    assert!(FIXED_FLOOR > 0.80);
    assert_eq!(
        sorted(hybrid("kostnad", &state, &pool).await),
        vec![(a, true), (b, true), (c, true)]
    );
}

#[tokio::test]
async fn hybrid_floor_rises_with_the_median() {
    use crate::semantic::fusion::{FIXED_FLOOR, MARGIN};
    let pool = crate::test_db().await;
    for _ in 0..8 {
        concept_note(2, 1, &pool).await; // 0.894, above the fixed floor
    }
    let x = concept_note(5, 1, &pool).await; // 0.981
    let y = concept_note(1, 0, &pool).await; // 1.0
    let state = semantic_ready(&pool).await;
    // Median 0.894: only notes clearly above the typical note pass.
    assert!(0.894 > FIXED_FLOOR && 0.8945 + MARGIN < 0.98);
    assert_eq!(
        sorted(hybrid("kostnad", &state, &pool).await),
        vec![(x, true), (y, true)]
    );
}

#[tokio::test]
async fn hybrid_uses_the_fixed_floor_below_eight_indexed_notes() {
    use crate::semantic::fusion::{ABSOLUTE_FLOOR, FIXED_FLOOR, MIN_NOTES_FOR_RELATIVE};
    assert_eq!(MIN_NOTES_FOR_RELATIVE, 8);
    assert!(ABSOLUTE_FLOOR <= 0.80 && FIXED_FLOOR > 0.80);
    let pool = crate::test_db().await;
    for _ in 0..5 {
        concept_note(0, 1, &pool).await; // 0.0
    }
    let a = concept_note(2, 1, &pool).await; // 0.894
    let b = concept_note(4, 3, &pool).await; // 0.800
    let state = semantic_ready(&pool).await;
    assert_eq!(hybrid("kostnad", &state, &pool).await, vec![(a, true)]);

    // An eighth note switches to the relative rule (median 0 → absolute floor).
    concept_note(0, 1, &pool).await;
    let state = semantic_ready(&pool).await;
    assert_eq!(
        sorted(hybrid("kostnad", &state, &pool).await),
        vec![(a, true), (b, true)]
    );
}

#[tokio::test]
async fn hybrid_takes_the_median_before_the_tag_filter() {
    use crate::semantic::fusion::{FIXED_FLOOR, MARGIN};
    let pool = crate::test_db().await;
    for _ in 0..7 {
        concept_note(2, 1, &pool).await; // 0.894, untagged
    }
    concept_note_with(5, 2, " #work", &pool).await; // 0.928, under median + margin
    let top = concept_note_with(1, 0, " #work", &pool).await; // 1.0
    let state = semantic_ready(&pool).await;
    // Over the two tagged notes alone the fixed floor would keep both; over all nine
    // the median is 0.894, so only the top note passes.
    assert!(0.928 > FIXED_FLOOR && 0.8944 + MARGIN > 0.929);
    assert_eq!(
        hybrid("#work kostnad", &state, &pool).await,
        vec![(top, true)]
    );
}

#[tokio::test]
async fn hybrid_skips_semantic_leg_for_short_and_tag_only_queries() {
    let pool = crate::test_db().await;
    note_with("Budget", "money #work", &pool).await;
    note_with("Plan", "pengar", &pool).await;
    let state = semantic_ready(&pool).await;
    for q in ["mon", "#work", "#work mon", "pen"] {
        let keyword = inner_search_notes(q, None, &pool).await.unwrap();
        let hybrid = inner_search_notes_hybrid(q, None, &pool, &state)
            .await
            .unwrap();
        assert_eq!(hybrid, keyword, "query {q:?}");
        assert!(hybrid.iter().all(|h| !h.related));
    }
}

#[tokio::test]
async fn hybrid_tag_terms_filter_semantic_hits() {
    let pool = crate::test_db().await;
    let tagged = note_with("Budget", "money #work", &pool).await;
    let nested = note_with("Costs", "kostnad #work/acme", &pool).await;
    note_with("Private", "pengar", &pool).await;
    let state = semantic_ready(&pool).await;
    let mut hits = hybrid("#work pengar", &state, &pool).await;
    hits.sort();
    assert_eq!(hits, vec![(tagged, true), (nested, true)]);
}

#[tokio::test]
async fn hybrid_equals_keyword_search_when_not_ready() {
    let pool = crate::test_db().await;
    note_with("Budget", "money plan for 2027", &pool).await;
    note_with("Garden", "tomato", &pool).await;
    let off = SemanticState::new("/nonexistent".into());
    let enabled_not_loaded = SemanticState::new("/nonexistent".into());
    enabled_not_loaded.set_enabled(true);
    for state in [&off, &enabled_not_loaded] {
        for q in ["budget", "pengar", "plan 2027", "#x", ""] {
            assert_eq!(
                inner_search_notes_hybrid(q, Some(5), &pool, state)
                    .await
                    .unwrap(),
                inner_search_notes(q, Some(5), &pool).await.unwrap(),
                "query {q:?}"
            );
        }
    }
}

#[tokio::test]
async fn hybrid_keeps_keyword_hits_past_the_fusion_depth_and_applies_limit() {
    let pool = crate::test_db().await;
    for i in 0..55 {
        note_with(&format!("Alpha {i}"), "alpha words", &pool).await;
    }
    let state = semantic_ready(&pool).await;
    let keyword = hit_ids("alpha", &pool).await;
    let fused: Vec<i64> = hybrid("alpha", &state, &pool)
        .await
        .into_iter()
        .map(|(id, _)| id)
        .collect();
    assert_eq!(
        fused, keyword,
        "no semantic hits: keyword order, nothing dropped"
    );
    let limited = inner_search_notes_hybrid("alpha", Some(3), &pool, &state)
        .await
        .unwrap();
    assert_eq!(limited.len(), 3);
}

#[tokio::test]
async fn semantic_snippet_trims_long_chunks_at_a_word() {
    let long = vec!["ord"; 100].join(" ");
    let s = semantic_snippet(&long);
    assert!(s.ends_with('…'));
    assert!(s.chars().count() <= SEMANTIC_SNIPPET_CHARS + 1);
    assert!(!s.contains("or…"), "cut between words");
    assert_eq!(semantic_snippet("  short\n text "), "short text");
}

#[tokio::test]
async fn hybrid_drops_cached_vectors_of_deleted_notes_before_the_depth_cut() {
    let pool = crate::test_db().await;
    let mut ids = Vec::new();
    // Semantic-only for "pengar"; equal scores, so the lowest ids rank first.
    for i in 0..(crate::semantic::fusion::DEPTH + 15) {
        ids.push(note_with(&format!("Note {i}"), "money", &pool).await);
    }
    // Unrelated notes keep the median low, so the relative floor is the absolute one.
    for i in 0..(crate::semantic::fusion::DEPTH + 16) {
        note_with(&format!("Garden {i}"), "tomato", &pool).await;
    }
    let state = semantic_ready(&pool).await;
    // A delete that raced the worker leaves vectors cached without rows or note.
    let ghosts = &ids[..10];
    for id in ghosts {
        inner_delete_note(*id, &pool).await.unwrap();
    }
    let garden = crate::semantic::fusion::DEPTH + 16;
    assert_eq!(
        state.indexed_notes(),
        ids.len() + garden,
        "stale entries cached"
    );

    let hits = hybrid("pengar", &state, &pool).await;
    assert_eq!(
        hits.len(),
        crate::semantic::fusion::DEPTH,
        "depth filled by live notes"
    );
    assert!(hits
        .iter()
        .all(|(id, related)| *related && !ghosts.contains(id)));
    assert_eq!(
        state.indexed_notes(),
        ids.len() + garden - ghosts.len(),
        "ghosts evicted"
    );
}
