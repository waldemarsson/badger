import Foundation

/// A note body parsed for the Read view: frontmatter, headings, paragraphs, lists with task
/// checkboxes, quotes, code blocks (```` ```calc ```` too, as plain code until `evaluatingCalc()`),
/// tables and rules, with inline emphasis, code, external links, `#tags` and `[[wikilinks]]`. Pure
/// Swift, so it is tested in `BadgerCore` and the view only draws it.
public struct MarkdownDocument: Equatable, Sendable {
    public enum Inline: Equatable, Sendable {
        case text(String)
        case strong([Inline])
        case emphasis([Inline])
        case strikethrough([Inline])
        case code(String)
        /// An `http`, `https` or `mailto` link (an image becomes a link labelled by its alt text).
        case link(text: String, url: String)
        /// `#Acme/Web`: `text` as written, `target` normalized (`acme/web`) for filtering.
        case tag(text: String, target: String)
        /// `[[Title]]` / `[[Title|alias]]`: opens or creates the note titled `title`.
        case wikilink(title: String, alias: String?)
        case lineBreak
    }

    public struct Checkbox: Equatable, Sendable {
        public var checked: Bool
        /// The 0-based index `NoteRepository.toggleCheckbox` takes; `nil` when the line can't be
        /// toggled (an ordered item, or one inside a quote).
        public var index: Int?
    }

    public struct ListItem: Equatable, Sendable {
        public var ordered: Bool
        public var number: Int
        /// Nesting depth, 0 at the top.
        public var level: Int
        public var checkbox: Checkbox?
        public var content: [Inline]
    }

    public enum Block: Equatable, Sendable {
        /// The raw lines between the frontmatter delimiters, shown muted.
        case frontmatter(String)
        case heading(level: Int, [Inline])
        case paragraph([Inline])
        case list([ListItem])
        case quote([Block])
        case code(language: String?, text: String)
        /// A calc block with its results: only `evaluatingCalc()` makes these, for display.
        case calc(source: String, rows: [Calc.Row])
        case html(String)
        /// Header cells, then rows of cells.
        case table(header: [[Inline]], rows: [[[Inline]]])
        case rule
    }

    public private(set) var blocks: [Block]

    public init(parsing source: String) {
        let src = Array(source.unicodeScalars)
        var blocks: [Block] = []
        let frontmatter = FrontmatterParser.parse(src)
        if let frontmatter { blocks.append(.frontmatter(FrontmatterParser.string(src, frontmatter.inner))) }
        let scanner = MarkdownScanner(src, from: frontmatter?.body ?? 0)
        let checkboxes = Self.checkboxIndexes(source)
        var quoted: [Block] = []
        func flushQuote() {
            if !quoted.isEmpty { blocks.append(.quote(quoted)) }
            quoted = []
        }
        for raw in scanner.blocks {
            guard let block = Self.block(raw, scanner, checkboxes) else { continue }
            if raw.quote > 0 {
                Self.append(block, to: &quoted)
            } else {
                flushQuote()
                Self.append(block, to: &blocks)
            }
        }
        flushQuote()
        self.blocks = blocks
    }

    /// The document with its calc blocks (in quotes too) evaluated together, top to bottom.
    public func evaluatingCalc() -> MarkdownDocument {
        var evaluator = CalcEvaluator()
        func evaluated(_ block: Block) -> Block {
            switch block {
            case .code(let language, let text) where Calc.isCalc(info: language):
                .calc(source: text, rows: evaluator.rows(text))
            case .quote(let blocks): .quote(blocks.map(evaluated))
            default: block
            }
        }
        var document = self
        document.blocks = blocks.map(evaluated)
        return document
    }

    /// Joins consecutive list items into one list.
    private static func append(_ block: Block, to blocks: inout [Block]) {
        if case .list(let items) = block, case .list(let previous)? = blocks.last {
            blocks[blocks.count - 1] = .list(previous + items)
        } else {
            blocks.append(block)
        }
    }

    private static func block(_ raw: MarkdownScanner.Block, _ scanner: MarkdownScanner, _ checkboxes: [Int: Int])
        -> Block?
    {
        let text = { (range: Range<Int>) in FrontmatterParser.string(scanner.src, range) }
        switch raw.kind {
        case .heading(let level):
            return .heading(level: level, inlines(scanner.inline(raw.lines), scanner.labels))
        case .paragraph:
            return .paragraph(inlines(scanner.inline(raw.lines), scanner.labels))
        case .listItem(let ordered, let number, let level, let ticked):
            let checkbox = ticked.map { Checkbox(checked: $0, index: checkboxes[raw.lineStart]) }
            return .list([
                ListItem(
                    ordered: ordered, number: number, level: level, checkbox: checkbox,
                    content: inlines(scanner.inline(raw.lines), scanner.labels))
            ])
        case .code(let info):
            let language = info.flatMap { $0.split(separator: " ").first.map(String.init) }
            return .code(language: language, text: raw.lines.map(text).joined(separator: "\n"))
        case .html:
            return .html(raw.lines.map(text).joined(separator: "\n"))
        case .table(let rows):
            let cells = rows.map { row in row.map { inlines(scanner.inline([$0]), scanner.labels) } }
            return .table(header: cells.first ?? [], rows: Array(cells.dropFirst()))
        case .rule:
            return .rule
        case .definition:
            return nil
        }
    }

