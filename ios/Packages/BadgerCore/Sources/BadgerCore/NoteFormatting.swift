import Foundation

/// One change to a note's source: `replacement` goes in for `range`, then `selection` is selected.
/// Offsets are UTF-16, as in `UITextView`. One change, so one undo step.
public struct SourceEdit: Equatable, Sendable {
    public var range: Range<Int>
    public var replacement: String
    /// In the changed text.
    public var selection: Range<Int>

    public func applied(to text: String) -> String {
        (text as NSString).replacingCharacters(in: NSRange(range), with: replacement)
    }
}

/// The formatting keys above the keyboard, in bar order.
public enum FormattingKey: String, CaseIterable, Sendable {
    case checkbox, tag, wikilink, code, bold, italic, heading, list, quote, calc, date

    /// What pressing the key does to `text` with `selection` (UTF-16 offsets; empty for a cursor).
    public func edit(_ text: String, selection: Range<Int>, today: LocalDate) -> SourceEdit {
        let source = text as NSString
        let selection = selection.clamped(to: 0..<source.length)
        switch self {
        case .tag: return Self.surround(source, selection, "#", "")
        case .wikilink: return Self.surround(source, selection, "[[", "]]")
        case .date:
            let date = today.description
            let end = selection.lowerBound + date.utf16.count
            return SourceEdit(range: selection, replacement: date, selection: end..<end)
        case .bold: return InlineFormatting.toggle(.strong, in: source, selection)
        case .italic: return InlineFormatting.toggle(.emphasis, in: source, selection)
        case .checkbox, .list, .quote, .heading: return LineFormatting.toggle(self, in: source, selection)
        case .code: return Self.block(source, selection, info: "")
        case .calc: return Self.block(source, selection, info: "calc")
        }
    }

    /// `before` and `after` around the selection, the cursor in front of `after`.
    private static func surround(
        _ source: NSString, _ selection: Range<Int>, _ before: String, _ after: String
    ) -> SourceEdit {
        let inner = source.substring(with: NSRange(selection))
        let cursor = selection.upperBound + before.utf16.count
        return SourceEdit(range: selection, replacement: before + inner + after, selection: cursor..<cursor)
    }

    /// The selection in a fenced block on its own lines, the cursor at the end of its content.
    private static func block(_ source: NSString, _ selection: Range<Int>, info: String) -> SourceEdit {
        var inner = source.substring(with: NSRange(selection))
        // The selected line break already ends the block's last line.
        let endsLine = inner.hasSuffix("\n")
        if endsLine { inner.removeLast() }
        // Longer than any fence in the selection, or that one would close the block.
        var fence = "```"
        while inner.contains(fence) { fence += "`" }
        let startsLine = selection.lowerBound == 0 || source.character(at: selection.lowerBound - 1) == newline
        let atLineEnd = selection.upperBound == source.length || source.character(at: selection.upperBound) == newline
        let head = (startsLine ? "" : "\n") + fence + info + "\n" + inner
        let tail = "\n" + fence + (endsLine || !atLineEnd ? "\n" : "")
        let cursor = selection.lowerBound + head.utf16.count
        return SourceEdit(range: selection, replacement: head + tail, selection: cursor..<cursor)
    }
}

let newline: unichar = 0x0A

// MARK: Bold and italic

private enum InlineFormatting {
    static func toggle(_ kind: InlineSpans.EmphasisKind, in source: NSString, _ selection: Range<Int>) -> SourceEdit {
        let marker = kind == .strong ? "**" : "*"
        let width = marker.utf16.count
        // `**word **` isn't bold in Markdown: keep the markers against the words.
        var inner = selection
        while !inner.isEmpty, isSpace(source.character(at: inner.lowerBound)) {
            inner = (inner.lowerBound + 1)..<inner.upperBound
        }
        while !inner.isEmpty, isSpace(source.character(at: inner.upperBound - 1)) {
            inner = inner.lowerBound..<(inner.upperBound - 1)
        }
        if let (open, close) = markers(kind, width, around: inner, in: source) {
            let content = NSRange(open.upperBound..<close.lowerBound)
            func moved(_ offset: Int) -> Int {
                min(max(offset, content.location), NSMaxRange(content)) - open.count
            }
            return SourceEdit(
                range: open.lowerBound..<close.upperBound, replacement: source.substring(with: content),
                selection: moved(inner.lowerBound)..<moved(inner.upperBound))
        }
        return SourceEdit(
            range: inner, replacement: marker + source.substring(with: NSRange(inner)) + marker,
            selection: (inner.lowerBound + width)..<(inner.upperBound + width))
    }

