import Foundation

/// The CommonMark/GFM subset Badger needs, shared by `NoteLinksExtractor` (which text may hold
/// `#tags` and `[[wikilinks]]`) and `MarkdownDocument` (the Read view). It mirrors what
/// pulldown-cmark reports on the Mac closely enough to pass `tests/fixtures/note-links-cases.json`:
/// code, raw HTML, autolinks, real links (inline or to a defined reference label), emphasis marks
/// and table pipes are not text.
///
/// Offsets are Unicode scalar offsets into the source.
struct MarkdownScanner {
    enum BlockKind: Equatable {
        case heading(level: Int)
        case paragraph
        /// `ticked` is set for a task item (`- [ ]` / `- [x]`).
        case listItem(ordered: Bool, number: Int, level: Int, ticked: Bool?)
        /// Fenced (with its info string) or indented (`nil`) code.
        case code(info: String?)
        case html
        case rule
        /// Rows of cells; the first row is the header.
        case table(rows: [[Range<Int>]])
        /// A link reference definition (`[label]: url`): neither text nor shown.
        case definition
    }

    struct Block: Equatable {
        var kind: BlockKind
        /// Content of each line, container markers (quote, list, heading) excluded.
        var lines: [Range<Int>]
        /// Blockquote depth.
        var quote: Int
        /// Where the block's first source line starts.
        var lineStart: Int
    }

    let src: [Unicode.Scalar]
    private(set) var blocks: [Block] = []
    /// Normalized reference labels defined in the document.
    private(set) var labels: Set<String> = []

    /// Parses `src` from `start` (after any frontmatter).
    init(_ src: [Unicode.Scalar], from start: Int = 0) {
        self.src = src
        var parser = BlockParser(src: src)
        parser.run(from: start)
        blocks = parser.blocks
        labels = parser.labels
    }

    /// The regions holding inline content, in source order: paragraphs, headings, list items
    /// and table cells.
    var inlineRegions: [[Range<Int>]] {
        blocks.flatMap { block -> [[Range<Int>]] in
            switch block.kind {
            case .paragraph, .heading, .listItem: return [block.lines]
            case .table(let rows): return rows.flatMap { $0.map { [$0] } }
            case .code, .html, .rule, .definition: return []
            }
        }
    }

    /// Inline structure of one region.
    func inline(_ lines: [Range<Int>]) -> InlineSpans {
        InlineSpans(src: src, lines: lines, labels: labels)
    }

    static func normalizeLabel(_ label: String) -> String {
        label.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }
}

// MARK: Blocks

private struct BlockParser {
    let src: [Unicode.Scalar]
    var blocks: [MarkdownScanner.Block] = []
    var labels: Set<String> = []

    private enum HTMLEnd {
        case blank
        case contains(String)
    }

    /// The block still taking lines.
    private var open: Int?
    private var fence: (char: Unicode.Scalar, count: Int, indent: Int)?
    private var htmlEnd: HTMLEnd?
    private var listIndents: [Int] = []
    private var listActive = false
    private var prevBlank = true

    init(src: [Unicode.Scalar]) {
        self.src = src
    }

    mutating func run(from start: Int) {
        var at = start
        while at <= src.count {
            var end = at
            while end < src.count && src[end] != "\n" { end += 1 }
            let content = end > at && src[end - 1] == "\r" ? end - 1 : end
            line(at..<content)
            if end >= src.count { break }
            at = end + 1
        }
        closeOpen()
    }