    /// Source offset of each toggleable checkbox line → its index, counted exactly like
    /// `HandoverRepository.toggleCheckbox(in:index:)` (which note checkboxes use too).
    private static func checkboxIndexes(_ source: String) -> [Int: Int] {
        var out: [Int: Int] = [:]
        var offset = 0
        for (line, raw) in zip(HandoverRepository.lines(of: source), source.components(separatedBy: "\n")) {
            if let index = line.checkbox { out[offset] = index }
            offset += raw.unicodeScalars.count + 1
        }
        return out
    }

    // MARK: Inline

    static func inlines(_ spans: InlineSpans, _ labels: Set<String>) -> [Inline] {
        var builder = InlineBuilder(spans: spans, labels: labels)
        return builder.build()
    }

    /// Whether `url` opens outside the app.
    public static func isExternal(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
    }

    // MARK: Plain text

    /// Plain text for the search index: text and code as written; markers, link and image URLs
    /// dropped (link text and image alt kept); one line per block, table cells separated by spaces.
    public static func plainText(_ source: String) -> String {
        var lines: [String] = []
        func add(_ block: Block) {
            switch block {
            case .frontmatter(let text), .html(let text): lines.append(text)
            case .heading(_, let content), .paragraph(let content): lines.append(plain(content))
            case .list(let items): lines += items.map { plain($0.content) }
            case .quote(let blocks): blocks.forEach(add)
            case .code(_, let text), .calc(let text, _): lines.append(text)
            case .table(let header, let rows):
                lines += ([header] + rows).map { $0.map(plain).joined(separator: " ") }
            case .rule: break
            }
        }
        MarkdownDocument(parsing: source).blocks.forEach(add)
        return lines.joined(separator: "\n").trimmingTrailingWhitespace()
    }

    /// `inlines` as plain text, tags and wikilinks as written.
    public static func plain(_ inlines: [Inline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let text), .code(let text): text
            case .strong(let children), .emphasis(let children), .strikethrough(let children): plain(children)
            case .link(let text, _): text
            case .tag(let text, _): text
            case .wikilink(let title, let alias): alias.map { "[[\(title)|\($0)]]" } ?? "[[\(title)]]"
            case .lineBreak: "\n"
            }
        }.joined()
    }

    // MARK: Excerpt

    /// Longest list excerpt, in characters (`MAX_EXCERPT_CHARS` on the Mac).
    public static let maxExcerptCharacters = 120

    /// The note list's preview, ported from `excerpt` in `src-tauri/src/commands/notes.rs`: the
    /// first non-empty body line that is not a code fence, table delimiter row or setext
    /// underline, markers stripped, at most 120 characters. A leading heading that repeats the
    /// title is skipped; so is frontmatter.
    public static func excerpt(body: String, title: String) -> String {
        let lines = FrontmatterParser.body(of: body).components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var first = true
        for (index, line) in lines.enumerated() {
            if line.isEmpty || isFence(line) || isDelimiterRow(line) || isSetextUnderline(line) { continue }
            let isHeading =
                line.hasPrefix("#")
                || lines[safe: index + 1].map { isSetextUnderline($0) || isDelimiterRow($0) } == true
            var text = Substring(line)
            while let rest = stripMarker(text) { text = rest.drop { $0.isWhitespace } }
            if text.hasSuffix("|") { text = text.dropLast() }
            let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped.isEmpty { continue }
            let repeatsTitle = first && isHeading && stripped.lowercased() == title.lowercased()
            first = false
            if repeatsTitle { continue }
            return String(String.UnicodeScalarView(stripped.unicodeScalars.prefix(maxExcerptCharacters)))
                .trimmingTrailingWhitespace()
        }
        return ""
    }

    private static func isFence(_ line: String) -> Bool { line.hasPrefix("```") || line.hasPrefix("~~~") }

    private static func isDelimiterRow(_ line: String) -> Bool {
        line.contains("-") && line.allSatisfy { "-:|".contains($0) || $0.isWhitespace }
    }

    private static func isSetextUnderline(_ line: String) -> Bool { !line.isEmpty && line.allSatisfy { $0 == "=" } }

    /// Strips one leading marker (heading, quote, list, task, table pipe), like `strip_marker`.
    static func stripMarker(_ line: Substring) -> Substring? {
        let line = line.drop { $0.isWhitespace }
        func afterWord(_ rest: Substring) -> Substring? {
            guard let c = rest.first else { return rest }
            return c.isWhitespace ? rest.dropFirst() : nil
        }
        if line.hasPrefix("#") {
            let hashes = line.prefix { $0 == "#" }.count
            if hashes <= 6, let rest = afterWord(line.dropFirst(hashes)) { return rest }
            return nil
        }
        if line.hasPrefix(">") || line.hasPrefix("|") { return line.dropFirst() }
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) { return line.dropFirst(2) }
        if line == "-" || line == "*" || line == "+" { return line.dropFirst() }
        for marker in ["[ ]", "[x]", "[X]"] where line.hasPrefix(marker) {
            if let rest = afterWord(line.dropFirst(3)) { return rest }
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }.count
        if (1...9).contains(digits) {
            let rest = line.dropFirst(digits)
            if rest.hasPrefix(".") || rest.hasPrefix(")"), let after = afterWord(rest.dropFirst()) { return after }
        }
        return nil
    }
}

