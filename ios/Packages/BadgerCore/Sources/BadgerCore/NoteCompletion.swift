import Foundation

/// A note link or tag offered while one is being typed.
public enum NoteSuggestion: Hashable, Sendable {
    case note(title: String)
    /// Links a note that doesn't exist; following the link creates it.
    case create(title: String)
    case tag(String)

    /// What the button says.
    public var label: String {
        switch self {
        case .note(let title): title
        case .create(let title): "Create “\(title)”"
        case .tag(let tag): "#\(tag)"
        }
    }
}

/// What `[[` and `#` can offer in one note, prepared once so that a keystroke only filters.
public struct NoteLinkTargets: Equatable, Sendable {
    struct Target: Equatable, Sendable {
        var name: String
        /// Lowercased, for matching.
        var key: String
    }

    /// The other notes' titles.
    let titles: [Target]
    /// The open note isn't offered, but a link with its title doesn't create a note either.
    let ownTitle: String
    /// Tags in the other notes. This note's come from its text, saved or not.
    let tags: [Target]
    let tagNames: Set<String>

    public init(titles: [String] = [], ownTitle: String = "", tags: [String] = []) {
        self.titles = titles.map { Target(name: $0, key: $0.lowercased()) }
        self.ownTitle = ownTitle.lowercased()
        self.tags = Self.offered(tags)
        tagNames = Set(tags)
    }

    /// `#task/3` and `#issue/3` are left out: they hold the Mac's local ids.
    static func offered(_ tags: some Sequence<String>) -> [Target] {
        tags.filter { !isEntityTag($0) }.map { Target(name: $0, key: $0) }
    }

    private static func isEntityTag(_ tag: String) -> Bool {
        let parts = tag.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && ["task", "issue"].contains(parts[0]) && !parts[1].isEmpty
            && parts[1].allSatisfy { ("0"..."9").contains($0) }
    }
}

/// The link or tag being typed at the cursor and what to offer for it. Triggers, ranking, `Create`
/// and closing brackets follow the Mac (`src/lib/note-links.ts`).
public struct NoteCompletion: Equatable, Sendable {
    public let suggestions: [NoteSuggestion]
    /// UTF-16 range that choosing a suggestion replaces.
    let range: Range<Int>
    /// An existing `|alias]]` or `]]` behind `range` that stays, in UTF-16 units.
    let kept: Int

    static let limit = 50

    /// `nil` when nothing is being typed there or nothing matches.
    /// - Parameters:
    ///   - cursor: UTF-16 offset.
    ///   - afterTagKey: a bare `#` opens the tags too (the `#` key put it there).
    public init?(text: String, cursor: Int, afterTagKey: Bool = false, targets: NoteLinkTargets) {
        let source = text as NSString
        guard cursor <= source.length else { return nil }
        let start = source.lineStart(of: cursor)
        let before = Array(source.substring(with: NSRange(start..<cursor)).unicodeScalars)
        let after = Array(source.substring(with: NSRange(cursor..<source.lineEnd(from: cursor))).unicodeScalars)
        guard let trigger = Trigger(before, after, afterTagKey: afterTagKey) else { return nil }

        // The cursor's line decides most keystrokes; only a link or tag needs the whole note.
        let src = Array(text.unicodeScalars)
        var from = 0
        var units = 0
        let target = cursor - Self.utf16Count(before[trigger.from...])
        while units < target {
            units += src[from].utf16.count
            from += 1
        }
        let scanner = MarkdownScanner(src, from: FrontmatterParser.bodyStart(src))
        guard !scanner.isCode(at: from) else { return nil }

        switch trigger.kind {
        case .link:
            suggestions = Self.links(trigger.query, targets)
            let tail = Self.linkTail(after)
            range = target..<(cursor + tail.replaced)
            kept = tail.kept
        case .tag:
            let unsaved = NoteLinksExtractor.newTags(scanner, typed: from, known: targets.tagNames)
            let tags = targets.tags + NoteLinkTargets.offered(unsaved)
            suggestions = Self.ranked(tags, trigger.query.lowercased()).map { .tag($0) }
            range = target..<cursor
            kept = 0
        }
        if suggestions.isEmpty { return nil }
    }

