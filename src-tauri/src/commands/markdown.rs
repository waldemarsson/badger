//! Markdown → HTML for the notes read view and "Copy as HTML".
//!
//! Copy mode output leaves the app, and the read view must not lean on the CSP alone, so
//! the output is locked down here: raw HTML is shown as text, only `http`, `https` and
//! `mailto` links survive, and images never load.
//!
//! `#tags` and `[[wikilinks]]` (see `note_links`) become `<a href="#">` with data
//! attributes in the read view, which the reader dispatches on: `data-tag` (normalized
//! tag) for tags and chips, `data-note` (title as written) plus `data-note-id` or
//! `data-unresolved` for wikilinks. `#issue/<id>` and `#task/<id>` render as chips with
//! the entity's title (`note-chip-task` also carries `data-status`, `open` or `done`);
//! unknown ids stay plain tags. Copy mode writes all of them as plain text.
//!
//! A callout (see `callouts`) is a `<blockquote class="callout callout-<style>">` whose
//! first paragraph, `callout-title`, holds the title or the type's name. Copy mode writes a
//! plain quote with that paragraph in bold.

use crate::callouts::{self, Marker};
use crate::note_links::{self, EntityKind, Ref, RefKind};
use crate::AppError;
use pulldown_cmark::{html, CowStr, Event, LinkType, Options, Parser, Tag, TagEnd};
use serde::Deserialize;
use sqlx::{Pool, Sqlite};
use std::collections::{BTreeSet, HashMap};
use tauri::State;

const ALLOWED_SCHEMES: [&str; 3] = ["http", "https", "mailto"];

/// Is `url` an absolute `http:`, `https:` or `mailto:` URL (scheme in any case)?
fn is_allowed_url(url: &str) -> bool {
    let url = url.trim_start();
    let Some((scheme, _)) = url.split_once(':') else {
        return false;
    };
    ALLOWED_SCHEMES
        .iter()
        .any(|s| scheme.eq_ignore_ascii_case(s))
}

/// GitHub-style heading anchor: lowercased, spaces to `-`, only letters, digits, `-` and
/// `_` kept. Also applied to `[text](#fragment)` targets, so `#My-Heading` still matches.
fn heading_slug(text: &str) -> String {
    text.trim()
        .chars()
        .flat_map(char::to_lowercase)
        .filter_map(|c| match c {
            ' ' => Some('-'),
            c if c.is_alphanumeric() || c == '-' || c == '_' => Some(c),
            _ => None,
        })
        .collect()
}

/// `#fragment` → `#slug` for a link within the note; None when nothing is left.
fn fragment_target(url: &str) -> Option<String> {
    let slug = heading_slug(url.strip_prefix('#')?);
    (!slug.is_empty()).then(|| format!("#{slug}"))
}

fn link_allowed(link_type: LinkType, url: &str) -> bool {
    // `<user@example.com>` arrives without `mailto:`; push_html adds it.
    link_type == LinkType::Email || is_allowed_url(url)
}

/// An open link or image whose end tag still has to be handled.
enum Open {
    /// A link emitted as `<a>`.
    Anchor,
    /// A link dropped for its URL: its text is kept, the tags are not.
    Dropped,
    /// An image turned into `<a>`; `url` stands in for an empty alt text.
    ImageAnchor { url: String, has_text: bool },
    /// An image that renders as its alt text only.
    ImageText,
}

/// `render_markdown` mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RenderMode {
    /// The read view: tags, chips and wikilinks are clickable anchors.
    Read,
    /// "Copy as HTML": tags as `#tag`, wikilinks as alias or title, chips as the title.
    Copy,
}

/// What a note's wikilinks and chips resolve to.
#[derive(Debug, Default)]
pub struct Resolver {
    /// Lowercased title → (id, title).
    pub notes: HashMap<String, (i64, String)>,
    /// Issue id → title.
    pub issues: HashMap<i64, String>,
    /// Task id → (title, status `open`/`done`).
    pub tasks: HashMap<i64, (String, String)>,
}

impl Resolver {
    /// Loads what `refs` need: note titles when there are wikilinks, and the issues and
    /// tasks that chips reference.
    pub async fn load(refs: &[Ref], pool: &Pool<Sqlite>) -> Result<Self, AppError> {
        let mut resolver = Resolver::default();
        if refs.iter().any(|r| r.kind == RefKind::Link) {
            let notes: Vec<(i64, String)> = sqlx::query_as("SELECT id, Title FROM notes")
                .fetch_all(pool)
                .await?;
            let mut titles = HashMap::new();
            for (id, title) in notes {
                titles.insert(id, title.clone());
                resolver
                    .notes
                    .entry(title.to_lowercase())
                    .or_insert((id, title));
            }
            // A note title wins over another note's alias.
            for alias in crate::commands::notes::load_aliases(pool).await? {
                if let Some(title) = titles.get(&alias.id) {
                    resolver
                        .notes
                        .entry(alias.title.to_lowercase())
                        .or_insert((alias.id, title.clone()));
                }
            }
        }
        let mut issues = BTreeSet::new();
        let mut tasks = BTreeSet::new();
        for r in refs.iter().filter(|r| r.kind == RefKind::Tag) {
            match note_links::entity_tag(&r.target) {
                Some((EntityKind::Issue, id)) => issues.insert(id),
                Some((EntityKind::Task, id)) => tasks.insert(id),
                None => false,
            };
        }
        for id in issues {
            let title: Option<String> = sqlx::query_scalar("SELECT Title FROM issues WHERE id = ?")
                .bind(id)
                .fetch_optional(pool)
                .await?;
            if let Some(title) = title {
                resolver.issues.insert(id, title);
            }
        }
        for id in tasks {
            let task: Option<(String, String)> = sqlx::query_as(
                "SELECT Title, CASE WHEN Done = 1 THEN 'done' ELSE 'open' END FROM tasks WHERE id = ?",
            )
            .bind(id)
            .fetch_optional(pool)
            .await?;
            if let Some(task) = task {
                resolver.tasks.insert(id, task);
            }
        }
        Ok(resolver)
    }
}