    private mutating func line(_ line: Range<Int>) {
        // Blockquote markers.
        var pos = line.lowerBound
        var quote = 0
        while true {
            let (columns, next) = indentation(pos, line.upperBound)
            guard columns <= 3, next < line.upperBound, src[next] == ">" else { break }
            quote += 1
            pos = next + 1
            if pos < line.upperBound && (src[pos] == " " || src[pos] == "\t") { pos += 1 }
        }
        let rest = pos..<line.upperBound
        if let current = open, blocks[current].quote != quote, fence != nil || htmlEnd != nil {
            closeOpen()
        }
        if let fence {
            if isClosingFence(rest, fence) {
                closeOpen()
            } else {
                append(strip(columns: fence.indent, from: rest))
            }
            return
        }
        if let end = htmlEnd {
            if case .blank = end, isBlank(rest) {
                closeOpen()
                prevBlank = true
                return
            }
            append(rest)
            if case .contains(let marker) = end, text(rest).lowercased().contains(marker) { closeOpen() }
            return
        }
        if isBlank(rest) {
            if let current = open {
                switch blocks[current].kind {
                case .code(info: nil): append(rest)
                case .listItem: break
                default: closeOpen()
                }
            }
            prevBlank = true
            return
        }
        let wasBlank = prevBlank
        prevBlank = false
        let (columns, contentStart) = indentation(rest.lowerBound, rest.upperBound)
        let openKind = open.map { blocks[$0].kind }
        if let current = open, blocks[current].quote != quote, !isLazyParagraph(openKind, wasBlank) {
            closeOpen()
        }

        if columns >= 4 {
            switch openKind {
            case .paragraph? where !wasBlank, .listItem?:
                append(contentStart..<rest.upperBound)
            case .code(info: nil)?:
                append(strip(columns: 4, from: rest))
            default:
                if listActive {
                    reopenLastListItem(contentStart..<rest.upperBound)
                } else {
                    closeOpen()
                    start(.code(info: nil), [strip(columns: 4, from: rest)], quote, line.lowerBound)
                }
            }
            return
        }
        if case .code(info: nil)? = openKind { trimTrailingBlankLines() }

        let body = contentStart..<rest.upperBound
        if let opened = openingFence(body) {
            closeOpen()
            start(.code(info: opened.info), [], quote, line.lowerBound)
            fence = (opened.char, opened.count, columns)
            return
        }
        let paragraphOpen = openKind == .paragraph && !wasBlank
        if let end = htmlStart(body, canInterruptParagraph: !paragraphOpen) {
            closeOpen()
            start(.html, [rest], quote, line.lowerBound)
            htmlEnd = end
            if case .contains(let marker) = end {
                let after = text(body).lowercased().dropFirst(2)
                if after.contains(marker) { closeOpen() }
            }
            return
        }
        if let (level, content) = atxHeading(body) {
            closeOpen()
            start(.heading(level: level), [content], quote, line.lowerBound)
            closeOpen()
            return
        }
        if paragraphOpen, let current = open, let level = setextLevel(body) {
            blocks[current].kind = .heading(level: level)
            closeOpen()
            return
        }
        if isThematicBreak(body) {
            closeOpen()
            listActive = false
            start(.rule, [], quote, line.lowerBound)
            closeOpen()
            return
        }
        if let item = listItem(body, indent: columns) {
            closeOpen()
            if !listActive { listIndents = [] }
            while let last = listIndents.last, columns < last { listIndents.removeLast() }
            if listIndents.last != columns { listIndents.append(columns) }
            let level = listIndents.count - 1
            listActive = true
            start(
                .listItem(ordered: item.ordered, number: item.number, level: level, ticked: item.ticked),
                [item.content], quote, line.lowerBound)
            return
        }
        if paragraphOpen, let current = open, blocks[current].lines.count == 1,
            let header = tableCells(blocks[current].lines[0]), let delimiter = delimiterCells(body),
            header.count == delimiter
        {
            blocks[current].kind = .table(rows: [header])
            return
        }
        if case .table(var rows)? = openKind, let current = open, !wasBlank, let cells = tableCells(body) {
            rows.append(cells)
            blocks[current].kind = .table(rows: rows)
            return
        }
        if !paragraphOpen, let label = definitionLabel(body) {
            closeOpen()
            labels.insert(MarkdownScanner.normalizeLabel(label))
            start(.definition, [body], quote, line.lowerBound)
            closeOpen()
            return
        }
        switch openKind {
        case .paragraph? where !wasBlank:
            append(body)
        case .listItem? where !wasBlank:
            append(body)
        default:
            if listActive && wasBlank && columns >= 2 {
                reopenLastListItem(body)
                return
            }
            closeOpen()
            if columns < 2 { listActive = false }
            start(.paragraph, [body], quote, line.lowerBound)
        }
    }

    private func isLazyParagraph(_ kind: MarkdownScanner.BlockKind?, _ wasBlank: Bool) -> Bool {
        guard !wasBlank else { return false }
        switch kind {
        case .paragraph?, .listItem?: return true
        default: return false
        }
    }

    private mutating func start(_ kind: MarkdownScanner.BlockKind, _ lines: [Range<Int>], _ quote: Int, _ at: Int) {
        blocks.append(MarkdownScanner.Block(kind: kind, lines: lines, quote: quote, lineStart: at))
        open = blocks.count - 1
    }

    private mutating func append(_ range: Range<Int>) {
        guard let open else { return }
        blocks[open].lines.append(range)
    }