    /// Puts `suggestion` in for what was typed, the cursor behind the link or tag.
    public func choose(_ suggestion: NoteSuggestion) -> SourceEdit {
        let replacement =
            switch suggestion {
            case .note(let title), .create(let title): "[[" + title + (kept == 0 ? "]]" : "")
            case .tag(let tag): "#" + tag
            }
        let cursor = range.lowerBound + replacement.utf16.count + kept
        return SourceEdit(range: range, replacement: replacement, selection: cursor..<cursor)
    }

    // MARK: Trigger

    private struct Trigger {
        enum Kind { case link, tag }
        var kind: Kind
        /// Offset of the `#` or `[[` in the line.
        var from: Int
        var query: String

        init?(_ line: [Unicode.Scalar], _ after: [Unicode.Scalar], afterTagKey: Bool) {
            if let from = Self.openLink(line) {
                kind = .link
                self.from = from
                query = Self.string(line[(from + 2)...])
            } else if let from = Self.openTag(line, afterTagKey: afterTagKey) {
                // In front of a word the `#` tags that word; replacing or splitting it would lose text.
                if let next = after.first, NoteLinksExtractor.isTagChar(next) { return nil }
                kind = .tag
                self.from = from
                query = Self.string(line[(from + 1)...])
            } else {
                return nil
            }
            let before = line[..<from]
            let token = before[((before.lastIndex { $0.isFastWhitespace } ?? -1) + 1)...]
            if Self.string(token).contains("://") || Self.endsInsideInlineCode(before) { return nil }
        }

        /// `[[` and title text up to the end of the line; not `![[`, `\[[` or `[[[`.
        private static func openLink(_ line: [Unicode.Scalar]) -> Int? {
            guard let last = line.lastIndex(where: { "[]|#".unicodeScalars.contains($0) }), last > 0,
                line[last] == "[", line[last - 1] == "["
            else { return nil }
            if last > 1, "!\\[".unicodeScalars.contains(line[last - 2]) { return nil }
            return last - 1
        }

        /// `#` and tag characters up to the end of the line, where a tag can start; not a link's `](#…`.
        private static func openTag(_ line: [Unicode.Scalar], afterTagKey: Bool) -> Int? {
            guard let hash = line.lastIndex(where: { !NoteLinksExtractor.isTagChar($0) }), line[hash] == "#",
                hash + 1 < line.count || afterTagKey
            else { return nil }
            guard hash > 0 else { return hash }
            let isDestination = line[hash - 1] == "(" && hash > 1 && line[hash - 2] == "]"
            return line[hash - 1].isFastWhitespace || line[hash - 1] == "(" && !isDestination ? hash : nil
        }

        /// A backtick run without its closing one, as on the Mac.
        private static func endsInsideInlineCode(_ text: ArraySlice<Unicode.Scalar>) -> Bool {
            var open = 0
            var at = 0
            while at < text.count {
                if text[at] == "\\", open == 0 {
                    at += 2
                    continue
                }
                let run = text[at...].prefix { $0 == "`" }.count
                if run > 0 { open = open == 0 ? run : run == open ? 0 : open }
                at += max(run, 1)
            }
            return open > 0
        }

