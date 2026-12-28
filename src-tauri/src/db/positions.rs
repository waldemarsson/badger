//! Manual order for folders and notes restored from backups made before it existed.

use sqlx::SqliteConnection;
use std::cmp::Ordering;

/// Numbers notes densely (0..n per folder) in the order the tree used before manual
/// sorting, for restoring older backups: pinned first, then most recently updated, then id.
pub async fn backfill_note_positions(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE notes SET Position = (
             SELECT r.Pos FROM (
                 SELECT id, ROW_NUMBER() OVER (
                     PARTITION BY FolderId ORDER BY Pinned DESC, UpdatedAt DESC, id
                 ) - 1 AS Pos
                 FROM notes
             ) r WHERE r.id = notes.id
         )",
    )
    .execute(conn)
    .await?;
    Ok(())
}

/// Folders per parent: A–Z by [`compare_folder_names`], then id.
pub async fn backfill_folder_positions(conn: &mut SqliteConnection) -> Result<(), sqlx::Error> {
    let mut folders: Vec<(i64, Option<i64>, String)> =
        sqlx::query_as("SELECT id, ParentId, Name FROM folders")
            .fetch_all(&mut *conn)
            .await?;
    folders.sort_by(|a, b| {
        a.1.cmp(&b.1)
            .then_with(|| compare_folder_names(&a.2, &b.2))
            .then_with(|| a.0.cmp(&b.0))
    });
    let mut parent: Option<Option<i64>> = None;
    let mut position = 0_i64;
    for (id, parent_id, _) in folders {
        if parent != Some(parent_id) {
            parent = Some(parent_id);
            position = 0;
        }
        sqlx::query("UPDATE folders SET Position = ? WHERE id = ?")
            .bind(position)
            .bind(id)
            .execute(&mut *conn)
            .await?;
        position += 1;
    }
    Ok(())
}

/// A token of a name for [`compare_folder_names`]: a run of digits or a single character.
enum NameToken<'a> {
    Number(&'a str),
    Char(char),
}

fn name_tokens(name: &str) -> Vec<NameToken<'_>> {
    let mut tokens = Vec::new();
    let mut rest = name;
    while let Some(c) = rest.chars().next() {
        if c.is_ascii_digit() {
            let end = rest
                .find(|ch: char| !ch.is_ascii_digit())
                .unwrap_or(rest.len());
            tokens.push(NameToken::Number(&rest[..end]));
            rest = &rest[end..];
        } else {
            tokens.push(NameToken::Char(c));
            rest = &rest[c.len_utf8()..];
        }
    }
    tokens
}

/// Sort key of a non-digit character: (class, weight). Spaces and punctuation (class 0)
/// sort before digits (class 1) and letters (class 2). Letters ignore case and most
/// accents; å, ä, ö (and æ, ø) follow z as in Swedish.
fn char_key(c: char) -> (u8, u32) {
    let lower = c.to_lowercase().next().unwrap_or(c);
    let folded = match lower {
        'à' | 'á' | 'â' | 'ã' | 'ā' => 'a',
        'ç' | 'č' => 'c',
        'è' | 'é' | 'ê' | 'ë' | 'ē' => 'e',
        'ì' | 'í' | 'î' | 'ï' => 'i',
        'ñ' | 'ń' => 'n',
        'ò' | 'ó' | 'ô' | 'õ' => 'o',
        'ù' | 'ú' | 'û' => 'u',
        'ü' | 'ý' | 'ÿ' => 'y',
        'š' => 's',
        'ž' => 'z',
        'æ' => 'ä',
        'ø' => 'ö',
        other => other,
    };
    match folded {
        'a'..='z' => (2, folded as u32 - 'a' as u32),
        'å' => (2, 26),
        'ä' => (2, 27),
        'ö' => (2, 28),
        other if other.is_alphabetic() => (2, 1000 + other as u32),
        other => (0, other as u32),
    }
}

/// Compares two runs of ASCII digits by value ("2" < "10"; "007" == "7").
fn compare_numbers(a: &str, b: &str) -> Ordering {
    let a = a.trim_start_matches('0');
    let b = b.trim_start_matches('0');
    a.len().cmp(&b.len()).then_with(|| a.cmp(b))
}

/// Folder-name order approximating the old A–Z tree in a Swedish locale: case-insensitive,
/// numbers compared by value ("Work 2" before "Work 10"), å < ä < ö after z.
pub fn compare_folder_names(a: &str, b: &str) -> Ordering {
    let (left, right) = (name_tokens(a), name_tokens(b));
    for (x, y) in left.iter().zip(&right) {
        let order = match (x, y) {
            (NameToken::Number(m), NameToken::Number(n)) => compare_numbers(m, n),
            (NameToken::Number(_), NameToken::Char(c)) => (1, 0).cmp(&char_key(*c)),
            (NameToken::Char(c), NameToken::Number(_)) => char_key(*c).cmp(&(1, 0)),
            (NameToken::Char(c), NameToken::Char(d)) => char_key(*c).cmp(&char_key(*d)),
        };
        if order != Ordering::Equal {
            return order;
        }
    }
    left.len().cmp(&right.len())
}