    private mutating func reopenLastListItem(_ range: Range<Int>) {
        guard let last = blocks.lastIndex(where: { if case .listItem = $0.kind { true } else { false } }) else {
            return
        }
        if open != last { closeOpen() }
        open = last
        blocks[last].lines.append(range)
    }

    private mutating func trimTrailingBlankLines() {
        guard let open else { return }
        while let last = blocks[open].lines.last, isBlank(last) { blocks[open].lines.removeLast() }
    }

    private mutating func closeOpen() {
        if let open, case .code(info: nil) = blocks[open].kind { trimTrailingBlankLines() }
        open = nil
        fence = nil
        htmlEnd = nil
    }

    // MARK: Line helpers

    /// Columns of leading whitespace (tab = to the next multiple of 4) and where content starts.
    private func indentation(_ from: Int, _ end: Int) -> (Int, Int) {
        var columns = 0
        var pos = from
        while pos < end {
            if src[pos] == " " {
                columns += 1
            } else if src[pos] == "\t" {
                columns += 4 - columns % 4
            } else {
                break
            }
            pos += 1
        }
        return (columns, pos)
    }

    /// `range` without up to `columns` columns of leading whitespace.
    private func strip(columns: Int, from range: Range<Int>) -> Range<Int> {
        var used = 0
        var pos = range.lowerBound
        while pos < range.upperBound && used < columns {
            if src[pos] == " " {
                used += 1
            } else if src[pos] == "\t" {
                used += 4 - used % 4
            } else {
                break
            }
            pos += 1
        }
        return pos..<range.upperBound
    }

    private func isBlank(_ range: Range<Int>) -> Bool {
        range.allSatisfy { src[$0] == " " || src[$0] == "\t" }
    }

    private func text(_ range: Range<Int>) -> String {
        String(String.UnicodeScalarView(src[range]))
    }

    private func run(of char: Unicode.Scalar, at pos: Int, _ end: Int) -> Int {
        var count = 0
        while pos + count < end && src[pos + count] == char { count += 1 }
        return count
    }

    private func openingFence(_ body: Range<Int>) -> (char: Unicode.Scalar, count: Int, info: String)? {
        guard let first = body.first.map({ src[$0] }), first == "`" || first == "~" else { return nil }
        let count = run(of: first, at: body.lowerBound, body.upperBound)
        guard count >= 3 else { return nil }
        let info = text((body.lowerBound + count)..<body.upperBound).trimmingCharacters(in: .whitespaces)
        if first == "`" && info.contains("`") { return nil }
        return (first, count, info)
    }

    private func isClosingFence(_ rest: Range<Int>, _ fence: (char: Unicode.Scalar, count: Int, indent: Int)) -> Bool {
        let (columns, start) = indentation(rest.lowerBound, rest.upperBound)
        guard columns <= 3 else { return false }
        let count = run(of: fence.char, at: start, rest.upperBound)
        return count >= fence.count && isBlank((start + count)..<rest.upperBound)
    }

    private func atxHeading(_ body: Range<Int>) -> (Int, Range<Int>)? {
        let level = run(of: "#", at: body.lowerBound, body.upperBound)
        guard (1...6).contains(level) else { return nil }
        var start = body.lowerBound + level
        guard start == body.upperBound || src[start] == " " || src[start] == "\t" else { return nil }
        while start < body.upperBound && (src[start] == " " || src[start] == "\t") { start += 1 }
        var end = body.upperBound
        while end > start && (src[end - 1] == " " || src[end - 1] == "\t") { end -= 1 }
        // A closing sequence of `#`s, preceded by a space (or the whole content).
        var hashes = end
        while hashes > start && src[hashes - 1] == "#" { hashes -= 1 }
        if hashes < end && (hashes == start || src[hashes - 1] == " " || src[hashes - 1] == "\t") {
            end = hashes
            while end > start && (src[end - 1] == " " || src[end - 1] == "\t") { end -= 1 }
        }
        return (level, start..<end)
    }

    private func setextLevel(_ body: Range<Int>) -> Int? {
        guard let first = body.first.map({ src[$0] }), first == "=" || first == "-" else { return nil }
        let count = run(of: first, at: body.lowerBound, body.upperBound)
        guard isBlank((body.lowerBound + count)..<body.upperBound) else { return nil }
        return first == "=" ? 1 : 2
    }

