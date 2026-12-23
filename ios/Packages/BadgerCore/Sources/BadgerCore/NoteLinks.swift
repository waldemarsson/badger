import Foundation

/// A `#tag` or `[[wikilink]]` found in a note body.
public struct NoteRef: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case tag, link
    }

    public var kind: Kind
    /// The tag without `#`, or the trimmed title; lowercased.
    public var target: String
    /// Unicode scalar range of the whole `#tag` or `[[…]]` (a frontmatter tag: its value).
    public var range: Range<Int>
    /// The tag after `#`, or the trimmed title inside the brackets.
    public var targetRange: Range<Int>
    /// Trimmed wikilink alias (`[[Title|alias]]`); `nil` for tags and empty aliases.
    public var alias: String?
}

/// `#tags` and `[[wikilinks]]` in note markdown (Obsidian syntax), ported from
/// `src-tauri/src/note_links.rs`; both pass `tests/fixtures/note-links-cases.json`. One extractor
/// feeds indexing (`note_refs`), the Read view and rename rewriting. Code, links, autolinks and
/// raw HTML are skipped.
public enum NoteLinksExtractor {
    /// All tags and wikilinks in `source`, in source order. Frontmatter `tags:` values come first.
    public static func extract(_ source: String) -> [NoteRef] {
        extract(Array(source.unicodeScalars))
    }

    static func extract(_ src: [Unicode.Scalar]) -> [NoteRef] {
        let scanner = MarkdownScanner(src, from: FrontmatterParser.bodyStart(src))
        return frontmatterTags(src) + scanner.inlineRegions.flatMap { refs(in: $0, scanner) }
    }

    /// The tags of the note `scanner` has parsed that are not in `known`, the one at `typed` left out.
    /// Fast enough for every keystroke: a line's inline structure, the slow part, is parsed only when
    /// the line may hold a tag not found yet.
    static func newTags(_ scanner: MarkdownScanner, typed: Int, known: Set<String>) -> Set<String> {
        let src = scanner.src
        var found: Set<String> = []
        func add(_ refs: [NoteRef]) {
            for ref in refs where ref.kind == .tag && ref.range.lowerBound != typed && !known.contains(ref.target) {
                found.insert(ref.target)
            }
        }
        add(frontmatterTags(src))
        for region in scanner.inlineRegions {
            let mayHoldNewTag = region.contains { line in
                line.contains { at in
                    guard src[at] == "#", let tag = parseTag(src, at, line.upperBound)?.target else { return false }
                    return !known.contains(tag) && !found.contains(tag)
                }
            }
            if mayHoldNewTag { add(refs(in: region, scanner)) }
        }
        return found
    }

    private static func frontmatterTags(_ src: [Unicode.Scalar]) -> [NoteRef] {
        FrontmatterParser.tagRanges(src).compactMap { range in
            let value: [Unicode.Scalar] = ["#"] + Array(src[range])
            // The whole value must be the tag: `a.b` or `a b` is not one.
            guard var tag = parseTag(value, 0, value.count), tag.range.count == range.count + 1 else { return nil }
            tag.range = range
            tag.targetRange = range
            return tag
        }
    }

    private static func refs(in region: [Range<Int>], _ scanner: MarkdownScanner) -> [NoteRef] {
        let spans = scanner.inline(region)
        return spans.textRuns.flatMap { run in
            scanRun(spans.chars, run).map { ref in
                var ref = ref
                ref.range = spans.map[ref.range.lowerBound]..<(spans.map[ref.range.upperBound - 1] + 1)
                ref.targetRange =
                    ref.targetRange.isEmpty
                    ? ref.range
                    : spans.map[ref.targetRange.lowerBound]..<(spans.map[ref.targetRange.upperBound - 1] + 1)
                return ref
            }
        }
    }

    /// Letters and digits (any script), `_`, `-` and `/` (nesting).
    public static func isTagChar(_ c: Unicode.Scalar) -> Bool {
        isAlphanumeric(c) || c == "_" || c == "-" || c == "/"
    }

    /// The normalized tag when `term` (a search term) is a `#tag`, e.g. `#Acme,` → `acme`.
    public static func tagTerm(_ term: String) -> String? {
        let scalars = Array(term.unicodeScalars)
        guard scalars.first == "#" else { return nil }
        return parseTag(scalars, 0, scalars.count)?.target
    }

    /// Whether `tag` (normalized) is `filter` or nested below it (`acme/web` under `acme`).
    public static func tagMatches(_ tag: String, _ filter: String) -> Bool {
        tag == filter || tag.hasPrefix(filter + "/")
    }

    /// `body` with wikilinks to `oldTitle` (case-insensitively) retargeted at `newTitle`, aliases
    /// kept; `nil` when nothing changed. Links in code, links and HTML are left alone.
    public static func rewriteWikilinks(in body: String, from oldTitle: String, to newTitle: String) -> String? {
        let src = Array(body.unicodeScalars)
        let old = oldTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let edits = extract(src).filter {
            $0.kind == .link && $0.target == old && FrontmatterParser.string(src, $0.targetRange) != newTitle
        }
        guard !edits.isEmpty else { return nil }
        var out = String.UnicodeScalarView()
        var pos = 0
        for edit in edits {
            out.append(contentsOf: src[pos..<edit.targetRange.lowerBound])
            out.append(contentsOf: newTitle.unicodeScalars)
            pos = edit.targetRange.upperBound
        }
        out.append(contentsOf: src[pos...])
        return String(out)
    }

