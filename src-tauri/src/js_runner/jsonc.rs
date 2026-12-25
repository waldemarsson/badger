//! Comments and trailing commas in JSON notes, for the playground's `note()`: blanked out
//! here, then parsed (and validated) by the engine's `JSON.parse`. Accepts what the editor
//! does (`src/lib/json-format.ts`); both pass `tests/fixtures/jsonc-cases.json`.

/// `body` with every comment and trailing comma outside strings replaced by spaces, so
/// `JSON.parse` takes it. Anything else that isn't JSON (`[,]`, an unclosed comment) is left
/// for `JSON.parse` to refuse.
pub(super) fn to_plain_json(body: String) -> String {
    let mut bytes = body.into_bytes();
    let len = bytes.len();
    // The last byte that is neither whitespace nor comment, and a comma that is a trailing
    // one if a closing bracket comes next.
    let mut last = b'[';
    let mut comma = None;
    let mut i = 0;
    while i < len {
        let start = i;
        let byte = bytes[i];
        i += 1;
        match (byte, bytes.get(i).copied()) {
            (b' ' | b'\t' | b'\n' | b'\r', _) => continue,
            (b'/', Some(b'/')) => {
                // The editor ends a line at a lone `\r` too.
                while i < len && !matches!(bytes[i], b'\n' | b'\r') {
                    i += 1;
                }
                bytes[start..i].fill(b' ');
                continue;
            }
            (b'/', Some(b'*')) => {
                let Some(end) = bytes[i + 1..].windows(2).position(|w| w == b"*/") else {
                    break;
                };
                i += 1 + end + 2;
                bytes[start..i].fill(b' ');
                continue;
            }
            (b'"', _) => {
                while i < len && bytes[i] != b'"' {
                    i += if bytes[i] == b'\\' { 2 } else { 1 };
                }
                i += 1;
            }
            (b']' | b'}', _) => {
                if let Some(at) = comma {
                    bytes[at] = b' ';
                }
            }
            _ => {}
        }
        // `[,]` and `[1,,]` have no value before the comma: not a trailing one.
        comma = (byte == b',' && !matches!(last, b'[' | b'{' | b',')).then_some(start);
        last = byte;
    }
    // Only whole comments and ASCII commas were replaced, so this is always valid UTF-8.
    String::from_utf8(bytes).unwrap_or_default()
}