    private func isThematicBreak(_ body: Range<Int>) -> Bool {
        guard let first = body.first.map({ src[$0] }), first == "*" || first == "-" || first == "_" else {
            return false
        }
        var count = 0
        for pos in body {
            if src[pos] == first {
                count += 1
            } else if src[pos] != " " && src[pos] != "\t" {
                return false
            }
        }
        return count >= 3
    }

    private func listItem(_ body: Range<Int>, indent: Int) -> (
        ordered: Bool, number: Int, ticked: Bool?, content: Range<Int>
    )? {
        var pos = body.lowerBound
        let ordered: Bool
        var number = 1
        guard pos < body.upperBound else { return nil }
        if "-*+".unicodeScalars.contains(src[pos]) {
            ordered = false
            pos += 1
        } else {
            var digits = ""
            while pos < body.upperBound, src[pos].properties.numericType != nil, src[pos].isASCII, digits.count < 9 {
                digits.unicodeScalars.append(src[pos])
                pos += 1
            }
            guard !digits.isEmpty, pos < body.upperBound, src[pos] == "." || src[pos] == ")" else { return nil }
            ordered = true
            number = Int(digits) ?? 1
            pos += 1
        }
        guard pos == body.upperBound || src[pos] == " " || src[pos] == "\t" else { return nil }
        while pos < body.upperBound && (src[pos] == " " || src[pos] == "\t") { pos += 1 }
        var ticked: Bool?
        if pos + 2 < body.upperBound, src[pos] == "[", src[pos + 2] == "]",
            pos + 3 == body.upperBound || src[pos + 3] == " " || src[pos + 3] == "\t"
        {
            switch src[pos + 1] {
            case " ": ticked = false
            case "x", "X": ticked = true
            default: break
            }
            if ticked != nil {
                pos += 3
                while pos < body.upperBound && (src[pos] == " " || src[pos] == "\t") { pos += 1 }
            }
        }
        return (ordered, number, ticked, pos..<body.upperBound)
    }

    /// Cells of a table row (unescaped `|` separates them), trimmed; `nil` without a pipe.
    private func tableCells(_ row: Range<Int>) -> [Range<Int>]? {
        var cells: [Range<Int>] = []
        var from = row.lowerBound
        var sawPipe = false
        var pos = row.lowerBound
        while pos < row.upperBound {
            if src[pos] == "\\" {
                pos += 2
                continue
            }
            if src[pos] == "|" {
                sawPipe = true
                cells.append(from..<pos)
                from = pos + 1
            }
            pos += 1
        }
        guard sawPipe else { return nil }
        cells.append(from..<row.upperBound)
        let trimmed = cells.map { FrontmatterParser.trim(src, $0) }
        var result = trimmed
        if let first = result.first, first.isEmpty, src[FrontmatterParser.trim(src, row).lowerBound] == "|" {
            result.removeFirst()
        }
        if let last = result.last, last.isEmpty, result.count > 0,
            src[FrontmatterParser.trim(src, row).upperBound - 1] == "|"
        {
            result.removeLast()
        }
        return result
    }

    /// The column count of a GFM delimiter row (`| --- | :-: |`), `nil` for anything else.
    private func delimiterCells(_ row: Range<Int>) -> Int? {
        guard let cells = tableCells(row), !cells.isEmpty else { return nil }
        for cell in cells {
            var scalars = Array(src[cell])
            if scalars.first == ":" { scalars.removeFirst() }
            if scalars.last == ":" { scalars.removeLast() }
            guard !scalars.isEmpty, scalars.allSatisfy({ $0 == "-" }) else { return nil }
        }
        return cells.count
    }