    // MARK: Scanning

    static func isAlphanumeric(_ c: Unicode.Scalar) -> Bool {
        if c.isASCII {
            return ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c)
        }
        return c.properties.isAlphabetic || c.properties.numericType != nil
    }

    /// Scans one run of text (`s[run]`) for tags and wikilinks, like `scan_run` on the Mac.
    static func scanRun(_ s: [Unicode.Scalar], _ run: Range<Int>) -> [NoteRef] {
        var out: [NoteRef] = []
        var i = run.lowerBound
        var prev: Unicode.Scalar?
        func escaped(_ pos: Int) -> Bool { pos > 0 && s[pos - 1] == "\\" }
        while i < run.upperBound {
            let c = s[i]
            if prev == nil || prev?.isFastWhitespace == true {
                // A bare URL (`scheme://…`) is one token: no tags or links inside it.
                var end = i
                while end < run.upperBound && !s[end].isFastWhitespace { end += 1 }
                if containsSchemeSeparator(s, i..<end) {
                    prev = s[end - 1]
                    i = end
                    continue
                }
            }
            if c == "[", i + 1 < run.upperBound, s[i + 1] == "[", prev != "!", !escaped(i),
                let ref = parseWikilink(s, i, run.upperBound)
            {
                i = ref.range.upperBound
                prev = "]"
                out.append(ref)
                continue
            }
            let boundary = prev == nil || prev?.isFastWhitespace == true || prev == "("
            if c == "#", boundary, !escaped(i), let ref = parseTag(s, i, run.upperBound) {
                i = ref.range.upperBound
                prev = s[i - 1]
                out.append(ref)
                continue
            }
            prev = c
            i += 1
        }
        return out
    }

    private static func containsSchemeSeparator(_ s: [Unicode.Scalar], _ range: Range<Int>) -> Bool {
        var index = range.lowerBound
        while index + 2 < range.upperBound {
            if s[index] == ":" && s[index + 1] == "/" && s[index + 2] == "/" { return true }
            index += 1
        }
        return false
    }

    /// `[[Title]]` / `[[Title|alias]]` at `at`, within `s[..<end]`.
    private static func parseWikilink(_ s: [Unicode.Scalar], _ at: Int, _ end: Int) -> NoteRef? {
        var close = at + 2
        while close + 1 < end && !(s[close] == "]" && s[close + 1] == "]") { close += 1 }
        guard close + 1 < end else { return nil }
        let inner = (at + 2)..<close
        if inner.contains(where: { "[]#\n\r".unicodeScalars.contains(s[$0]) }) { return nil }
        let pipes = inner.filter { s[$0] == "|" }
        guard pipes.count <= 1 else { return nil }
        var titlePart = inner
        var alias: String?
        if let pipe = pipes.first {
            titlePart = inner.lowerBound..<pipe
            // In a table the separator is written `\|`.
            if titlePart.upperBound > titlePart.lowerBound && s[titlePart.upperBound - 1] == "\\" {
                titlePart = titlePart.lowerBound..<(titlePart.upperBound - 1)
            }
            let aliasRange = FrontmatterParser.trim(s, (pipe + 1)..<close)
            alias = aliasRange.isEmpty ? nil : FrontmatterParser.string(s, aliasRange)
        }
        let title = FrontmatterParser.trim(s, titlePart)
        guard !title.isEmpty else { return nil }
        return NoteRef(
            kind: .link, target: FrontmatterParser.string(s, title).lowercased(), range: at..<(close + 2),
            targetRange: title, alias: alias)
    }

    /// `#tag` at `at`, within `s[..<end]`. A trailing `/` is not part of the tag; a tag must not
    /// start with `/` or be digits only.
    private static func parseTag(_ s: [Unicode.Scalar], _ at: Int, _ end: Int) -> NoteRef? {
        var stop = at + 1
        while stop < end && isTagChar(s[stop]) { stop += 1 }
        while stop > at + 1 && s[stop - 1] == "/" { stop -= 1 }
        let body = (at + 1)..<stop
        guard !body.isEmpty, s[body.lowerBound] != "/",
            !body.allSatisfy({ s[$0].properties.numericType != nil })
        else { return nil }
        return NoteRef(
            kind: .tag, target: FrontmatterParser.string(s, body).lowercased(), range: at..<stop, targetRange: body,
            alias: nil)
    }
}

extension Unicode.Scalar {
    /// `properties.isWhitespace` with an ASCII fast path: parsers call it on every character.
    var isFastWhitespace: Bool {
        value < 0x80 ? value == 0x20 || (0x09...0x0D).contains(value) : properties.isWhitespace
    }
}
