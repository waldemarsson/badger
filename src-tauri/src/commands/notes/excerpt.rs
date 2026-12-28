//! Plain-text previews of note bodies.

use super::MAX_EXCERPT_CHARS;

/// Strips one leading markdown marker (heading, quote, list, task, table pipe).
pub(super) fn strip_marker(line: &str) -> Option<&str> {
    let line = line.trim_start();
    let after_word = |rest: &str| -> Option<usize> {
        // marker must be followed by whitespace or end of line
        match rest.chars().next() {
            None => Some(0),
            Some(c) if c.is_whitespace() => Some(c.len_utf8()),
            _ => None,
        }
    };
    if line.starts_with('#') {
        let hashes = line.chars().take_while(|&c| c == '#').count();
        if hashes <= 6 {
            if let Some(skip) = after_word(&line[hashes..]) {
                return Some(&line[hashes + skip..]);
            }
        }
        return None;
    }
    if let Some(rest) = line.strip_prefix('>') {
        return Some(rest);
    }
    if let Some(rest) = line.strip_prefix('|') {
        return Some(rest);
    }
    for marker in ["- ", "* ", "+ "] {
        if let Some(rest) = line.strip_prefix(marker) {
            return Some(rest);
        }
    }
    if matches!(line, "-" | "*" | "+") {
        return Some("");
    }
    for marker in ["[ ]", "[x]", "[X]"] {
        if let Some(rest) = line.strip_prefix(marker) {
            if let Some(skip) = after_word(rest) {
                return Some(&rest[skip..]);
            }
        }
    }
    let digits = line.chars().take_while(char::is_ascii_digit).count();
    if (1..=9).contains(&digits) {
        let rest = &line[digits..];
        if let Some(rest) = rest.strip_prefix('.').or_else(|| rest.strip_prefix(')')) {
            if let Some(skip) = after_word(rest) {
                return Some(&rest[skip..]);
            }
        }
    }
    None
}

fn is_fence(line: &str) -> bool {
    line.starts_with("```") || line.starts_with("~~~")
}

/// A GFM table delimiter row (`| --- | :-: |`) or a thematic break made of `-`.
fn is_delimiter_row(line: &str) -> bool {
    line.contains('-')
        && line
            .chars()
            .all(|c| matches!(c, '-' | ':' | '|') || c.is_whitespace())
}

/// A setext H1 underline (`===`); `---` is already skipped as a delimiter row.
fn is_setext_underline(line: &str) -> bool {
    !line.is_empty() && line.chars().all(|c| c == '=')
}

/// Plain-text preview: the first non-empty body line that is not a code fence, table
/// delimiter row or setext underline, with leading markers stripped, at most 120 chars.
/// A leading heading that repeats the title is skipped, so the list doesn't show it twice.
/// Frontmatter and callout markers are skipped too.
pub fn excerpt(body: &str, title: &str) -> String {
    let body = crate::callouts::strip_markers(&body[crate::frontmatter::body_start(body)..]);
    let lines: Vec<&str> = body.lines().map(str::trim).collect();
    let mut first = true;
    for (i, &line) in lines.iter().enumerate() {
        if line.is_empty() || is_fence(line) || is_delimiter_row(line) || is_setext_underline(line)
        {
            continue;
        }
        let is_heading = line.starts_with('#')
            || lines
                .get(i + 1)
                .is_some_and(|next| is_setext_underline(next) || is_delimiter_row(next));
        let mut text = line;
        while let Some(rest) = strip_marker(text) {
            text = rest.trim_start();
        }
        let text = text.strip_suffix('|').unwrap_or(text).trim();
        if text.is_empty() {
            continue;
        }
        let repeats_title = first && is_heading && text.to_lowercase() == title.to_lowercase();
        first = false;
        if repeats_title {
            continue;
        }
        let truncated: String = text.chars().take(MAX_EXCERPT_CHARS).collect();
        return truncated.trim_end().to_string();
    }
    String::new()
}
