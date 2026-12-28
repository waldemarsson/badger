use super::*;
use crate::commands::notes::links::backlink_snippet;

// ── Link commands ─────────────────────────────────────────────────────────

/// Customers 1 Acme, 2 "ACME!" (slug clash: 1 owns `acme`), 3 "123" (no slug);
/// projects 1 Acme/Web App, 2 Acme/web-app (clash), 3 ACME!/Other (customer has no
/// tag); issue 7 in project 1; tasks 4 (open), 5 (done).
async fn seed_entities(pool: &Pool<Sqlite>) {
    sqlx::raw_sql(
        "INSERT INTO customers (id, Name) VALUES (1, 'Acme'), (2, 'ACME!'), (3, '123');
             INSERT INTO projects (id, CustomerId, Name) VALUES
                 (1, 1, 'Web App'), (2, 1, 'web-app'), (3, 2, 'Other');
             INSERT INTO issues (id, ProjectId, Title) VALUES (7, 1, 'Login bug');
             INSERT INTO tasks (id, Title, Done, CreatedAt, UpdatedAt) VALUES
                 (4, 'Call Åsa', 0, 'x', 'x'), (5, 'Finished', 1, 'x', 'x');",
    )
    .execute(pool)
    .await
    .unwrap();
}

#[tokio::test]
async fn tag_suggestions_cover_tags_in_use_and_entities() {
    let pool = crate::test_db().await;
    seed_entities(&pool).await;
    note_with(
        "Tagged",
        "#Meeting #acme #acme/web-app #issue/7 #task/5 #issue/999",
        &pool,
    )
    .await;
    type Row = (String, String, String, Option<String>, Option<String>);
    let got: Vec<Row> = inner_list_tag_suggestions(&pool)
        .await
        .unwrap()
        .into_iter()
        .map(|s| (s.kind, s.tag, s.label, s.detail, s.status))
        .collect();
    let row = |k: &str, t: &str, l: &str, d: Option<&str>, st: Option<&str>| {
        (
            k.to_string(),
            t.to_string(),
            l.to_string(),
            d.map(String::from),
            st.map(String::from),
        )
    };
    assert_eq!(
        got,
        vec![
            // in use, minus entity tags and `issue/<id>`/`task/<id>` shapes
            row("tag", "meeting", "meeting", None, None),
            row("customer", "acme", "Acme", None, None),
            row("project", "acme/web-app", "Web App", Some("Acme"), None),
            row("issue", "issue/7", "Login bug — Acme / Web App", None, None),
            row("task", "task/4", "Call Åsa", None, Some("open")),
        ]
    );
}

#[tokio::test]
async fn tag_suggestions_skip_reserved_customer_slugs() {
    let pool = crate::test_db().await;
    sqlx::raw_sql(
        "INSERT INTO customers (id, Name) VALUES (1, 'Issue'), (2, 'task'), (3, 'Acme');
             INSERT INTO projects (id, CustomerId, Name) VALUES (1, 1, 'Web'), (2, 2, 'API');",
    )
    .execute(&pool)
    .await
    .unwrap();
    let got: Vec<(String, String)> = inner_list_tag_suggestions(&pool)
        .await
        .unwrap()
        .into_iter()
        .map(|s| (s.kind, s.tag))
        .collect();
    assert_eq!(got, vec![("customer".to_string(), "acme".to_string())]);
}

#[tokio::test]
async fn link_targets_list_notes_issues_and_all_tasks() {
    let pool = crate::test_db().await;
    seed_entities(&pool).await;
    let n = note_titled("Plan", &pool).await;
    let t = inner_get_link_targets(&pool).await.unwrap();
    assert_eq!(
        t.notes,
        vec![NoteTarget {
            id: n.id,
            title: "Plan".into()
        }]
    );
    assert_eq!(
        t.issues,
        vec![IssueTarget {
            id: 7,
            title: "Login bug".into(),
            context: "Acme / Web App".into()
        }]
    );
    let tasks: Vec<(i64, &str)> = t.tasks.iter().map(|t| (t.id, t.status.as_str())).collect();
    assert_eq!(tasks, vec![(4, "open"), (5, "done")]);
}

