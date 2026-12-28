use super::{inner_get_note, strip_marker, KIND_MARKDOWN, MAX_EXCERPT_CHARS};
use crate::note_links::{self, RefKind};
use crate::AppError;
use serde::{Deserialize, Serialize};
use sqlx::{FromRow, Pool, Sqlite, SqliteConnection};

// ── Links ─────────────────────────────────────────────────────────────────────

/// A `#` autocomplete entry. `tag` is what follows the `#` when inserted.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TagSuggestion {
    /// `tag` (in use in some note), `customer`, `project`, `issue` or `task`.
    pub kind: String,
    pub tag: String,
    /// Display text: the tag, the customer or project name, the issue as
    /// "title — customer / project", or the task title.
    pub label: String,
    /// Projects: the customer name.
    pub detail: Option<String>,
    /// Tasks: `open` (only open tasks are suggested).
    pub status: Option<String>,
}

/// A note that links to another, with the line that links.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Backlink {
    pub id: i64,
    pub title: String,
    pub snippet: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, FromRow)]
pub struct NoteTarget {
    pub id: i64,
    pub title: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, FromRow)]
pub struct IssueTarget {
    pub id: i64,
    pub title: String,
    /// "Customer / Project".
    pub context: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, FromRow)]
pub struct TaskTarget {
    pub id: i64,
    pub title: String,
    /// `open` or `done`.
    pub status: String,
}

/// What wikilinks and `#issue/<id>` / `#task/<id>` chips resolve to (editor live preview).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LinkTargets {
    pub notes: Vec<NoteTarget>,
    /// Frontmatter `aliases:` (`title` is the alias). A note title wins over an alias.
    #[serde(default)]
    pub aliases: Vec<NoteTarget>,
    pub issues: Vec<IssueTarget>,
    pub tasks: Vec<TaskTarget>,
}

/// Customer and project tags by slug path. A clashing slug belongs to the lowest id;
/// a project has a tag only when its customer owns the customer slug.
#[derive(Debug, Default)]
pub(crate) struct EntityTags {
    /// `cslug` → (customer id, name).
    pub customers: std::collections::HashMap<String, (i64, String)>,
    /// `cslug/pslug` → (project id, customer name, project name).
    pub projects: std::collections::HashMap<String, (i64, String, String)>,
}

pub(crate) async fn load_entity_tags(
    conn: &mut SqliteConnection,
) -> Result<EntityTags, sqlx::Error> {
    let mut tags = EntityTags::default();
    let customers: Vec<(i64, String)> =
        sqlx::query_as("SELECT id, Name FROM customers ORDER BY id")
            .fetch_all(&mut *conn)
            .await?;
    let mut customer_slugs = std::collections::HashMap::new();
    for (id, name) in customers {
        if let Some(s) = note_links::customer_slug(&name) {
            if let std::collections::hash_map::Entry::Vacant(e) = tags.customers.entry(s.clone()) {
                customer_slugs.insert(id, (s, name.clone()));
                e.insert((id, name));
            }
        }
    }
    let projects: Vec<(i64, i64, String)> =
        sqlx::query_as("SELECT id, CustomerId, Name FROM projects ORDER BY id")
            .fetch_all(&mut *conn)
            .await?;
    for (id, customer_id, name) in projects {
        let (Some((cslug, cname)), Some(pslug)) =
            (customer_slugs.get(&customer_id), note_links::slug(&name))
        else {
            continue;
        };
        tags.projects
            .entry(format!("{cslug}/{pslug}"))
            .or_insert((id, cname.clone(), name));
    }
    Ok(tags)
}

/// Everything `#` autocomplete offers: tags in use (not already an entity's tag),
/// customers, projects, all issues and the open tasks (in list order).
pub async fn inner_list_tag_suggestions(
    pool: &Pool<Sqlite>,
) -> Result<Vec<TagSuggestion>, AppError> {
    let mut conn = pool.acquire().await?;
    let entities = load_entity_tags(&mut conn).await?;
    let suggestion = |kind: &str, tag: String, label: String| TagSuggestion {
        kind: kind.to_string(),
        tag,
        label,
        detail: None,
        status: None,
    };

    let mut customers: Vec<TagSuggestion> = entities
        .customers
        .iter()
        .map(|(tag, (_, name))| suggestion("customer", tag.clone(), name.clone()))
        .collect();
    customers.sort_by_key(|s| s.label.to_lowercase());
    let mut projects: Vec<TagSuggestion> = entities
        .projects
        .iter()
        .map(|(tag, (_, customer, name))| TagSuggestion {
            detail: Some(customer.clone()),
            ..suggestion("project", tag.clone(), name.clone())
        })
        .collect();
    projects.sort_by_key(|s| {
        (
            s.detail.clone().unwrap_or_default().to_lowercase(),
            s.label.to_lowercase(),
        )
    });

    let issues: Vec<(i64, String, String, String)> = sqlx::query_as(
        "SELECT i.id, i.Title, c.Name, p.Name FROM issues i
         JOIN projects p ON p.id = i.ProjectId
         JOIN customers c ON c.id = p.CustomerId
         ORDER BY c.Name, p.Name, i.Title, i.id",
    )
    .fetch_all(&mut *conn)
    .await?;
    let issues = issues.into_iter().map(|(id, title, customer, project)| {
        suggestion(
            "issue",
            format!("issue/{id}"),
            format!("{title} — {customer} / {project}"),
        )
    });
    let tasks: Vec<(i64, String)> = sqlx::query_as(
        "SELECT id, Title FROM tasks WHERE Done = 0 \
         ORDER BY DueDate IS NULL, DueDate, DueTime IS NULL, DueTime, CreatedAt, id",
    )
    .fetch_all(&mut *conn)
    .await?;
    let tasks = tasks.into_iter().map(|(id, title)| TagSuggestion {
        status: Some("open".to_string()),
        ..suggestion("task", format!("task/{id}"), title)
    });

    let in_use: Vec<String> = sqlx::query_scalar(
        "SELECT DISTINCT Target FROM note_refs WHERE Kind = 'tag' ORDER BY Target",
    )
    .fetch_all(&mut *conn)
    .await?;
    let in_use = in_use
        .into_iter()
        .filter(|t| {
            !entities.customers.contains_key(t)
                && !entities.projects.contains_key(t)
                && note_links::entity_tag(t).is_none()
        })
        .map(|t| suggestion("tag", t.clone(), t));

    Ok(in_use
        .chain(customers)
        .chain(projects)
        .chain(issues)
        .chain(tasks)
        .collect())
}