    /// `[label]: destination` at the start of a paragraph.
    private func definitionLabel(_ body: Range<Int>) -> String? {
        guard body.first.map({ src[$0] }) == "[" else { return nil }
        var pos = body.lowerBound + 1
        while pos < body.upperBound && src[pos] != "]" {
            if src[pos] == "[" { return nil }
            if src[pos] == "\\" { pos += 1 }
            pos += 1
        }
        guard pos + 1 < body.upperBound, src[pos + 1] == ":" else { return nil }
        let label = text((body.lowerBound + 1)..<pos)
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let destination = text((pos + 2)..<body.upperBound).trimmingCharacters(in: .whitespaces)
        return destination.isEmpty ? nil : label
    }

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col",
        "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html",
        "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option",
        "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr",
        "track", "ul",
    ]

    private func htmlStart(_ body: Range<Int>, canInterruptParagraph: Bool) -> HTMLEnd? {
        guard body.first.map({ src[$0] }) == "<" else { return nil }
        let line = text(body).lowercased()
        for tag in ["script", "pre", "style", "textarea"] where line.hasPrefix("<\(tag)") {
            let after = line.dropFirst(tag.count + 1).first
            if after == nil || after == " " || after == ">" || after == "\t" { return .contains("</\(tag)>") }
        }
        if line.hasPrefix("<!--") { return .contains("-->") }
        if line.hasPrefix("<?") { return .contains("?>") }
        if line.hasPrefix("<![cdata[") { return .contains("]]>") }
        if line.hasPrefix("<!"), line.dropFirst(2).first?.isLetter == true { return .contains(">") }
        let nameStart = line.hasPrefix("</") ? 2 : 1
        let name = line.dropFirst(nameStart).prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        if Self.blockTags.contains(String(name)) {
            let after = line.dropFirst(nameStart + name.count)
            if after.isEmpty || after.hasPrefix(" ") || after.hasPrefix("\t") || after.hasPrefix(">")
                || after.hasPrefix("/>")
            {
                return .blank
            }
        }
        guard canInterruptParagraph else { return nil }
        if let end = InlineSpans.htmlTag(src, body.lowerBound, body.upperBound, completeTagsOnly: true),
            isBlank(end..<body.upperBound)
        {
            return .blank
        }
        return nil
    }
}

// MARK: Inline

/// One region's inline structure over a "virtual" text: its lines joined with `\n`.
struct InlineSpans {
    enum EmphasisKind: Equatable {
        case emphasis, strong, strikethrough
    }

    enum Span: Equatable {
        /// The code text (CommonMark: newlines as spaces, one padding space stripped).
        case code(String)
        case autolink(url: String)
        case html
        /// A real link or image: the label's virtual range and its destination.
        case link(label: Range<Int>, destination: String, image: Bool)
        case emphasisOpen(EmphasisKind, pair: Int)
        case emphasisClose(pair: Int)
    }

    /// The region's text, lines joined with `\n`.
    let chars: [Unicode.Scalar]
    /// Source offset of each virtual offset; `-1` for the joining newlines.
    let map: [Int]
    /// Non-text spans, sorted and non-overlapping.
    private(set) var spans: [(range: Range<Int>, span: Span)] = []

    init(src: [Unicode.Scalar], lines: [Range<Int>], labels: Set<String>) {
        var chars: [Unicode.Scalar] = []
        var map: [Int] = []
        for (index, line) in lines.enumerated() {
            if index > 0 {
                chars.append("\n")
                map.append(-1)
            }
            chars.append(contentsOf: src[line])
            map.append(contentsOf: line)
        }
        self.chars = chars
        self.map = map
        parse(labels: labels)
    }

    /// A text parsed on its own (a link's label), offsets mapping to themselves.
    init(chars: [Unicode.Scalar], labels: Set<String>) {
        self.chars = chars
        map = Array(chars.indices)
        parse(labels: labels)
    }

    /// Maximal runs of plain text between spans, split at line breaks.
    var textRuns: [Range<Int>] {
        var runs: [Range<Int>] = []
        var pos = 0
        func addText(_ range: Range<Int>) {
            var from = range.lowerBound
            for index in range where chars[index] == "\n" {
                if index > from { runs.append(from..<index) }
                from = index + 1
            }
            if range.upperBound > from { runs.append(from..<range.upperBound) }
        }
        for (range, _) in spans {
            if range.lowerBound > pos { addText(pos..<range.lowerBound) }
            pos = max(pos, range.upperBound)
        }
        if pos < chars.count { addText(pos..<chars.count) }
        return runs
    }

    func string(_ range: Range<Int>) -> String {
        String(String.UnicodeScalarView(chars[range]))
    }

    // MARK: Parsing

    private struct Delimiter {
        var start: Int
        var length: Int
        var char: Unicode.Scalar
        var canOpen: Bool
        var canClose: Bool
        var usedLeft = 0
        var usedRight = 0
        var active = true
        var remaining: Int { length - usedLeft - usedRight }
    }

    private struct Opener {
        var position: Int
        var image: Bool
        var active = true
    }