/// Turns one region's spans into the inline tree.
private struct InlineBuilder {
    let spans: InlineSpans
    let labels: Set<String>
    private var stack: [(pair: Int, kind: InlineSpans.EmphasisKind?, items: [MarkdownDocument.Inline])] = [
        (-1, nil, [])
    ]

    init(spans: InlineSpans, labels: Set<String>) {
        self.spans = spans
        self.labels = labels
    }

    mutating func build() -> [MarkdownDocument.Inline] {
        var pos = 0
        for (range, span) in spans.spans {
            if range.lowerBound > pos { text(pos..<range.lowerBound) }
            pos = max(pos, range.upperBound)
            switch span {
            case .code(let code):
                emit(.code(code))
            case .autolink(let url):
                emit(.link(text: url.hasPrefix("mailto:") ? String(url.dropFirst(7)) : url, url: url))
            case .html:
                break
            case .link(let label, let destination, _):
                let inner = MarkdownDocument.plain(
                    MarkdownDocument.inlines(InlineSpans(chars: Array(spans.chars[label]), labels: labels), labels))
                if MarkdownDocument.isExternal(destination) {
                    emit(.link(text: inner.isEmpty ? destination : inner, url: destination))
                } else {
                    emit(.text(inner))
                }
            case .emphasisOpen(let kind, let pair):
                stack.append((pair, kind, []))
            case .emphasisClose(let pair):
                close(pair)
            }
        }
        if pos < spans.chars.count { text(pos..<spans.chars.count) }
        while stack.count > 1 { close(stack[stack.count - 1].pair) }
        return stack[0].items
    }

    private mutating func emit(_ inline: MarkdownDocument.Inline) {
        let top = stack.count - 1
        if case .text(let added) = inline, case .text(let previous)? = stack[top].items.last {
            stack[top].items[stack[top].items.count - 1] = .text(previous + added)
        } else {
            stack[top].items.append(inline)
        }
    }

    private mutating func close(_ pair: Int) {
        guard let index = stack.lastIndex(where: { $0.pair == pair }), index > 0 else { return }
        // Frames opened inside and never closed fold into this one.
        while stack.count - 1 > index {
            let inner = stack.removeLast()
            stack[stack.count - 1].items += inner.items
        }
        let frame = stack.removeLast()
        switch frame.kind {
        case .strong?: emit(.strong(frame.items))
        case .strikethrough?: emit(.strikethrough(frame.items))
        default: emit(.emphasis(frame.items))
        }
    }

    private mutating func text(_ range: Range<Int>) {
        var lineStart = range.lowerBound
        for index in range where spans.chars[index] == "\n" {
            line(lineStart..<index, breakAfter: true)
            lineStart = index + 1
        }
        line(lineStart..<range.upperBound, breakAfter: false)
    }

    private mutating func line(_ range: Range<Int>, breakAfter: Bool) {
        var end = range.upperBound
        var hard = false
        if breakAfter {
            if end > range.lowerBound && spans.chars[end - 1] == "\\" {
                hard = true
                end -= 1
            } else {
                var spaces = 0
                while end - spaces > range.lowerBound && spans.chars[end - spaces - 1] == " " { spaces += 1 }
                hard = spaces >= 2
            }
            while end > range.lowerBound && (spans.chars[end - 1] == " " || spans.chars[end - 1] == "\t") { end -= 1 }
        }
        var pos = range.lowerBound
        for ref in NoteLinksExtractor.scanRun(spans.chars, range.lowerBound..<end) {
            plain(pos..<ref.range.lowerBound)
            switch ref.kind {
            case .tag:
                emit(.tag(text: spans.string(ref.range), target: ref.target))
            case .link:
                emit(.wikilink(title: spans.string(ref.targetRange), alias: ref.alias))
            }
            pos = ref.range.upperBound
        }
        plain(pos..<end)
        if breakAfter { emit(hard ? .lineBreak : .text(" ")) }
    }

    /// Text with backslash escapes resolved.
    private mutating func plain(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        var out = String.UnicodeScalarView()
        var pos = range.lowerBound
        while pos < range.upperBound {
            let c = spans.chars[pos]
            if c == "\\", pos + 1 < range.upperBound, spans.chars[pos + 1].isASCII,
                "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".unicodeScalars.contains(spans.chars[pos + 1])
            {
                out.append(spans.chars[pos + 1])
                pos += 2
                continue
            }
            out.append(c)
            pos += 1
        }
        emit(.text(String(out)))
    }
}
