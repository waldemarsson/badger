//! Callouts (Obsidian and GitHub style): a quote whose first line starts with `[!type]`.
//! pulldown-cmark's `ENABLE_GFM` only takes a marker alone on its line and five types, so
//! the marker is read from the source instead. Text after it is the title.
//!
//! The editor's twin is `src/lib/callouts.ts`; both pass
//! `tests/fixtures/callout-cases.json`.

use pulldown_cmark::{Event, Options, Parser, Tag};
use std::borrow::Cow;
use std::ops::Range;

/// Types with a style of their own; any other uses the first.
const STYLES: [&str; 5] = ["note", "tip", "important", "warning", "caution"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Marker {
    /// The type, lowercased.
    kind: String,
    /// `[!type]`, a fold sign and the spaces after it.
    pub range: Range<usize>,
}

impl Marker {
    pub fn style(&self) -> &'static str {
        STYLES
            .into_iter()
            .find(|s| *s == self.kind)
            .unwrap_or(STYLES[0])
    }

    /// The type's name, shown when there is no title.
    pub fn label(&self) -> String {
        let mut chars = self.kind.chars();
        chars.next().map_or_else(String::new, |first| {
            first.to_uppercase().chain(chars).collect()
        })
    }
}

/// The marker on the first line of the quote whose `>` is at `quote`.
pub fn marker(markdown: &str, quote: usize) -> Option<Marker> {
    let rest = markdown[quote..].strip_prefix('>')?;
    let rest = rest.strip_prefix([' ', '\t']).unwrap_or(rest);
    let text = rest.trim_start_matches(' ');
    // Four spaces or more are indented code.
    if rest.len() - text.len() > 3 {
        return None;
    }
    let line = text.split(['\n', '\r']).next()?;
    let (kind, after) = line.strip_prefix("[!")?.split_once(']')?;
    if kind.is_empty()
        || !kind
            .chars()
            .all(|c| c.is_alphanumeric() || c == '-' || c == '_')
    {
        return None;
    }
    let after = after.strip_prefix(['+', '-']).unwrap_or(after);
    if !(after.is_empty() || after.starts_with([' ', '\t'])) {
        return None;
    }
    let start = markdown.len() - text.len();
    let length = line.len() - after.trim_start_matches([' ', '\t']).len();
    Some(Marker {
        kind: kind.to_lowercase(),
        range: start..start + length,
    })
}

/// `markdown` without its callout markers, for the notes list's excerpt.
pub fn strip_markers(markdown: &str) -> Cow<'_, str> {
    if !markdown.contains("[!") {
        return Cow::Borrowed(markdown);
    }
    let mut out = String::with_capacity(markdown.len());
    let mut kept = 0;
    let options = Options::ENABLE_TABLES | Options::ENABLE_TASKLISTS;
    for (event, range) in Parser::new_ext(markdown, options).into_offset_iter() {
        if let Event::Start(Tag::BlockQuote(_)) = event {
            if let Some(found) = marker(markdown, range.start) {
                out.push_str(&markdown[kept..found.range.start]);
                kept = found.range.end;
            }
        }
    }
    out.push_str(&markdown[kept..]);
    Cow::Owned(out)
}