/// Escapes text for an HTML attribute value or element content.
fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(c),
        }
    }
    out
}

/// The events standing in for one tag or wikilink.
fn ref_event(markdown: &str, r: &Ref, mode: RenderMode, resolver: &Resolver) -> Event<'static> {
    let written = &markdown[r.range.clone()];
    let target_text = &markdown[r.target_range.clone()];
    match r.kind {
        RefKind::Tag => {
            let chip = match note_links::entity_tag(&r.target) {
                Some((EntityKind::Issue, id)) => resolver
                    .issues
                    .get(&id)
                    .map(|title| (title.as_str(), "note-chip note-chip-issue", None)),
                Some((EntityKind::Task, id)) => resolver.tasks.get(&id).map(|(title, status)| {
                    (
                        title.as_str(),
                        "note-chip note-chip-task",
                        Some(status.as_str()),
                    )
                }),
                None => None,
            };
            match (mode, chip) {
                (RenderMode::Copy, Some((title, _, _))) => {
                    Event::Text(CowStr::from(title.to_string()))
                }
                (RenderMode::Copy, None) => Event::Text(CowStr::from(written.to_string())),
                (RenderMode::Read, Some((title, class, status))) => {
                    let status = status
                        .map(|s| format!(" data-status=\"{}\"", escape(s)))
                        .unwrap_or_default();
                    Event::InlineHtml(CowStr::from(format!(
                        "<a href=\"#\" class=\"{class}\" data-tag=\"{}\"{status}>{}</a>",
                        escape(&r.target),
                        escape(title)
                    )))
                }
                (RenderMode::Read, None) => Event::InlineHtml(CowStr::from(format!(
                    "<a href=\"#\" class=\"note-tag\" data-tag=\"{}\">{}</a>",
                    escape(&r.target),
                    escape(written)
                ))),
            }
        }
        RefKind::Link => {
            let text = r.alias.as_deref().unwrap_or(target_text);
            if mode == RenderMode::Copy {
                return Event::Text(CowStr::from(text.to_string()));
            }
            let resolved = match resolver.notes.get(&r.target) {
                Some((id, _)) => format!(" data-note-id=\"{id}\""),
                None => " data-unresolved=\"\"".to_string(),
            };
            Event::InlineHtml(CowStr::from(format!(
                "<a href=\"#\" class=\"note-wikilink\" data-note=\"{}\"{resolved}>{}</a>",
                escape(target_text),
                escape(text)
            )))
        }
    }
}

/// A callout's title line while its events are collected.
struct TitleLine<'a> {
    marker: Marker,
    /// The paragraph or setext heading the line is in; its other lines are the body's.
    block: Tag<'a>,
    /// Index of the title's first event.
    start: usize,
}

/// Closes a title line, writing the type's name when it has no text.
fn end_title(events: &mut Vec<Event>, title: &TitleLine, mode: RenderMode) {
    if events.len() == title.start {
        events.push(Event::Text(CowStr::from(title.marker.label())));
    }
    events.push(Event::Html(CowStr::Borrowed(match mode {
        RenderMode::Read => "</p>\n",
        RenderMode::Copy => "</strong></p>\n",
    })));
}

/// The inline tags opened in `events` and not closed yet, outermost first.
fn open_tags<'a>(events: &[Event<'a>]) -> Vec<Tag<'a>> {
    let mut open = Vec::new();
    for event in events {
        match event {
            Event::Start(tag) => open.push(tag.clone()),
            Event::End(_) => {
                open.pop();
            }
            _ => {}
        }
    }
    open
}

