import Foundation

/// YAML frontmatter at the top of a markdown note, ported from `src-tauri/src/frontmatter.rs`
/// (both pass `tests/fixtures/frontmatter-cases.json`).
///
/// Only a block at the very start counts: a `---` line, then lines up to the first `---` or `...`
/// line (trailing spaces allowed on both). `tags:` feed the tag index and `aliases:` resolve
/// wikilinks. Values use a small YAML subset: `key: a`, `key: a, b`, `key: [a, "b"]` or a block
/// list (`- a` lines below `key:`); keys match case-insensitively; anything else is ignored.
///
/// Offsets are Unicode scalar offsets into the source.
public enum FrontmatterParser {
    /// `0..<body` is the block with its closing line; `inner` the lines between the delimiters.
    public struct Block: Equatable, Sendable {
        public var inner: Range<Int>
        public var body: Int
    }

    /// The frontmatter block at the start of `source`, if it has one.
    public static func parse(_ source: String) -> Block? {
        parse(Array(source.unicodeScalars))
    }

    /// The text after the frontmatter block (the whole source when there is none).
    public static func body(of source: String) -> String {
        let scalars = Array(source.unicodeScalars)
        return string(scalars, bodyStart(scalars)..<scalars.count)
    }

    /// The raw lines between the delimiters, `nil` without frontmatter (the Read view's muted block).
    public static func innerText(of source: String) -> String? {
        let scalars = Array(source.unicodeScalars)
        return parse(scalars).map { string(scalars, $0.inner) }
    }

    /// The `tags:` values, a leading `#` dropped.
    public static func tags(_ source: String) -> [String] {
        let scalars = Array(source.unicodeScalars)
        return tagRanges(scalars).map { string(scalars, $0) }
    }

    /// The `aliases:` values, as written. Plain values split on commas.
    public static func aliases(_ source: String) -> [String] {
        let scalars = Array(source.unicodeScalars)
        return values(scalars, key: "aliases") { $0 == "," }.map { string(scalars, $0) }
    }

    // MARK: Scalar level

    static func parse(_ src: [Unicode.Scalar]) -> Block? {
        let (first, firstEnd) = nextLine(src, 0)
        if !isDelimiter(src[first], closing: false) || (firstEnd == src.count && src.last != "\n") {
            return nil
        }
        let innerStart = firstEnd
        var at = firstEnd
        while at < src.count {
            let (line, next) = nextLine(src, at)
            if isDelimiter(src[line], closing: true) {
                return Block(inner: innerStart..<at, body: next)
            }
            at = next
        }
        return nil
    }

    static func bodyStart(_ src: [Unicode.Scalar]) -> Int {
        parse(src)?.body ?? 0
    }

    /// Ranges of the `tags:` values, a leading `#` excluded. Plain values split on commas and
    /// whitespace; whether one is a valid tag is the caller's call.
    static func tagRanges(_ src: [Unicode.Scalar]) -> [Range<Int>] {
        values(src, key: "tags") { $0 == "," || $0.properties.isWhitespace }
            .map { src[$0.lowerBound] == "#" ? ($0.lowerBound + 1)..<$0.upperBound : $0 }
            .filter { !$0.isEmpty }
    }

    /// The line at `at` without its line ending (`\n`, `\r\n`), and where the next one starts.
    private static func nextLine(_ src: [Unicode.Scalar], _ at: Int) -> (Range<Int>, Int) {
        var end = at
        while end < src.count && src[end] != "\n" { end += 1 }
        let next = end < src.count ? end + 1 : src.count
        let content = end > at && src[end - 1] == "\r" ? end - 1 : end
        return (at..<content, next)
    }

    private static func isDelimiter(_ line: ArraySlice<Unicode.Scalar>, closing: Bool) -> Bool {
        var trimmed = line
        while trimmed.last == " " { trimmed = trimmed.dropLast() }
        let text = String(String.UnicodeScalarView(trimmed))
        return text == "---" || (closing && text == "...")
    }

    private static func values(
        _ src: [Unicode.Scalar], key: String, split: (Unicode.Scalar) -> Bool
    ) -> [Range<Int>] {
        guard let block = parse(src) else { return [] }
        var out: [Range<Int>] = []
        var at = block.inner.lowerBound
        var inList = false
        while at < block.inner.upperBound {
            let (line, next) = nextLine(src, at)
            at = next
            if inList {
                let start = firstNonWhitespace(src, line)
                if start < line.upperBound && src[start] == "-" {
                    let item = (start + 1)..<line.upperBound
                    if item.isEmpty || src[item.lowerBound] == " " {
                        pushValue(src, item, &out)
                        continue
                    }
                }
                if start == line.upperBound || src[start] == "#" { continue }
                inList = false
            }
            // A key starts in column 0.
            guard let colon = line.first(where: { src[$0] == ":" }) else { continue }
            let keyRange = line.lowerBound..<colon
            if keyRange.isEmpty == false && (src[keyRange.lowerBound] == " " || src[keyRange.lowerBound] == "\t") {
                continue
            }
            let keyText = string(src, keyRange).trimmingTrailingWhitespace()
            guard keyText.allSatisfy(\.isASCII), keyText.lowercased() == key else { continue }
            let valueRange = (colon + 1)..<line.upperBound
            let trimmed = trim(src, valueRange)
            if trimmed.isEmpty {
                inList = true
            } else if src[trimmed.lowerBound] == "[" && src[trimmed.upperBound - 1] == "]" {
                let open = trimmed.lowerBound + 1
                let close = trimmed.upperBound - 1
                splitInto(src, open..<max(open, close), { $0 == "," }, &out)
            } else if src[trimmed.lowerBound] != "#" {
                splitInto(src, valueRange, split, &out)
            }
        }
        return out
    }

    private static func splitInto(
        _ src: [Unicode.Scalar], _ range: Range<Int>, _ split: (Unicode.Scalar) -> Bool, _ out: inout [Range<Int>]
    ) {
        var from = range.lowerBound
        for index in range where split(src[index]) {
            pushValue(src, from..<index, &out)
            from = index + 1
        }
        pushValue(src, from..<range.upperBound, &out)
    }

    /// Trims whitespace and one pair of matching quotes, then keeps the value if non-empty.
    private static func pushValue(_ src: [Unicode.Scalar], _ range: Range<Int>, _ out: inout [Range<Int>]) {
        var value = trim(src, range)
        if value.count >= 2, let first = src[safe: value.lowerBound], first == "\"" || first == "'",
            src[value.upperBound - 1] == first
        {
            value = trim(src, (value.lowerBound + 1)..<(value.upperBound - 1))
        }
        if !value.isEmpty { out.append(value) }
    }

    private static func firstNonWhitespace(_ src: [Unicode.Scalar], _ range: Range<Int>) -> Int {
        range.first { !src[$0].properties.isWhitespace } ?? range.upperBound
    }

    static func trim(_ src: [Unicode.Scalar], _ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper && src[lower].properties.isWhitespace { lower += 1 }
        while upper > lower && src[upper - 1].properties.isWhitespace { upper -= 1 }
        return lower..<upper
    }

    static func string(_ src: [Unicode.Scalar], _ range: Range<Int>) -> String {
        String(String.UnicodeScalarView(src[range]))
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension String {
    func trimmingTrailingWhitespace() -> String {
        var scalars = Substring(self).unicodeScalars
        while let last = scalars.last, last.properties.isWhitespace { scalars.removeLast() }
        return String(scalars)
    }
}