    /// The markers that make `selection` bold or italic: right around it (or an empty pair around the
    /// cursor), or those of the Markdown span it lies in.
    private static func markers(
        _ kind: InlineSpans.EmphasisKind, _ width: Int, around selection: Range<Int>, in source: NSString
    ) -> (open: Range<Int>, close: Range<Int>)? {
        let star: unichar = 0x2A
        var before = 0
        while selection.lowerBound > before, source.character(at: selection.lowerBound - before - 1) == star {
            before += 1
        }
        var after = 0
        while selection.upperBound + after < source.length,
            source.character(at: selection.upperBound + after) == star
        {
            after += 1
        }
        // `*` is italic, `**` bold and `***` both.
        let stars = min(before, after)
        if kind == .strong ? stars >= 2 : stars % 2 == 1 {
            return (
                (selection.lowerBound - width)..<selection.lowerBound,
                selection.upperBound..<(selection.upperBound + width)
            )
        }

        let lines = source.lines(touching: selection)
        let chars = Array(source.substring(with: NSRange(lines)).unicodeScalars)
        var offsets = [lines.lowerBound]
        for char in chars { offsets.append((offsets.last ?? 0) + char.utf16.count) }
        var opened: [Int: Range<Int>] = [:]
        var found: (open: Range<Int>, close: Range<Int>)?
        for (range, span) in InlineSpans(chars: chars, labels: []).spans {
            let place = offsets[range.lowerBound]..<offsets[range.upperBound]
            switch span {
            case .emphasisOpen(kind, let pair): opened[pair] = place
            case .emphasisClose(let pair):
                guard let open = opened[pair] else { continue }
                let inside = open.upperBound <= selection.lowerBound && selection.upperBound <= place.lowerBound
                let whole =
                    !selection.isEmpty && open.lowerBound <= selection.lowerBound
                    && selection.upperBound <= place.upperBound
                // The innermost pair closes first.
                if found == nil, inside || whole { found = (open, place) }
            default: break
            }
        }
        return found
    }

    private static func isSpace(_ char: unichar) -> Bool {
        char == 0x20 || char == 0x09 || char == 0x0A || char == 0x0D
    }
}

// MARK: Checkbox, list, quote and heading

/// Where a line's markers are: quotes, indent, list marker, checkbox, heading, then its text.
private struct LineMarkers {
    /// The outermost `>` with its space.
    var quote: Range<Int>?
    /// Where a new list marker goes.
    var listStart = 0
    var list: Range<Int>?
    var isOrdered = false
    /// A marker at the end of its line, without a space behind it.
    var isBareList = false
    var box: Range<Int>?
    /// Where a heading marker goes.
    var headingStart = 0
    var heading: Range<Int>?
    var headingLevel = 0

    /// Markers are ASCII, so their scalar offsets are UTF-16 offsets too.
    init(_ line: [Unicode.Scalar]) {
        func at(_ index: Int) -> Unicode.Scalar? { index < line.count ? line[index] : nil }
        func isBlank(_ index: Int) -> Bool { at(index) == " " || at(index) == "\t" }
        /// After a marker ending at `index`: the end of the blanks behind it, `nil` when it isn't a marker.
        func afterBlanks(_ index: Int) -> Int? {
            var end = index
            while isBlank(end) { end += 1 }
            return end > index || at(end) == nil || at(end) == "\r" ? end : nil
        }
        var pos = 0
        while true {
            var next = pos
            while next < pos + 3, at(next) == " " { next += 1 }
            guard at(next) == ">" else { break }
            let end = at(next + 1) == " " ? next + 2 : next + 1
            if quote == nil { quote = next..<end }
            pos = end
        }
        while isBlank(pos) { pos += 1 }
        listStart = pos

        var marker = pos
        if let char = at(pos), "-*+".unicodeScalars.contains(char) {
            marker += 1
        } else {
            while marker - pos < 9, let digit = at(marker), ("0"..."9").contains(digit) { marker += 1 }
            isOrdered = marker > pos && (at(marker) == "." || at(marker) == ")")
            marker = isOrdered ? marker + 1 : pos
        }
        if marker > pos, let end = afterBlanks(marker) {
            list = pos..<end
            isBareList = end == marker
            pos = end
            if at(pos) == "[", let tick = at(pos + 1), " xX".unicodeScalars.contains(tick), at(pos + 2) == "]",
                let end = afterBlanks(pos + 3)
            {
                box = pos..<end
                pos = end
            }
        }

        headingStart = pos
        var level = 0
        while at(pos + level) == "#" { level += 1 }
        if (1...6).contains(level), let end = afterBlanks(pos + level) {
            heading = pos..<end
            headingLevel = level
        }
    }