#[tokio::test]
async fn create_note_titled_validates_and_rejects_duplicates() {
    let pool = crate::test_db().await;
    note_titled("Åsa", &pool).await;
    let n = inner_create_note_titled("  New idea ", None, &pool)
        .await
        .unwrap();
    assert_eq!((n.title.as_str(), n.body.as_str()), ("New idea", ""));
    assert_eq!(hit_ids("idea", &pool).await, vec![n.id]);
    assert_eq!(
        err_msg(inner_create_note_titled("åsa", None, &pool).await),
        "A note named \"åsa\" already exists"
    );
    assert_eq!(
        err_msg(inner_create_note_titled("a|b", None, &pool).await),
        "Title can't contain [ ] | # or `"
    );
    assert_eq!(
        err_msg(inner_create_note_titled(" ", None, &pool).await),
        "Title is required"
    );
}

#[tokio::test]
async fn backlinks_match_titles_case_insensitively_and_exclude_self() {
    let pool = crate::test_db().await;
    let target = note_with("Åsa plan", "self link [[åsa plan]]", &pool).await;
    let a = note_with(
        "A",
        "intro\n- see [[ÅSA PLAN|the plan]] today\nmore [[Åsa plan]]",
        &pool,
    )
    .await;
    let b = note_with("B", "`[[Åsa plan]]` in code only", &pool).await;
    let c = note_with("C", "[[Åsa plan]]", &pool).await;
    set_updated_at(a.max(c), "2030-01-01T00:00:00.000", &pool).await;
    let links = inner_list_backlinks(target, &pool).await.unwrap();
    let got: Vec<(i64, &str)> = links.iter().map(|l| (l.id, l.snippet.as_str())).collect();
    assert_eq!(
        got,
        vec![(c, "[[Åsa plan]]"), (a, "see [[ÅSA PLAN|the plan]] today")]
    );
    assert!(!got.iter().any(|(id, _)| *id == b));
    assert_eq!(
        err_msg(inner_list_backlinks(999, &pool).await),
        "Note not found"
    );
}

#[tokio::test]
async fn frontmatter_aliases_resolve_links_and_backlinks() {
    let pool = crate::test_db().await;
    let target = note_with(
        "Weekly sync",
        "---\naliases: [Sync, Plan]\ntags: [Acme]\n---\nAgenda",
        &pool,
    )
    .await;
    let plan = note_with("Plan", "a real title", &pool).await;
    let a = note_with("A", "see [[sync]] and [[Weekly Sync]]", &pool).await;
    let b = note_with("B", "[[Plan]] is the other note", &pool).await;
    let links = inner_list_backlinks(target, &pool).await.unwrap();
    let got: Vec<(i64, &str)> = links.iter().map(|l| (l.id, l.snippet.as_str())).collect();
    // B links the title "Plan", which wins over the alias, but backlinks list it too.
    assert_eq!(got.len(), 2, "{got:?}");
    assert!(got.contains(&(a, "see [[sync]] and [[Weekly Sync]]")));
    assert!(got.iter().any(|(id, _)| *id == b));

    let targets = inner_get_link_targets(&pool).await.unwrap();
    let aliases: Vec<(i64, &str)> = targets
        .aliases
        .iter()
        .map(|t| (t.id, t.title.as_str()))
        .collect();
    assert_eq!(aliases, vec![(target, "Sync"), (target, "Plan")]);
    assert!(targets.notes.iter().any(|n| n.id == plan));

    let refs: Vec<(String, String)> =
        sqlx::query_as("SELECT Kind, Target FROM note_refs WHERE NoteId = ? ORDER BY Target")
            .bind(target)
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(refs, vec![("tag".to_string(), "acme".to_string())]);
    let listed = inner_list_notes(&pool).await.unwrap();
    let excerpt = &listed.iter().find(|n| n.id == target).unwrap().excerpt;
    assert_eq!(excerpt, "Agenda");
}

#[test]
fn backlink_snippet_windows_long_lines_around_the_link() {
    let body = format!("{} [[Target]] {}", "a".repeat(150), "b".repeat(150));
    let s = backlink_snippet(&body, &["target".to_string()]);
    assert!(s.starts_with('…') && s.ends_with('…'), "{s}");
    assert!(s.contains("[[Target]]"), "{s}");
    assert_eq!(backlink_snippet("no link", &["target".to_string()]), "");
}