    private mutating func parse(labels: Set<String>) {
        var found: [(Range<Int>, Span)] = []
        var delimiters: [Delimiter] = []
        var openers: [Opener] = []
        var pos = 0
        let count = chars.count
        while pos < count {
            let c = chars[pos]
            switch c {
            case "\\":
                pos += pos + 1 < count && Self.isASCIIPunctuation(chars[pos + 1]) ? 2 : 1
            case "`":
                let length = run(pos)
                if let close = closingBackticks(after: pos + length, length: length) {
                    found.append((pos..<(close + length), .code(codeText((pos + length)..<close))))
                    pos = close + length
                } else {
                    pos += length
                }
            case "<":
                if let (end, url) = autolink(pos) {
                    found.append((pos..<end, .autolink(url: url)))
                    pos = end
                } else if let end = Self.htmlTag(chars, pos, count, completeTagsOnly: false) {
                    found.append((pos..<end, .html))
                    pos = end
                } else {
                    pos += 1
                }
            case "!" where pos + 1 < count && chars[pos + 1] == "[":
                openers.append(Opener(position: pos + 1, image: true))
                pos += 2
            case "[":
                openers.append(Opener(position: pos, image: false))
                pos += 1
            case "]":
                guard let index = openers.indices.last else {
                    pos += 1
                    continue
                }
                let opener = openers.removeLast()
                guard opener.active, let (end, destination) = linkEnd(opener: opener.position, close: pos, labels)
                else {
                    pos += 1
                    continue
                }
                let start = opener.image ? opener.position - 1 : opener.position
                let label = (opener.position + 1)..<pos
                found.append((start..<end, .link(label: label, destination: destination, image: opener.image)))
                if !opener.image {
                    for earlier in openers.indices where earlier < index && !openers[earlier].image {
                        openers[earlier].active = false
                    }
                }
                pos = end
            case "*", "_", "~":
                let length = run(pos)
                delimiters.append(delimiter(pos, length))
                pos += length
            default:
                pos += 1
            }
        }
        // Emphasis inside code, links or HTML doesn't count.
        delimiters.removeAll { delimiter in found.contains { $0.0.contains(delimiter.start) } }
        found.append(contentsOf: matchEmphasis(&delimiters))
        found.sort { $0.0.lowerBound < $1.0.lowerBound }
        spans = found.map { (range: $0.0, span: $0.1) }
    }

    private func run(_ pos: Int) -> Int {
        var length = 0
        while pos + length < chars.count && chars[pos + length] == chars[pos] { length += 1 }
        return length
    }

    private func closingBackticks(after start: Int, length: Int) -> Int? {
        var pos = start
        while pos < chars.count {
            if chars[pos] == "`" {
                let found = run(pos)
                if found == length { return pos }
                pos += found
            } else {
                pos += 1
            }
        }
        return nil
    }

    private func codeText(_ range: Range<Int>) -> String {
        var text = String(String.UnicodeScalarView(chars[range].map { $0 == "\n" ? " " : $0 }))
        if text.count >= 2, text.hasPrefix(" "), text.hasSuffix(" "), text.contains(where: { $0 != " " }) {
            text = String(text.dropFirst().dropLast())
        }
        return text
    }