/// Renders note markdown (tables, strikethrough, task lists) to safe HTML; `refs` (from
/// `note_links::extract(markdown)`) are rendered per `mode` and resolved by `resolver`.
pub fn render(markdown: &str, refs: &[Ref], mode: RenderMode, resolver: &Resolver) -> String {
    let options =
        Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS;
    // Refs not yet passed (both in source order).
    let mut next_ref = 0;
    let mut open: Vec<Open> = Vec::new();
    let mut events: Vec<Event> = Vec::new();
    // The open heading (its start event's index, its text so far) and the anchors used.
    let mut heading: Option<(usize, String)> = None;
    let mut slugs: HashMap<String, usize> = HashMap::new();
    // The marker of the quote just opened, then the title line being collected.
    let mut callout: Option<Marker> = None;
    let mut title: Option<TitleLine> = None;
    // Number of `<a>` currently open; a nested anchor would be invalid HTML.
    let anchors = |open: &[Open]| {
        open.iter()
            .filter(|o| matches!(o, Open::Anchor | Open::ImageAnchor { .. }))
            .count()
    };

    // Frontmatter is not markdown: the read view shows it as written in a muted block
    // (so text a stray top `---` pair captured is never hidden); Copy as HTML drops it.
    let frontmatter = crate::frontmatter::parse(markdown);
    let offset = frontmatter.as_ref().map_or(0, |f| f.body);
    if let (Some(f), RenderMode::Read) = (&frontmatter, mode) {
        let inner = markdown[f.inner.clone()].trim_end();
        if !inner.is_empty() {
            events.push(Event::Html(CowStr::from(format!(
                "<pre class=\"note-frontmatter\">{}</pre>\n",
                escape(inner)
            ))));
        }
    }

    for (event, range) in Parser::new_ext(&markdown[offset..], options).into_offset_iter() {
        let mut range = range.start + offset..range.end + offset;
        let mut event = event;
        // A quote is a callout when its first block is the one the marker starts.
        if let Some(marker) = callout.take() {
            if let Event::Start(block @ (Tag::Paragraph | Tag::Heading { .. })) = &event {
                events.push(Event::Html(CowStr::from(match mode {
                    RenderMode::Read => format!(
                        "<blockquote class=\"callout callout-{}\">\n<p class=\"callout-title\">",
                        marker.style()
                    ),
                    RenderMode::Copy => "<blockquote>\n<p><strong>".to_string(),
                })));
                title = Some(TitleLine {
                    marker,
                    block: block.clone(),
                    start: events.len(),
                });
                continue;
            }
            events.push(Event::Start(Tag::BlockQuote(None)));
        }
        if let Some(line) = &title {
            let marker_end = line.marker.range.end;
            if range.end <= marker_end {
                continue;
            }
            if range.start < marker_end && matches!(event, Event::Text(_)) {
                range.start = marker_end;
                event = Event::Text(CowStr::from(&markdown[range.clone()]));
            }
            match event {
                Event::SoftBreak | Event::HardBreak => {
                    // Formatting that runs past the line closes here and reopens below.
                    let open_inline = open_tags(&events[line.start..]);
                    for tag in open_inline.iter().rev() {
                        events.push(Event::End(tag.to_end()));
                    }
                    end_title(&mut events, line, mode);
                    events.push(Event::Start(line.block.clone()));
                    events.extend(open_inline.into_iter().map(Event::Start));
                    title = None;
                    continue;
                }
                Event::End(TagEnd::Paragraph | TagEnd::Heading(_)) => {
                    end_title(&mut events, line, mode);
                    title = None;
                    continue;
                }
                _ => {}
            }
        }
        match event {
            Event::Start(Tag::BlockQuote(kind)) => {
                callout = callouts::marker(markdown, range.start);
                if callout.is_none() {
                    events.push(Event::Start(Tag::BlockQuote(kind)));
                }
            }
            // Text in a tag or wikilink: pulldown-cmark may split one ref over several
            // text events (`[`, `[`, `Foo`, `]`, `]`); the ref is emitted where it starts.
            Event::Text(text) => {
                if let Some((_, label)) = heading.as_mut() {
                    label.push_str(&text);
                }
                while refs
                    .get(next_ref)
                    .is_some_and(|r| r.range.end <= range.start)
                {
                    next_ref += 1;
                }
                if !refs
                    .get(next_ref)
                    .is_some_and(|r| r.range.start < range.end)
                {
                    if let Some(Open::ImageAnchor { has_text, .. }) = open.last_mut() {
                        *has_text = true;
                    }
                    events.push(Event::Text(text));
                    continue;
                }
                let overlapping = refs[next_ref..]
                    .iter()
                    .take_while(|r| r.range.start < range.end);
                if text.as_ref() != &markdown[range.clone()] {
                    // An entity or escape: it is all inside a ref or all outside one.
                    if !overlapping
                        .clone()
                        .any(|r| r.range.start <= range.start && range.end <= r.range.end)
                    {
                        events.push(Event::Text(text));
                    }
                    continue;
                }
                let mut pos = range.start;
                for r in overlapping {
                    if r.range.start > pos {
                        let before = markdown[pos..r.range.start].to_string();
                        events.push(Event::Text(CowStr::from(before)));
                    }
                    if r.range.start >= range.start {
                        events.push(ref_event(markdown, r, mode, resolver));
                    }
                    pos = pos.max(r.range.end.min(range.end));
                }
                if pos < range.end {
                    let after = markdown[pos..range.end].to_string();
                    events.push(Event::Text(CowStr::from(after)));
                }
            }
            Event::Start(Tag::Link {
                link_type,
                dest_url,
                title,
                id,
            }) => {
                let fragment = fragment_target(&dest_url);
                if anchors(&open) == 0 && (fragment.is_some() || link_allowed(link_type, &dest_url))
                {
                    open.push(Open::Anchor);
                    events.push(Event::Start(Tag::Link {
                        link_type,
                        dest_url: fragment.map_or(dest_url, CowStr::from),
                        title,
                        id,
                    }));
                } else {
                    open.push(Open::Dropped);
                }
            }
            Event::Start(Tag::Image {
                dest_url,
                title,
                id,
                ..
            }) => {
                if anchors(&open) == 0 && is_allowed_url(&dest_url) {
                    open.push(Open::ImageAnchor {
                        url: dest_url.to_string(),
                        has_text: false,
                    });
                    events.push(Event::Start(Tag::Link {
                        link_type: LinkType::Inline,
                        dest_url,
                        title,
                        id,
                    }));
                } else {
                    open.push(Open::ImageText);
                }
            }
            Event::End(TagEnd::Link | TagEnd::Image) => match open.pop() {
                Some(Open::Anchor) => events.push(Event::End(TagEnd::Link)),
                Some(Open::ImageAnchor { url, has_text }) => {
                    if !has_text {
                        events.push(Event::Text(CowStr::from(url)));
                    }
                    events.push(Event::End(TagEnd::Link));
                }
                Some(Open::Dropped | Open::ImageText) | None => {}
            },
            // Headings get an `id` for `[text](#heading)` links; repeats get `-1`, `-2`, …
            Event::Start(Tag::Heading { .. }) => {
                heading = Some((events.len(), String::new()));
                events.push(event);
            }
            Event::End(TagEnd::Heading(level)) => {
                if let Some((start, label)) = heading.take() {
                    let base = heading_slug(&label);
                    if !base.is_empty() {
                        let mut slug = base.clone();
                        while slugs.contains_key(&slug) {
                            let n = slugs.entry(base.clone()).or_insert(0);
                            *n += 1;
                            slug = format!("{base}-{n}");
                        }
                        slugs.insert(slug.clone(), 0);
                        if let Some(Event::Start(Tag::Heading { id, .. })) = events.get_mut(start) {
                            *id = Some(CowStr::from(slug));
                        }
                    }
                }
                events.push(Event::End(TagEnd::Heading(level)));
            }
            // Raw HTML is shown as text; an HTML block becomes a paragraph.
            Event::Start(Tag::HtmlBlock) => events.push(Event::Start(Tag::Paragraph)),
            Event::End(TagEnd::HtmlBlock) => {
                if matches!(events.last(), Some(Event::SoftBreak)) {
                    events.pop();
                }
                events.push(Event::End(TagEnd::Paragraph));
            }
            Event::Html(raw) => {
                let line = raw.trim_end_matches('\n');
                if !line.is_empty() {
                    events.push(Event::Text(CowStr::from(line.to_string())));
                }
                events.push(Event::SoftBreak);
            }
            Event::InlineHtml(raw) => events.push(Event::Text(raw)),
            other => {
                if let (Some((_, label)), Event::Code(code)) = (heading.as_mut(), &other) {
                    label.push_str(code);
                }
                if let Some(Open::ImageAnchor { has_text, .. }) = open.last_mut() {
                    if matches!(other, Event::Text(_) | Event::Code(_)) {
                        *has_text = true;
                    }
                }
                events.push(other);
            }
        }
    }

    let mut out = String::with_capacity(markdown.len() * 3 / 2);
    html::push_html(&mut out, events.into_iter());
    out
}