/// Frontmatter `aliases:` of markdown notes as (note id, alias), in note id order.
pub(crate) async fn load_aliases<'e, E>(exec: E) -> Result<Vec<NoteTarget>, sqlx::Error>
where
    E: sqlx::Executor<'e, Database = Sqlite>,
{
    let rows: Vec<(i64, String)> = sqlx::query_as(
        "SELECT id, Body FROM notes WHERE Kind = 'markdown' AND Body LIKE '---%' ORDER BY id",
    )
    .fetch_all(exec)
    .await?;
    Ok(rows
        .into_iter()
        .flat_map(|(id, body)| {
            crate::frontmatter::aliases(&body)
                .into_iter()
                .map(move |title| NoteTarget { id, title })
        })
        .collect())
}

/// Note titles, aliases, issues and tasks for resolving wikilinks and chips in the editor.
pub async fn inner_get_link_targets(pool: &Pool<Sqlite>) -> Result<LinkTargets, AppError> {
    let notes = sqlx::query_as::<_, NoteTarget>("SELECT id, Title AS title FROM notes ORDER BY id")
        .fetch_all(pool)
        .await?;
    let issues = sqlx::query_as::<_, IssueTarget>(
        "SELECT i.id, i.Title AS title, c.Name || ' / ' || p.Name AS context FROM issues i
         JOIN projects p ON p.id = i.ProjectId
         JOIN customers c ON c.id = p.CustomerId
         ORDER BY i.id",
    )
    .fetch_all(pool)
    .await?;
    let tasks = sqlx::query_as::<_, TaskTarget>(
        "SELECT id, Title AS title, CASE WHEN Done = 1 THEN 'done' ELSE 'open' END AS status \
         FROM tasks ORDER BY id",
    )
    .fetch_all(pool)
    .await?;
    let aliases = load_aliases(pool).await?;
    Ok(LinkTargets {
        notes,
        aliases,
        issues,
        tasks,
    })
}

/// The line of `body` around its first wikilink to one of `targets`: markers stripped, at
/// most `MAX_EXCERPT_CHARS` characters, starting a little before the link when cut.
pub(super) fn backlink_snippet(body: &str, targets: &[String]) -> String {
    let Some(at) = note_links::extract(body)
        .into_iter()
        .find(|r| r.kind == RefKind::Link && targets.contains(&r.target))
        .map(|r| r.range.start)
    else {
        return String::new();
    };
    let line_start = body[..at].rfind('\n').map_or(0, |p| p + 1);
    let line_end = body[at..].find('\n').map_or(body.len(), |p| at + p);
    let mut text = body[line_start..line_end].trim();
    while let Some(rest) = strip_marker(text) {
        text = rest.trim_start();
    }
    let text = text.strip_suffix('|').unwrap_or(text).trim();
    if text.chars().count() <= MAX_EXCERPT_CHARS {
        return text.to_string();
    }
    // `text` is a subslice of `body`: start up to 40 chars before the link.
    let text_start = text.as_ptr() as usize - body.as_ptr() as usize;
    let link_char = text[..at.saturating_sub(text_start).min(text.len())]
        .chars()
        .count();
    let skip = link_char.saturating_sub(40);
    let window: String = text.chars().skip(skip).take(MAX_EXCERPT_CHARS).collect();
    let mut out = String::new();
    if skip > 0 {
        out.push('…');
    }
    out.push_str(window.trim());
    if skip + MAX_EXCERPT_CHARS < text.chars().count() {
        out.push('…');
    }
    out
}

/// Notes that link to note `id` (its title or a frontmatter alias, matched
/// case-insensitively), excluding itself, most recently updated first.
pub async fn inner_list_backlinks(id: i64, pool: &Pool<Sqlite>) -> Result<Vec<Backlink>, AppError> {
    let note = inner_get_note(id, pool).await?;
    let mut targets = vec![note.title.to_lowercase()];
    if note.kind == KIND_MARKDOWN {
        for alias in crate::frontmatter::aliases(&note.body) {
            let alias = alias.to_lowercase();
            if !targets.contains(&alias) {
                targets.push(alias);
            }
        }
    }
    let rows: Vec<(i64, String, String)> = sqlx::query_as(
        "SELECT n.id, n.Title, n.Body FROM notes n
         WHERE n.id != ? AND n.id IN (SELECT NoteId FROM note_refs
             WHERE Kind = 'link' AND Target IN (SELECT value FROM json_each(?)))
         ORDER BY n.UpdatedAt DESC, n.id",
    )
    .bind(id)
    .bind(serde_json::to_string(&targets).unwrap_or_default())
    .fetch_all(pool)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(id, title, body)| Backlink {
            id,
            title,
            snippet: backlink_snippet(&body, &targets),
        })
        .collect())
}