    /// Whether the line already is what `key` makes it.
    func has(_ key: FormattingKey) -> Bool {
        switch key {
        case .checkbox: box != nil
        case .list: list != nil && box == nil && !isOrdered
        case .quote: quote != nil
        default: false
        }
    }

    /// The change that adds `key`'s marker, or removes it.
    func change(_ key: FormattingKey, remove: Bool) -> (range: Range<Int>, replacement: String) {
        switch key {
        case .quote:
            return remove ? (quote ?? 0..<0, "") : (0..<0, "> ")
        case .checkbox:
            guard let list else { return (listStart..<listStart, "- [ ] ") }
            if remove { return (list.lowerBound..<(box ?? list).upperBound, "") }
            return (list.upperBound..<list.upperBound, isBareList ? " [ ] " : "[ ] ")
        default:
            guard let list else { return (listStart..<listStart, "- ") }
            return (list.lowerBound..<(box ?? list).upperBound, remove ? "" : "- ")
        }
    }
}

private enum LineFormatting {
    static func toggle(_ key: FormattingKey, in source: NSString, _ selection: Range<Int>) -> SourceEdit {
        let lines = source.lines(touching: selection)
        var starts: [Int] = []
        var markers: [LineMarkers] = []
        var at = lines.lowerBound
        while at <= lines.upperBound {
            let end = min(source.lineEnd(from: at), lines.upperBound)
            starts.append(at)
            markers.append(LineMarkers(Array(source.substring(with: NSRange(at..<end)).unicodeScalars)))
            at = end + 1
        }

        var changes: [(range: Range<Int>, replacement: String)]
        if key == .heading {
            // Every line follows the first: `##`, `###`, none.
            let prefix =
                switch markers[0].headingLevel {
                case 0, 1: "## "
                case 2: "### "
                default: ""
                }
            changes = markers.map { ($0.heading ?? $0.headingStart..<$0.headingStart, prefix) }
        } else {
            let remove = markers.allSatisfy { $0.has(key) }
            changes = markers.filter { remove || !$0.has(key) }.map { $0.change(key, remove: remove) }
            starts = zip(starts, markers).filter { remove || !$0.1.has(key) }.map(\.0)
        }
        changes = zip(starts, changes).map { start, change in
            ((change.range.lowerBound + start)..<(change.range.upperBound + start), change.replacement)
        }

        /// The cursor stays with its text; one inside a marker ends up behind it.
        func moved(_ offset: Int) -> Int {
            var shift = 0
            for (range, replacement) in changes where offset >= range.lowerBound {
                shift += replacement.utf16.count - (min(offset, range.upperBound) - range.lowerBound)
            }
            return offset + shift
        }
        let whole = (changes.first?.range.lowerBound ?? 0)..<(changes.last?.range.upperBound ?? 0)
        var replacement = ""
        var from = whole.lowerBound
        for change in changes {
            replacement += source.substring(with: NSRange(from..<change.range.lowerBound)) + change.replacement
            from = change.range.upperBound
        }
        return SourceEdit(
            range: whole, replacement: replacement,
            selection: moved(selection.lowerBound)..<moved(selection.upperBound))
    }
}

extension NSString {
    /// Where the line holding `offset` starts.
    func lineStart(of offset: Int) -> Int {
        let found = range(of: "\n", options: [.backwards, .literal], range: NSRange(0..<offset))
        return found.location == NSNotFound ? 0 : NSMaxRange(found)
    }

    /// The line break (or the end of the text) at or after `offset`.
    func lineEnd(from offset: Int) -> Int {
        let found = range(of: "\n", options: .literal, range: NSRange(offset..<length))
        return found.location == NSNotFound ? length : found.location
    }

    /// The whole lines `selection` is in, the last line break excluded. A selection that ends at the
    /// start of a line has nothing of that line.
    func lines(touching selection: Range<Int>) -> Range<Int> {
        let last = selection.isEmpty ? selection.upperBound : selection.upperBound - 1
        return lineStart(of: selection.lowerBound)..<lineEnd(from: last)
    }
}