/// Plain text for the search index: text, code and raw HTML as written; markers, link
/// URLs and image URLs dropped (image alt text kept). Blocks end with a newline and table
/// cells with a space, so words from neighbouring blocks don't run together.
pub fn to_plain_text(markdown: &str) -> String {
    let options =
        Options::ENABLE_TABLES | Options::ENABLE_STRIKETHROUGH | Options::ENABLE_TASKLISTS;
    let mut out = String::with_capacity(markdown.len());
    for event in Parser::new_ext(markdown, options) {
        match event {
            Event::Text(t) | Event::Code(t) | Event::Html(t) | Event::InlineHtml(t) => {
                out.push_str(&t)
            }
            Event::SoftBreak | Event::HardBreak | Event::Rule => out.push('\n'),
            // A block starting inside another (a nested list or quote in an item) must not
            // run into the parent's text.
            Event::Start(
                Tag::Paragraph
                | Tag::Heading { .. }
                | Tag::BlockQuote(_)
                | Tag::CodeBlock(_)
                | Tag::List(_)
                | Tag::Item
                | Tag::Table(_),
            ) if !out.is_empty() && !out.ends_with('\n') => out.push('\n'),
            Event::End(TagEnd::TableCell) => out.push(' '),
            Event::End(
                TagEnd::Paragraph
                | TagEnd::Heading(_)
                | TagEnd::Item
                | TagEnd::TableRow
                | TagEnd::TableHead
                | TagEnd::CodeBlock,
            ) if !out.ends_with('\n') => out.push('\n'),
            _ => {}
        }
    }
    out.trim_end().to_string()
}

/// Renders markdown for the read view (`Read`) or "Copy as HTML" (`Copy`), resolving
/// wikilinks and chips against the database.
pub async fn inner_render_markdown(
    markdown: &str,
    mode: RenderMode,
    pool: &Pool<Sqlite>,
) -> Result<String, AppError> {
    let refs = note_links::extract(markdown);
    let resolver = Resolver::load(&refs, pool).await?;
    Ok(render(markdown, &refs, mode, &resolver))
}