        private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
            String(String.UnicodeScalarView(scalars))
        }
    }

    /// What follows the cursor in a link: the rest of a title that is already closed is replaced
    /// with it, its alias and `]]` are kept, and a lone `]` counts as half of the closing.
    private static func linkTail(_ after: [Unicode.Scalar]) -> (replaced: Int, kept: Int) {
        func isClosing(_ at: Int) -> Bool { at + 1 < after.count && after[at] == "]" && after[at + 1] == "]" }
        let stop = after.firstIndex { "[]|#".unicodeScalars.contains($0) } ?? after.count
        if isClosing(stop) { return (utf16Count(after[..<stop]), 2) }
        if stop < after.count, after[stop] == "|" {
            let end = after[(stop + 1)...].firstIndex { "[]|#".unicodeScalars.contains($0) } ?? after.count
            if isClosing(end) {
                // In a table the separator is written `\|`.
                let bar = stop > 0 && after[stop - 1] == "\\" ? stop - 1 : stop
                return (utf16Count(after[..<bar]), utf16Count(after[bar..<(end + 2)]))
            }
        }
        return (after.first == "]" ? 1 : 0, 0)
    }

    private static func utf16Count(_ scalars: ArraySlice<Unicode.Scalar>) -> Int {
        scalars.reduce(0) { $0 + $1.utf16.count }
    }

    // MARK: Ranking

    /// The matching titles, then `Create`.
    private static func links(_ typed: String, _ targets: NoteLinkTargets) -> [NoteSuggestion] {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = typed.lowercased()
        var out = ranked(targets.titles, query).map { NoteSuggestion.note(title: $0) }
        let exists = targets.ownTitle == query || targets.titles.contains { $0.key == query }
        // A title the app would refuse can't be created by following the link.
        if !exists, let title = try? NoteRepository.cleanTitle(typed) { out.append(.create(title: title)) }
        return out
    }

    /// The first `limit` names holding `query`: the exact one, at the start, at a word's start,
    /// anywhere; alphabetical within each.
    private static func ranked(_ all: [NoteLinkTargets.Target], _ query: String) -> [String] {
        var ranks: [[String]] = [[], [], [], []]
        for target in all {
            guard let rank = query.isEmpty ? 0 : rank(target.key, query) else { continue }
            insert(target.name, into: &ranks[rank])
        }
        return Array(ranks.joined().prefix(limit))
    }

    /// Keeps the alphabetically first `limit` names: sorting thousands on every keystroke is too slow.
    private static func insert(_ name: String, into sorted: inout [String]) {
        if sorted.count == limit {
            guard isBefore(name, sorted[limit - 1]) else { return }
            sorted.removeLast()
        }
        var low = 0
        var high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if isBefore(name, sorted[middle]) { high = middle } else { low = middle + 1 }
        }
        sorted.insert(name, at: low)
    }

    private static func isBefore(_ a: String, _ b: String) -> Bool {
        let order = a.localizedCaseInsensitiveCompare(b)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }

    private static func rank(_ key: String, _ query: String) -> Int? {
        guard var found = key.range(of: query, options: .literal) else { return nil }
        if found.lowerBound == key.startIndex { return found.upperBound == key.endIndex ? 0 : 1 }
        while true {
            let previous = key.unicodeScalars[key.unicodeScalars.index(before: found.lowerBound)]
            if previous.isFastWhitespace || "/-_—(".unicodeScalars.contains(previous) { return 2 }
            let next = key.unicodeScalars.index(after: found.lowerBound)
            guard let again = key.range(of: query, options: .literal, range: next..<key.endIndex) else { return 3 }
            found = again
        }
    }
}

extension MarkdownScanner {
    /// Whether the character at `offset` is in a code block, inline code or an autolink.
    func isCode(at offset: Int) -> Bool {
        var lineStart = offset
        while lineStart > 0, src[lineStart - 1] != "\n" { lineStart -= 1 }
        guard let block = blocks.last(where: { $0.lineStart <= offset }) else { return false }
        if case .code = block.kind {
            // On the opening fence, or between the fences.
            return block.lineStart == lineStart || block.lines.contains { $0.contains(offset) }
        }
        let region: [Range<Int>]?
        if case .table(let rows) = block.kind {
            region = rows.joined().first { $0.contains(offset) }.map { [$0] }
        } else {
            region = block.lines.contains { $0.contains(offset) } ? block.lines : nil
        }
        guard let region else { return false }
        let inline = inline(region)
        guard let at = inline.map.firstIndex(of: offset) else { return false }
        return inline.spans.contains { range, span in
            guard range.contains(at) else { return false }
            switch span {
            case .code, .autolink: return true
            default: return false
            }
        }
    }
}