    private func autolink(_ pos: Int) -> (Int, String)? {
        var end = pos + 1
        while end < chars.count && chars[end] != ">" {
            let c = chars[end]
            if c == "<" || c.properties.isWhitespace { return nil }
            end += 1
        }
        guard end < chars.count else { return nil }
        let inner = string((pos + 1)..<end)
        if let colon = inner.firstIndex(of: ":") {
            let scheme = inner[..<colon]
            if (2...32).contains(scheme.count), scheme.first?.isLetter == true,
                scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) })
            {
                return (end + 1, inner)
            }
        }
        let parts = inner.split(separator: "@", omittingEmptySubsequences: false)
        if parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
            parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        {
            return (end + 1, "mailto:\(inner)")
        }
        return nil
    }

    /// The end of an HTML tag, comment, processing instruction, declaration or CDATA at `pos`.
    static func htmlTag(_ s: [Unicode.Scalar], _ pos: Int, _ end: Int, completeTagsOnly: Bool) -> Int? {
        func has(_ text: String, at index: Int) -> Bool {
            let needle = Array(text.unicodeScalars)
            guard index + needle.count <= end else { return false }
            return (0..<needle.count).allSatisfy { s[index + $0] == needle[$0] }
        }
        func find(_ text: String, from index: Int) -> Int? {
            var at = index
            while at < end {
                if has(text, at: at) { return at + text.unicodeScalars.count }
                at += 1
            }
            return nil
        }
        func isWS(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" }
        func isLetter(_ c: Unicode.Scalar) -> Bool { c.isASCII && c.properties.isAlphabetic }
        func isNameChar(_ c: Unicode.Scalar) -> Bool {
            c.isASCII && (c.properties.isAlphabetic || c.properties.numericType != nil || c == "-")
        }
        guard pos < end, s[pos] == "<" else { return nil }
        if !completeTagsOnly {
            if has("<!-->", at: pos) { return pos + 5 }
            if has("<!--->", at: pos) { return pos + 6 }
            if has("<!--", at: pos) { return find("-->", from: pos + 4) }
            if has("<?", at: pos) { return find("?>", from: pos + 2) }
            if has("<![CDATA[", at: pos) { return find("]]>", from: pos + 9) }
            if has("<!", at: pos), pos + 2 < end, isLetter(s[pos + 2]) { return find(">", from: pos + 2) }
        }
        var at = pos + 1
        if at < end && s[at] == "/" {
            at += 1
            guard at < end, isLetter(s[at]) else { return nil }
            while at < end && isNameChar(s[at]) { at += 1 }
            while at < end && isWS(s[at]) { at += 1 }
            return at < end && s[at] == ">" ? at + 1 : nil
        }
        guard at < end, isLetter(s[at]) else { return nil }
        while at < end && isNameChar(s[at]) { at += 1 }
        while true {
            var next = at
            var sawSpace = false
            while next < end && isWS(s[next]) {
                next += 1
                sawSpace = true
            }
            guard next < end else { return nil }
            if s[next] == ">" { return next + 1 }
            if s[next] == "/" { return next + 1 < end && s[next + 1] == ">" ? next + 2 : nil }
            guard sawSpace else { return nil }
            // Attribute name.
            let c = s[next]
            guard isLetter(c) || c == "_" || c == ":" else { return nil }
            next += 1
            while next < end, isNameChar(s[next]) || s[next] == "_" || s[next] == "." || s[next] == ":" {
                next += 1
            }
            // Optional value.
            var look = next
            while look < end && isWS(s[look]) { look += 1 }
            if look < end && s[look] == "=" {
                look += 1
                while look < end && isWS(s[look]) { look += 1 }
                guard look < end else { return nil }
                if s[look] == "\"" || s[look] == "'" {
                    let quote = s[look]
                    look += 1
                    while look < end && s[look] != quote { look += 1 }
                    guard look < end else { return nil }
                    look += 1
                } else {
                    let start = look
                    while look < end, !isWS(s[look]), !"\"'=<>`".unicodeScalars.contains(s[look]) { look += 1 }
                    guard look > start else { return nil }
                }
                next = look
            }
            at = next
        }
    }

    /// Where a link closed at `close` ends, and its destination; `nil` when `[…]` isn't a link.
    private func linkEnd(opener: Int, close: Int, _ labels: Set<String>) -> (Int, String)? {
        let after = close + 1
        if after < chars.count && chars[after] == "(", let inline = inlineDestination(from: after + 1) {
            return inline
        }
        let text = string((opener + 1)..<close)
        if after < chars.count && chars[after] == "[" {
            var end = after + 1
            while end < chars.count && chars[end] != "]" {
                if chars[end] == "[" { break }
                if chars[end] == "\\" { end += 1 }
                end += 1
            }
            if end < chars.count && chars[end] == "]" {
                let label = string((after + 1)..<end)
                let key = MarkdownScanner.normalizeLabel(label.isEmpty ? text : label)
                if labels.contains(key) && (label.isEmpty ? isValidLabel(text) : true) { return (end + 1, label) }
            }
        }
        if isValidLabel(text), labels.contains(MarkdownScanner.normalizeLabel(text)) { return (after, text) }
        return nil
    }

    private func isValidLabel(_ text: String) -> Bool {
        var escaped = false
        for c in text {
            if escaped {
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "[" || c == "]" {
                return false
            }
        }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func inlineDestination(from start: Int) -> (Int, String)? {
        var pos = start
        func skipSpace() { while pos < chars.count && chars[pos].properties.isWhitespace { pos += 1 } }
        skipSpace()
        var destination = ""
        if pos < chars.count && chars[pos] == "<" {
            pos += 1
            let from = pos
            while pos < chars.count && chars[pos] != ">" && chars[pos] != "\n" && chars[pos] != "<" { pos += 1 }
            guard pos < chars.count && chars[pos] == ">" else { return nil }
            destination = string(from..<pos)
            pos += 1
        } else {
            let from = pos
            var depth = 0
            while pos < chars.count {
                let c = chars[pos]
                if c == "\\" && pos + 1 < chars.count {
                    pos += 2
                    continue
                }
                if c.properties.isWhitespace || c.properties.generalCategory == .control { break }
                if c == "(" { depth += 1 }
                if c == ")" {
                    if depth == 0 { break }
                    depth -= 1
                }
                pos += 1
            }
            destination = string(from..<pos)
        }
        skipSpace()
        if pos < chars.count, chars[pos] == "\"" || chars[pos] == "'" || chars[pos] == "(" {
            let closing: Unicode.Scalar = chars[pos] == "(" ? ")" : chars[pos]
            pos += 1
            while pos < chars.count && chars[pos] != closing {
                if chars[pos] == "\\" { pos += 1 }
                pos += 1
            }
            guard pos < chars.count else { return nil }
            pos += 1
            skipSpace()
        }
        guard pos < chars.count && chars[pos] == ")" else { return nil }
        return (pos + 1, destination)
    }

    private static func isASCIIPunctuation(_ c: Unicode.Scalar) -> Bool {
        c.isASCII && "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".unicodeScalars.contains(c)
    }

    private static func isPunctuation(_ c: Unicode.Scalar) -> Bool {
        if isASCIIPunctuation(c) { return true }
        switch c.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
            .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    private func delimiter(_ pos: Int, _ length: Int) -> Delimiter {
        let before: Unicode.Scalar = pos > 0 ? chars[pos - 1] : "\n"
        let after: Unicode.Scalar = pos + length < chars.count ? chars[pos + length] : "\n"
        let beforeSpace = before.properties.isWhitespace
        let afterSpace = after.properties.isWhitespace
        let beforePunct = Self.isPunctuation(before)
        let afterPunct = Self.isPunctuation(after)
        let left = !afterSpace && (!afterPunct || beforeSpace || beforePunct)
        let right = !beforeSpace && (!beforePunct || afterSpace || afterPunct)
        let char = chars[pos]
        if char == "_" {
            return Delimiter(
                start: pos, length: length, char: char, canOpen: left && (!right || beforePunct),
                canClose: right && (!left || afterPunct))
        }
        if char == "~" && length > 2 {
            return Delimiter(start: pos, length: length, char: char, canOpen: false, canClose: false)
        }
        return Delimiter(start: pos, length: length, char: char, canOpen: left, canClose: right)
    }

    private func matchEmphasis(_ delimiters: inout [Delimiter]) -> [(Range<Int>, Span)] {
        var out: [(Range<Int>, Span)] = []
        var pair = 0
        var closer = 0
        while closer < delimiters.count {
            guard delimiters[closer].canClose, delimiters[closer].active, delimiters[closer].remaining > 0 else {
                closer += 1
                continue
            }
            var match: Int?
            var index = closer - 1
            while index >= 0 {
                let candidate = delimiters[index]
                if candidate.active && candidate.canOpen && candidate.remaining > 0
                    && candidate.char == delimiters[closer].char
                {
                    let c = delimiters[closer]
                    let ruleOfThree =
                        candidate.char != "~" && (candidate.canClose || c.canOpen)
                        && (candidate.length + c.length) % 3 == 0 && !(candidate.length % 3 == 0 && c.length % 3 == 0)
                    let tildeMismatch = candidate.char == "~" && candidate.remaining != c.remaining
                    if !ruleOfThree && !tildeMismatch {
                        match = index
                        break
                    }
                }
                index -= 1
            }
            guard let opener = match else {
                closer += 1
                continue
            }
            let char = delimiters[closer].char
            let use =
                char == "~"
                ? delimiters[closer].remaining
                : (min(delimiters[opener].remaining, delimiters[closer].remaining) >= 2 ? 2 : 1)
            let kind: EmphasisKind = char == "~" ? .strikethrough : use == 2 ? .strong : .emphasis
            let o = delimiters[opener]
            let openEnd = o.start + o.length - o.usedRight
            out.append(((openEnd - use)..<openEnd, .emphasisOpen(kind, pair: pair)))
            let c = delimiters[closer]
            let closeStart = c.start + c.usedLeft
            out.append((closeStart..<(closeStart + use), .emphasisClose(pair: pair)))
            pair += 1
            delimiters[opener].usedRight += use
            delimiters[closer].usedLeft += use
            for between in (opener + 1)..<closer { delimiters[between].active = false }
            if delimiters[closer].remaining == 0 { closer += 1 }
        }
        return out
    }
}