/// Async so a long note doesn't render on the main thread.
#[tauri::command]
pub async fn render_markdown(
    markdown: String,
    mode: RenderMode,
    pool: State<'_, Pool<Sqlite>>,
) -> Result<String, AppError> {
    inner_render_markdown(&markdown, mode, pool.inner()).await
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Rendering without tags and wikilinks (plain markdown).
    fn to_html(markdown: &str) -> String {
        render(markdown, &[], RenderMode::Read, &Resolver::default())
    }

    #[test]
    fn renders_basic_elements() {
        let html = to_html("# Title\n\nSome *em* and **strong** and ~~gone~~ and `code`.\n\n> quote\n\n- a\n- b\n\n1. one\n\n---\n");
        assert!(html.contains(r#"<h1 id="title">Title</h1>"#));
        assert!(html.contains("<em>em</em>"));
        assert!(html.contains("<strong>strong</strong>"));
        assert!(html.contains("<del>gone</del>"));
        assert!(html.contains("<code>code</code>"));
        assert!(html.contains("<blockquote>"));
        assert!(html.contains("<ul>\n<li>a</li>"));
        assert!(html.contains("<ol>"));
        assert!(html.contains("<hr />"));
    }

    #[test]
    fn renders_fenced_code_with_language_class() {
        let html = to_html("```rust\nfn main() {}\n```\n");
        assert!(html.contains(r#"<pre><code class="language-rust">fn main() {}"#));
    }

    #[test]
    fn escapes_code_block_language() {
        let html = to_html("```\"><script>\nx\n```\n");
        assert!(!html.contains("<script"));
    }

    #[test]
    fn renders_tables_with_alignment() {
        let html = to_html("| a | b |\n|:--|--:|\n| 1 | 2 |\n");
        assert!(html.contains("<table>"));
        assert!(html.contains(r#"<th style="text-align: left">a</th>"#));
        assert!(html.contains(r#"<td style="text-align: right">2</td>"#));
    }

    #[test]
    fn renders_task_lists_as_disabled_checkboxes() {
        let html = to_html("- [ ] open\n- [x] done\n");
        assert!(html.contains(r#"<input disabled="" type="checkbox"/>"#));
        assert!(html.contains(r#"<input disabled="" type="checkbox" checked=""/>"#));
    }

    #[test]
    fn does_not_render_footnotes() {
        // Without the extension, `[^1]: note` is a link reference definition (to the
        // relative URL `note`, so the reference renders as plain text).
        let html = to_html("Text[^1]\n\n[^1]: note\n");
        assert!(!html.contains("footnote"), "{html}");
        assert!(!html.contains("<sup"), "{html}");
        assert!(!html.contains("<a"), "{html}");
        let html = to_html("Text[^2]\n");
        assert_eq!(html, "<p>Text[^2]</p>\n");
    }

    #[test]
    fn escapes_block_html() {
        let html = to_html("<script>alert(1)</script>\n\nafter\n");
        assert!(!html.contains("<script"));
        assert!(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"));
        assert!(html.contains("<p>after</p>"));
    }

    #[test]
    fn escapes_multiline_block_html_as_one_paragraph() {
        let html = to_html("<details>\n<summary>Hi</summary>\n</details>\n");
        assert!(!html.contains("<details"));
        assert!(html.starts_with(
            "<p>&lt;details&gt;\n&lt;summary&gt;Hi&lt;/summary&gt;\n&lt;/details&gt;</p>"
        ));
    }

    #[test]
    fn escapes_inline_html() {
        let html = to_html("a <img src=x onerror=alert(1)> b <kbd>K</kbd>\n");
        assert!(!html.contains("<img"));
        assert!(!html.contains("<kbd"));
        assert!(html.contains("&lt;img src=x onerror=alert(1)&gt;"));
    }

    #[test]
    fn keeps_allowed_links() {
        for url in [
            "http://a.se",
            "https://a.se/x?y=1#z",
            "HTTPS://A.SE",
            "mailto:me@a.se",
        ] {
            let html = to_html(&format!("[t]({url})"));
            assert!(
                html.contains(&format!(r#"<a href="{url}">t</a>"#)),
                "{url}: {html}"
            );
        }
    }

    #[test]
    fn drops_disallowed_links_to_text() {
        for url in [
            "javascript:alert(1)",
            "JavaScript:alert(1)",
            "data:text/html,x",
            "file:///etc/passwd",
            "vbscript:x",
            "foo.md",
            "#",
            "#!!",
            "//evil.com",
        ] {
            let html = to_html(&format!("[the *text*](<{url}>)"));
            assert!(!html.contains("<a"), "{url}: {html}");
            assert_eq!(html, "<p>the <em>text</em></p>\n", "{url}");
        }
    }

    #[test]
    fn headings_get_anchor_ids_and_fragment_links_point_at_them() {
        let html = to_html(
            "# My Heading!\n\n## `code` and *em*\n\n# My Heading\n\n# my-heading-1\n\n# Åre ö\n\n\
             [up](#My-Heading) [x](<#my heading 1>) [å](#åre-ö)\n",
        );
        assert!(
            html.contains(r#"<h1 id="my-heading">My Heading!</h1>"#),
            "{html}"
        );
        assert!(
            html.contains(r#"<h2 id="code-and-em"><code>code</code> and <em>em</em></h2>"#),
            "{html}"
        );
        assert!(
            html.contains(r#"<h1 id="my-heading-1">My Heading</h1>"#),
            "{html}"
        );
        assert!(
            html.contains(r#"<h1 id="my-heading-1-1">my-heading-1</h1>"#),
            "{html}"
        );
        assert!(html.contains(r#"<h1 id="åre-ö">Åre ö</h1>"#), "{html}");
        assert!(html.contains(r##"<a href="#my-heading">up</a>"##), "{html}");
        assert!(
            html.contains(r##"<a href="#my-heading-1">x</a>"##),
            "{html}"
        );
        // push_html percent-encodes the href; the reader decodes it.
        assert!(
            html.contains(r##"<a href="#%C3%A5re-%C3%B6">å</a>"##),
            "{html}"
        );
    }

    #[test]
    fn heading_ids_are_escaped_and_skip_empty_slugs() {
        assert!(to_html("# !!!\n").contains("<h1>!!!</h1>"));
        assert!(to_html("# a\"b\n").contains(r#"<h1 id="ab">"#));
    }

    #[test]
    fn autolinks_follow_the_same_rules() {
        assert!(to_html("<https://a.se>").contains(r#"<a href="https://a.se">https://a.se</a>"#));
        assert!(to_html("<me@a.se>").contains(r#"<a href="mailto:me@a.se">me@a.se</a>"#));
        let html = to_html("<javascript:alert(1)>");
        assert!(!html.contains("<a"), "{html}");
    }

    #[test]
    fn reference_links_follow_the_same_rules() {
        let html = to_html("[ok][1] [bad][2]\n\n[1]: https://a.se\n[2]: javascript:x\n");
        assert!(html.contains(r#"<a href="https://a.se">ok</a>"#));
        assert!(html.contains(" bad</p>"));
        assert!(!html.contains("javascript"));
    }

    #[test]
    fn images_become_links_and_never_load() {
        let html = to_html("![A cat](https://a.se/cat.png)");
        assert_eq!(html, "<p><a href=\"https://a.se/cat.png\">A cat</a></p>\n");

        let html = to_html("![](https://a.se/cat.png)");
        assert!(html.contains(r#"<a href="https://a.se/cat.png">https://a.se/cat.png</a>"#));

        let html = to_html("![A cat](cat.png) ![x](data:image/png;base64,AA)");
        assert_eq!(html, "<p>A cat x</p>\n");
        assert!(!html.contains("<img"));
    }

    #[test]
    fn image_inside_link_does_not_nest_anchors() {
        let html = to_html("[![alt](https://a.se/i.png)](https://b.se)");
        assert_eq!(html, "<p><a href=\"https://b.se\">alt</a></p>\n");
    }

    #[test]
    fn empty_input_renders_nothing() {
        assert_eq!(to_html(""), "");
        assert_eq!(to_html("   \n\n"), "");
    }

    #[test]
    fn plain_text_drops_markers_and_urls() {
        let text = to_plain_text(
            "# Head\n\nSome **bold** [link](https://example.com/secret) ![alt](https://x.test/i.png)\n\n- [ ] task\n\n| a | b |\n| - | - |\n| c | d |\n\n```rust\nlet x = 1;\n```\n",
        );
        assert_eq!(
            text,
            "Head\nSome bold link alt\ntask\na b \nc d \nlet x = 1;"
        );
        assert!(!text.contains("example.com"));
    }

    #[test]
    fn plain_text_separates_nested_blocks() {
        assert_eq!(to_plain_text("- parent\n  - child"), "parent\nchild");
        assert_eq!(to_plain_text("1. one\n   > quoted"), "one\nquoted");
    }

    #[test]
    fn plain_text_of_empty_input_is_empty() {
        assert_eq!(to_plain_text(""), "");
    }

    // ── Tags and wikilinks ────────────────────────────────────────────────────

    fn resolver() -> Resolver {
        let mut r = Resolver::default();
        r.notes.insert("plan".into(), (3, "Plan".into()));
        r.notes
            .insert("a \"q\" & <co".into(), (4, "A \"q\" & <co".into()));
        r.issues.insert(12, "Login <bug>".into());
        r.tasks.insert(5, ("Call Åsa".into(), "open".into()));
        r
    }

    fn render_with(markdown: &str, mode: RenderMode) -> String {
        render(markdown, &note_links::extract(markdown), mode, &resolver())
    }

    #[test]
    fn frontmatter_is_a_muted_block_in_read_mode_and_dropped_in_copy_mode() {
        let md = "---\ntags: [a]\nnote: <b> & \"q\"\n---\n[[plan]]";
        assert_eq!(
            render_with(md, RenderMode::Read),
            "<pre class=\"note-frontmatter\">tags: [a]\nnote: &lt;b&gt; &amp; &quot;q&quot;</pre>\n\
             <p><a href=\"#\" class=\"note-wikilink\" data-note=\"plan\" data-note-id=\"3\">plan</a></p>\n"
        );
        assert_eq!(render_with(md, RenderMode::Copy), "<p>plan</p>\n");
        // A later `---` pair is still a rule and a heading.
        assert_eq!(
            render_with("x\n\n---\na\n---", RenderMode::Copy),
            "<p>x</p>\n<hr />\n<h2 id=\"a\">a</h2>\n"
        );
    }

    #[test]
    fn read_mode_renders_tags_and_wikilinks_as_data_anchors() {
        let html = render_with(
            "See #Acme/Web, [[plan]] and [[Plan|the plan]] or [[Missing]].",
            RenderMode::Read,
        );
        assert_eq!(
            html,
            "<p>See <a href=\"#\" class=\"note-tag\" data-tag=\"acme/web\">#Acme/Web</a>, \
             <a href=\"#\" class=\"note-wikilink\" data-note=\"plan\" data-note-id=\"3\">plan</a> and \
             <a href=\"#\" class=\"note-wikilink\" data-note=\"Plan\" data-note-id=\"3\">the plan</a> or \
             <a href=\"#\" class=\"note-wikilink\" data-note=\"Missing\" data-unresolved=\"\">Missing</a>.</p>\n"
        );
    }

    #[test]
    fn read_mode_renders_chips_and_unknown_ids_as_plain_tags() {
        let html = render_with("#issue/12 #task/5 #task/99 #issue/7", RenderMode::Read);
        assert_eq!(
            html,
            "<p><a href=\"#\" class=\"note-chip note-chip-issue\" data-tag=\"issue/12\">Login &lt;bug&gt;</a> \
             <a href=\"#\" class=\"note-chip note-chip-task\" data-tag=\"task/5\" data-status=\"open\">Call Åsa</a> \
             <a href=\"#\" class=\"note-tag\" data-tag=\"task/99\">#task/99</a> \
             <a href=\"#\" class=\"note-tag\" data-tag=\"issue/7\">#issue/7</a></p>\n"
        );
    }

    #[test]
    fn read_mode_escapes_titles_and_keeps_raw_html_escaped() {
        let html = render_with(
            "[[A \"q\" & <co]] <b onclick=x>#t</b> `#code` &amp; #x",
            RenderMode::Read,
        );
        assert!(html.contains(
            "<a href=\"#\" class=\"note-wikilink\" data-note=\"A &quot;q&quot; &amp; &lt;co\" data-note-id=\"4\">A &quot;q&quot; &amp; &lt;co</a>"
        ), "{html}");
        assert!(html.contains("&lt;b onclick=x&gt;<a href=\"#\" class=\"note-tag\" data-tag=\"t\">#t</a>&lt;/b&gt;"), "{html}");
        assert!(html.contains("<code>#code</code> &amp; <a"), "{html}");
        assert!(!html.contains("<b"), "{html}");
    }

    #[test]
    fn read_mode_handles_tables_headings_and_formatting() {
        let html = render_with(
            "# Title #tag\n\n| a |\n|---|\n| [[Plan\\|alias]] x |\n\n*[[plan]]* [ok](https://a.se/#x)",
            RenderMode::Read,
        );
        assert!(
            html.contains(
                "<h1 id=\"title-tag\">Title <a href=\"#\" class=\"note-tag\" data-tag=\"tag\">#tag</a></h1>"
            ),
            "{html}"
        );
        assert!(html.contains("<td><a href=\"#\" class=\"note-wikilink\" data-note=\"Plan\" data-note-id=\"3\">alias</a> x</td>"), "{html}");
        assert!(
            html.contains("<em><a href=\"#\" class=\"note-wikilink\" data-note=\"plan\""),
            "{html}"
        );
        assert!(
            html.contains("<a href=\"https://a.se/#x\">ok</a>"),
            "{html}"
        );
    }

    #[test]
    fn copy_mode_writes_tags_links_and_chips_as_plain_text() {
        let html = render_with(
            "#Acme [[Plan|the plan]] [[Missing]] #issue/12 #task/5 #task/99 <i>",
            RenderMode::Copy,
        );
        assert_eq!(
            html,
            "<p>#Acme the plan Missing Login &lt;bug&gt; Call Åsa #task/99 &lt;i&gt;</p>\n"
        );
    }

    #[tokio::test]
    async fn inner_render_resolves_against_the_database() {
        let pool = crate::test_db().await;
        sqlx::raw_sql(
            "INSERT INTO customers (id, Name) VALUES (1, 'Acme');
             INSERT INTO projects (id, CustomerId, Name) VALUES (1, 1, 'Web');
             INSERT INTO issues (id, ProjectId, Title) VALUES (12, 1, 'Login bug');
             INSERT INTO tasks (id, Title, Done, CreatedAt, UpdatedAt) VALUES (5, 'Ship', 1, 'x', 'x');
             INSERT INTO notes (id, Title, CreatedAt, UpdatedAt) VALUES (3, 'Åsa', 'x', 'x');",
        )
        .execute(&pool)
        .await
        .unwrap();
        let html = inner_render_markdown("[[ÅSA]] #issue/12 #task/5", RenderMode::Read, &pool)
            .await
            .unwrap();
        assert!(
            html.contains("data-note=\"ÅSA\" data-note-id=\"3\">ÅSA</a>"),
            "{html}"
        );
        assert!(
            html.contains("data-tag=\"issue/12\">Login bug</a>"),
            "{html}"
        );
        assert!(html.contains("data-status=\"done\">Ship</a>"), "{html}");
        let copy = inner_render_markdown("[[ÅSA]] #task/5", RenderMode::Copy, &pool)
            .await
            .unwrap();
        assert_eq!(copy, "<p>ÅSA Ship</p>\n");
    }

    // ── Callouts ──────────────────────────────────────────────────────────────

    /// The visible text of an HTML fragment, whitespace collapsed.
    fn shown(html: &str) -> String {
        let mut text = String::new();
        let mut in_tag = false;
        for c in html.chars() {
            match c {
                '<' => in_tag = true,
                '>' => in_tag = false,
                c if !in_tag => text.push(c),
                _ => {}
            }
        }
        text.split_whitespace().collect::<Vec<_>>().join(" ")
    }

    /// (style, title line, body) of each callout in `html`, in source order.
    fn callouts_in(html: &str) -> Vec<(String, String, String)> {
        const OPEN: &str = "<blockquote class=\"callout callout-";
        html.match_indices(OPEN)
            .map(|(at, _)| {
                let quote = &html[at..];
                // Up to the `</blockquote>` that closes this one.
                let mut depth = 0;
                let (end, _) = quote
                    .match_indices('<')
                    .find(|(i, _)| {
                        if quote[*i..].starts_with("<blockquote") {
                            depth += 1;
                        } else if quote[*i..].starts_with("</blockquote>") {
                            depth -= 1;
                        }
                        depth == 0
                    })
                    .unwrap();
                let (open, rest) = quote[..end]
                    .split_once("<p class=\"callout-title\">")
                    .unwrap();
                let (title, body) = rest.split_once("</p>").unwrap();
                let style = open[OPEN.len()..].split('"').next().unwrap();
                (style.to_string(), shown(title), shown(body))
            })
            .collect()
    }

    #[test]
    fn callouts_match_the_shared_cases() {
        let cases: serde_json::Value =
            serde_json::from_str(include_str!("../../../tests/fixtures/callout-cases.json"))
                .unwrap();
        for case in cases["cases"].as_array().unwrap() {
            let name = case["name"].as_str().unwrap();
            let md = case["md"].as_str().unwrap();
            let html = render_with(md, RenderMode::Read);
            let expected: Vec<_> = case["callouts"]
                .as_array()
                .unwrap()
                .iter()
                .map(|c| {
                    let title = c["title"].as_str().unwrap();
                    let fallback = if title.is_empty() {
                        c["label"].as_str().unwrap()
                    } else {
                        title
                    };
                    (
                        c["style"].as_str().unwrap().to_string(),
                        c["shown"].as_str().unwrap_or(fallback).to_string(),
                        c["body"].as_str().unwrap().to_string(),
                    )
                })
                .collect();
            assert_eq!(callouts_in(&html), expected, "{name}: {html}");
            if expected.is_empty() {
                assert!(shown(&html).contains("[!"), "{name}: {html}");
            }
        }
    }

    #[test]
    fn callout_read_markup() {
        assert_eq!(
            to_html("> [!Important] Sign it\n> Today.\n\n> [!foo]\n"),
            "<blockquote class=\"callout callout-important\">\n<p class=\"callout-title\">Sign it</p>\n\
             <p>Today.</p>\n</blockquote>\n\
             <blockquote class=\"callout callout-note\">\n<p class=\"callout-title\">Foo</p>\n</blockquote>\n"
        );
    }

    #[test]
    fn callouts_work_with_windows_line_endings_and_after_frontmatter() {
        let html = to_html("---\na: b\n---\n> [!tip]\r\n> x\r\n");
        assert!(
            html.contains("<p class=\"callout-title\">Tip</p>\n<p>x</p>"),
            "{html}"
        );
    }

    #[test]
    fn copy_mode_writes_a_callout_as_a_quote_with_a_bold_title() {
        assert_eq!(
            render_with(
                "> [!warning] Ask #acme and [[plan]]\n> Body.\n\n> [!note]-\n> More.",
                RenderMode::Copy
            ),
            "<blockquote>\n<p><strong>Ask #acme and plan</strong></p>\n<p>Body.</p>\n</blockquote>\n\
             <blockquote>\n<p><strong>Note</strong></p>\n<p>More.</p>\n</blockquote>\n"
        );
    }

    #[test]
    fn callout_titles_are_escaped_and_follow_the_link_rules() {
        for mode in [RenderMode::Read, RenderMode::Copy] {
            let html = render_with(
                "> [!note] <img src=x onerror=alert(1)> \"q\" & [x](javascript:alert(1))",
                mode,
            );
            assert!(!html.contains("<img"), "{html}");
            assert!(!html.contains("<a"), "{html}");
            assert!(!html.contains("javascript"), "{html}");
            assert!(
                html.contains("&lt;img src=x onerror=alert(1)&gt; \"q\" &amp; x"),
                "{html}"
            );
        }
        // The type can't carry markup into the class or the label.
        let html = to_html("> [!\"><script>]\n");
        assert!(!html.contains("<script"), "{html}");
        assert!(!html.contains("callout"), "{html}");
    }
}
