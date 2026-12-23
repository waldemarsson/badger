import Foundation
import GRDB

/// A note's editor mode. JSON notes are title-only in search and links.
public enum NoteKind: String, Sendable, CaseIterable {
    case markdown, json
}

/// A full note, body included.
public struct Note: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var syncId: String
    public var folderId: Int64?
    public var title: String
    public var body: String
    public var pinned: Bool
    /// Local wall-clock times, like the Mac (`2026-11-09T10:00:00.000`).
    public var createdAt: String
    public var updatedAt: String
    /// Manual order within the folder (shown pinned first, then `position`, then id).
    public var position: Int64
    public var kind: NoteKind
}

/// A note for the list: the body replaced by a plain-text excerpt (empty for JSON notes).
public struct NoteSummary: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var syncId: String
    public var folderId: Int64?
    public var title: String
    public var excerpt: String
    public var pinned: Bool
    public var createdAt: String
    public var updatedAt: String
    public var position: Int64
    public var kind: NoteKind

    public init(_ note: Note) {
        id = note.id
        syncId = note.syncId
        folderId = note.folderId
        title = note.title
        excerpt = note.kind == .json ? "" : MarkdownDocument.excerpt(body: note.body, title: note.title)
        pinned = note.pinned
        createdAt = note.createdAt
        updatedAt = note.updatedAt
        position = note.position
        kind = note.kind
    }
}

/// Text with highlighted ranges (search hits).
public struct HighlightedText: Equatable, Sendable {
    public var text: String
    public var highlights: [Range<String.Index>]

    /// Parses FTS5 output with hits wrapped in `\u{2}` … `\u{3}`.
    init(marked: String) {
        var plain = String.UnicodeScalarView()
        var ranges: [Range<Int>] = []
        var start: Int?
        for scalar in marked.unicodeScalars {
            if scalar == NoteRepository.hitStart {
                start = plain.count
            } else if scalar == NoteRepository.hitEnd {
                if let from = start, plain.count > from { ranges.append(from..<plain.count) }
                start = nil
            } else {
                plain.append(scalar)
            }
        }
        let text = String(plain)
        let scalars = text.unicodeScalars
        self.text = text
        highlights = ranges.map {
            scalars.index(
                scalars.startIndex, offsetBy: $0.lowerBound)..<scalars.index(
                    scalars.startIndex, offsetBy: $0.upperBound)
        }
    }
}

/// A search result.
public struct NoteHit: Identifiable, Equatable, Sendable {
    public var note: NoteSummary
    public var title: HighlightedText
    /// A body excerpt around the hits; empty when the body has no highlighted hit.
    public var snippet: HighlightedText
    /// Folder names from the root down; empty at the root.
    public var folderPath: [String]
    public var id: Int64 { note.id }
}

/// A note linking to another one.
public struct Backlink: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var title: String
    /// The line around the first link, markers stripped.
    public var snippet: String
}

/// A task linking a note (`tasks.NoteSyncId`).
public struct LinkedTask: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var syncId: String
    public var title: String
    public var done: Bool
}

/// Notes, ported from `src-tauri/src/commands/notes.rs`: globally unique titles
/// (case-insensitively, non-ASCII too), Markdown or JSON bodies, the derived search (`notes_fts`)
/// and link (`note_refs`) indexes, and wikilink rewriting on rename.
public struct NoteRepository: Sendable {
    public static let maxTitleCharacters = 200
    /// Largest JSON body in UTF-8 bytes. Markdown bodies have no limit.
    public static let maxJSONBytes = 5 * 1024 * 1024
    public static let jsonTooLarge = "JSON notes are limited to 5 MB"
    static let untitled = "Untitled"
    static let hitStart: Unicode.Scalar = "\u{2}"
    static let hitEnd: Unicode.Scalar = "\u{3}"
    /// The trigram tokenizer can't match shorter terms.
    static let minTrigramCharacters = 3

    let database: BadgerDatabase
    let clock: any BadgerClock

    public init(database: BadgerDatabase, clock: any BadgerClock) {
        self.database = database
        self.clock = clock
    }

    // MARK: Reading

    /// Every note without its body, in tree order within each folder: pinned first, then
    /// `Position`, then id.
    public func listSummaries() throws -> [NoteSummary] {
        try database.writer.read { db in
            try Row.fetchAll(
                db, sql: "\(Self.selectList) ORDER BY Pinned DESC, Position, id"
            ).map { NoteSummary(Self.make($0)) }
        }
    }

    public func note(id: Int64) throws -> Note {
        try database.writer.read { db in try Self.fetch(id, db) }
    }

    /// The note with `syncId`, `nil` when it isn't here (yet).
    public func note(syncId: String) throws -> Note? {
        try database.writer.read { db in
            try Row.fetchOne(db, sql: "\(Self.selectNotes) WHERE SyncId = ?", arguments: [syncId]).map(Self.make)
        }
    }

    /// The note titled `title` (case-insensitively, non-ASCII too), or with it as a frontmatter
    /// alias: what a `[[wikilink]]` opens.
    public func resolve(title: String) throws -> NoteSummary? {
        let target = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let notes = try listSummaries()
        if let note = notes.first(where: { $0.title.lowercased() == target }) { return note }
        let aliased = try database.writer.read { db in
            try Row.fetchAll(
                db, sql: "SELECT id, Body FROM notes WHERE Kind = 'markdown' AND Body LIKE '---%' ORDER BY id"
            )
            .first { row in
                FrontmatterParser.aliases(row["Body"]).contains { $0.lowercased() == target }
            }.map { $0["id"] as Int64 }
        }
        return aliased.flatMap { id in notes.first { $0.id == id } }
    }

    /// Titles by `SyncId`, for task rows that link a note.
    public func titlesBySyncId() throws -> [String: String] {
        try database.writer.read { db in
            var out: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT SyncId, Title FROM notes WHERE SyncId IS NOT NULL") {
                out[row["SyncId"]] = row["Title"]
            }
            return out
        }
    }

    /// The title of the note a task links (`NoteSyncId`), `nil` when it isn't here.
    public func noteTitle(forSyncId syncId: String) throws -> String? {
        try database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT Title FROM notes WHERE SyncId = ?", arguments: [syncId])
        }
    }

    /// Tasks linking the note with `noteSyncId`: open ones first, then by title.
    public func linkedTasks(noteSyncId: String) throws -> [LinkedTask] {
        try database.writer.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT id, SyncId, Title, Done FROM tasks WHERE NoteSyncId = ? ORDER BY Done, Title, id",
                arguments: [noteSyncId]
            ).map { LinkedTask(id: $0["id"], syncId: $0["SyncId"] ?? "", title: $0["Title"], done: $0["Done"]) }
        }
    }

    /// Tags in use, for the search filter chips.
    public func tagSuggestions() throws -> [String] {
        try database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT Target FROM note_refs WHERE Kind = 'tag' ORDER BY Target")
        }
    }

    /// What `[[` and `#` offer while writing note `id`.
    public func linkTargets(noteId id: Int64) throws -> NoteLinkTargets {
        try database.writer.read { db in
            NoteLinkTargets(
                titles: try String.fetchAll(db, sql: "SELECT Title FROM notes WHERE id != ?", arguments: [id]),
                ownTitle: try String.fetchOne(db, sql: "SELECT Title FROM notes WHERE id = ?", arguments: [id]) ?? "",
                tags: try String.fetchAll(
                    db, sql: "SELECT DISTINCT Target FROM note_refs WHERE Kind = 'tag' AND NoteId != ?",
                    arguments: [id]))
        }
    }

    /// Notes linking to note `id` (its title or a frontmatter alias, case-insensitively),
    /// itself excluded, most recently updated first.
    public func backlinks(noteId id: Int64) throws -> [Backlink] {
        try database.writer.read { db in
            let note = try Self.fetch(id, db)
            var targets = [note.title.lowercased()]
            if note.kind == .markdown {
                for alias in FrontmatterParser.aliases(note.body).map({ $0.lowercased() })
                where !targets.contains(alias) {
                    targets.append(alias)
                }
            }
            let json = String(decoding: try JSONEncoder().encode(targets), as: UTF8.self)
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT id, Title, Body FROM notes
                    WHERE id != ? AND id IN (SELECT NoteId FROM note_refs
                        WHERE Kind = 'link' AND Target IN (SELECT value FROM json_each(?)))
                    ORDER BY UpdatedAt DESC, id
                    """, arguments: [id, json]
            ).map { Backlink(id: $0["id"], title: $0["Title"], snippet: Self.backlinkSnippet($0["Body"], targets)) }
        }
    }

    // MARK: Writing

    /// Creates an empty Markdown note in `folderId` (root = `nil`) titled with the first free
    /// `Untitled[ n]`.
    @discardableResult
    public func create(folderId: Int64? = nil) throws -> Note {
        let now = clock.localNow().description
        return try database.writer.write { db in
            try FolderRepository.ensureExists(folderId, db)
            let taken = try Self.lowercaseTitles(except: nil, db)
            var title = Self.untitled
            var n = 2
            while taken.contains(title.lowercased()) {
                title = "\(Self.untitled) \(n)"
                n += 1
            }
            return try Self.fetch(try Self.insert(title, "", .markdown, folderId, now, db), db)
        }
    }

    /// Creates a note titled `title` (validated, unique), e.g. following an unresolved wikilink.
    @discardableResult
    public func createTitled(
        _ title: String, folderId: Int64? = nil, body: String = "", kind: NoteKind = .markdown
    ) throws -> Note {
        let now = clock.localNow().description
        return try database.writer.write { db in
            try FolderRepository.ensureExists(folderId, db)
            return try Self.fetch(try Self.insertTitled(title, body, kind, folderId, now, db), db)
        }
    }

    /// Copies a note into its folder under the first free `<Title> (2)`, `(3)`, … title.
    @discardableResult
    public func duplicate(id: Int64) throws -> Note {
        let now = clock.localNow().description
        return try database.writer.write { db in
            let note = try Self.fetch(id, db)
            let title = Self.freeTitle(note.title, taken: try Self.lowercaseTitles(except: nil, db))
            return try Self.fetch(try Self.insert(title, note.body, note.kind, note.folderId, now, db), db)
        }
    }

    /// Renames a note and retargets `[[Old]]` / `[[Old|alias]]` links in every note at the new
    /// title, in one transaction. Rewritten notes keep `UpdatedAt` (not an edit) but get a new
    /// `UpdatedAtUtc`, so they sync. An unchanged title is a no-op. Returns the rewritten ids.
    @discardableResult
    public func rename(id: Int64, to title: String) throws -> (note: NoteSummary, rewrittenIds: [Int64]) {
        let title = try Self.cleanTitle(title)
        let now = clock.localNow().description
        return try database.writer.write { db in
            let old = try Self.fetch(id, db)
            if try Self.lowercaseTitles(except: id, db).contains(title.lowercased()) {
                throw Self.duplicateTitle(title)
            }
            var rewritten: [Int64] = []
            try Self.mapUnique(title) {
                try db.execute(
                    sql: "UPDATE notes SET Title = ?, UpdatedAt = ? WHERE id = ? AND Title IS NOT ?",
                    arguments: [title, now, id, title])
            }
            if db.changesCount > 0 {
                try Self.index(id, db)
                let ids = try Int64.fetchAll(
                    db, sql: "SELECT NoteId FROM note_refs WHERE Kind = 'link' AND Target = ? ORDER BY NoteId",
                    arguments: [old.title.lowercased()])
                for noteId in ids {
                    let body = try String.fetchOne(db, sql: "SELECT Body FROM notes WHERE id = ?", arguments: [noteId])
                    guard let body,
                        let updated = NoteLinksExtractor.rewriteWikilinks(in: body, from: old.title, to: title)
                    else { continue }
                    try db.execute(sql: "UPDATE notes SET Body = ? WHERE id = ?", arguments: [updated, noteId])
                    try Self.index(noteId, db)
                    rewritten.append(noteId)
                }
            }
            return (NoteSummary(try Self.fetch(id, db)), rewritten)
        }
    }

    /// Replaces the body. An identical body is a no-op that keeps `UpdatedAt`; a JSON note's body
    /// is limited to 5 MB.
    @discardableResult
    public func updateBody(id: Int64, _ body: String) throws -> NoteSummary {
        let now = clock.localNow().description
        let overLimit = body.utf8.count > Self.maxJSONBytes
        return try database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE notes SET Body = ?, UpdatedAt = ?
                    WHERE id = ? AND Body IS NOT ? AND NOT (? AND Kind = 'json')
                    """, arguments: [body, now, id, body, overLimit])
            if db.changesCount > 0 {
                try Self.index(id, db)
            } else if overLimit,
                try String.fetchOne(db, sql: "SELECT Kind FROM notes WHERE id = ?", arguments: [id])
                    == NoteKind.json.rawValue
            {
                throw BadgerError(Self.jsonTooLarge)
            }
            return NoteSummary(try Self.fetch(id, db))
        }
    }

    /// Switches between Markdown and JSON, first storing `body` (the editor's pending text) when
    /// given. The text is never converted. Switching to JSON checks the 5 MB limit; nothing
    /// changes when it fails.
    @discardableResult
    public func setKind(id: Int64, _ kind: NoteKind, body: String? = nil) throws -> NoteSummary {
        if kind == .json, let body, body.utf8.count > Self.maxJSONBytes { throw BadgerError(Self.jsonTooLarge) }
        let now = clock.localNow().description
        return try database.writer.write { db in
            var changed = false
            if let body {
                try db.execute(
                    sql: "UPDATE notes SET Body = ?, UpdatedAt = ? WHERE id = ? AND Body IS NOT ?",
                    arguments: [body, now, id, body])
                changed = db.changesCount > 0
            }
            try db.execute(
                sql: "UPDATE notes SET Kind = ? WHERE id = ? AND Kind IS NOT ?",
                arguments: [kind.rawValue, id, kind.rawValue])
            changed = changed || db.changesCount > 0
            guard
                let bytes = try Int.fetchOne(
                    db, sql: "SELECT length(CAST(Body AS BLOB)) FROM notes WHERE id = ?", arguments: [id])
            else { throw BadgerError("Note not found") }
            if kind == .json && bytes > Self.maxJSONBytes { throw BadgerError(Self.jsonTooLarge) }
            if changed { try Self.index(id, db) }
            return NoteSummary(try Self.fetch(id, db))
        }
    }

    /// Pins or unpins without touching `UpdatedAt`: pinning puts the note at the bottom of the
    /// pinned group, unpinning at the top of the unpinned one.
    @discardableResult
    public func setPinned(id: Int64, _ pinned: Bool) throws -> NoteSummary {
        try database.writer.write { db in
            let note = try Self.fetch(id, db)
            if note.pinned != pinned {
                try db.execute(sql: "UPDATE notes SET Pinned = ? WHERE id = ?", arguments: [pinned, id])
                let (pinnedIds, unpinnedIds) = try Self.groups(note.folderId, except: id, db)
                try Self.writePositions(pinnedIds + [id] + unpinnedIds, db)
            }
            return NoteSummary(try Self.fetch(id, db))
        }
    }

    /// Moves a note into `folderId` (root = `nil`) at `index` within its pin group there (clamped;
    /// `nil`: the top), renumbering the folder's notes. `UpdatedAt` is untouched.
    @discardableResult
    public func move(id: Int64, toFolder folderId: Int64?, index: Int? = nil) throws -> NoteSummary {
        try database.writer.write { db in
            try FolderRepository.ensureExists(folderId, db)
            let note = try Self.fetch(id, db)
            try db.execute(sql: "UPDATE notes SET FolderId = ? WHERE id = ?", arguments: [folderId, id])
            var (pinnedIds, unpinnedIds) = try Self.groups(folderId, except: id, db)
            if note.pinned {
                pinnedIds.insert(id, at: min(max(index ?? 0, 0), pinnedIds.count))
            } else {
                unpinnedIds.insert(id, at: min(max(index ?? 0, 0), unpinnedIds.count))
            }
            try Self.writePositions(pinnedIds + unpinnedIds, db)
            return NoteSummary(try Self.fetch(id, db))
        }
    }

    /// Ticks or unticks the `index`th task checkbox (`MarkdownDocument.Checkbox.index`).
    @discardableResult
    public func toggleCheckbox(noteId: Int64, index: Int) throws -> NoteSummary {
        let note = try note(id: noteId)
        guard let body = HandoverRepository.toggleCheckbox(in: note.body, index: index) else {
            throw BadgerError("Checkbox not found")
        }
        return try updateBody(id: noteId, body)
    }

    /// Deletes a note: its search row goes, its link rows cascade, and tasks linking it are
    /// unlinked (and queued for sync), like the Mac's `ON DELETE SET NULL`.
    public func delete(id: Int64) throws {
        try database.writer.write { db in
            let syncId = try String.fetchOne(db, sql: "SELECT SyncId FROM notes WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id])
            guard db.changesCount > 0 else { throw BadgerError("Note not found") }
            try db.execute(sql: "DELETE FROM notes_fts WHERE rowid = ?", arguments: [id])
            if let syncId {
                try db.execute(sql: "UPDATE tasks SET NoteSyncId = NULL WHERE NoteSyncId = ?", arguments: [syncId])
            }
        }
    }

    // MARK: Search

    /// Search over titles and plain-text bodies. A `#tag` term filters by tag (itself or nested
    /// below it); every other term must occur as a case-insensitive substring; all must match.
    /// Terms of 3+ characters use the trigram index (BM25, a title hit worth ten body hits, with
    /// highlights); shorter ones filter in Swift (Unicode case folding). Without a 3+ character
    /// term: title matches first, then most recently updated. A blank query finds nothing.
    public func search(_ query: String, limit: Int? = nil) throws -> [NoteHit] {
        var tags: [String] = []
        var terms: [String] = []
        for term in query.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            if let tag = NoteLinksExtractor.tagTerm(term) {
                tags.append(tag)
            } else {
                let cleaned = Self.stripHitMarkers(term)
                if !cleaned.isEmpty { terms.append(cleaned) }
            }
        }
        if terms.isEmpty && tags.isEmpty { return [] }
        let long = terms.filter { $0.unicodeScalars.count >= Self.minTrigramCharacters }
        let short = terms.filter { $0.unicodeScalars.count < Self.minTrigramCharacters }.map { $0.lowercased() }

        var sql = """
            SELECT n.id, n.SyncId, n.FolderId, n.Title, CASE WHEN n.Kind = 'json' THEN '' ELSE n.Body END AS Body,
                n.Pinned, n.CreatedAt, n.UpdatedAt, n.Position, n.Kind,
                notes_fts.Title AS PlainTitle, notes_fts.Body AS PlainBody,
            """
        sql +=
            long.isEmpty
            ? " n.Title AS TitleMarked, '' AS Snippet"
            : " highlight(notes_fts, 0, char(2), char(3)) AS TitleMarked,"
                + " snippet(notes_fts, 1, char(2), char(3), '…', 64) AS Snippet"
        sql += " FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid"
        var filters: [String] = []
        var arguments = StatementArguments()
        if !long.isEmpty {
            filters.append("notes_fts MATCH ?")
            _ = arguments.append(contentsOf: [
                long.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: " ")
            ])
        }
        for tag in tags {
            filters.append(
                "n.id IN (SELECT NoteId FROM note_refs WHERE Kind = 'tag' AND (Target = ? OR substr(Target, 1, ?) = ? || '/'))"
            )
            _ = arguments.append(contentsOf: [tag, tag.unicodeScalars.count + 1, tag])
        }
        if !filters.isEmpty { sql += " WHERE " + filters.joined(separator: " AND ") }
        sql +=
            long.isEmpty
            ? " ORDER BY n.UpdatedAt DESC, n.id" : " ORDER BY bm25(notes_fts, 10.0, 1.0), n.UpdatedAt DESC, n.id"
        sql += " LIMIT ?"
        _ = arguments.append(contentsOf: [short.isEmpty ? (limit ?? -1) : -1])

        let (rows, folders) = try database.writer.read { db in
            (try Row.fetchAll(db, sql: sql, arguments: arguments), try FolderRepository.fetchAll(db))
        }
        var hits = rows.compactMap { row -> (NoteHit, String)? in
            let title = (row["PlainTitle"] as String? ?? "").lowercased()
            let body = (row["PlainBody"] as String? ?? "").lowercased()
            guard short.allSatisfy({ title.contains($0) || body.contains($0) }) else { return nil }
            let note = Self.make(row)
            let snippet: String = row["Snippet"] ?? ""
            let hit = NoteHit(
                note: NoteSummary(note), title: HighlightedText(marked: row["TitleMarked"] ?? note.title),
                snippet: HighlightedText(marked: snippet.unicodeScalars.contains(Self.hitStart) ? snippet : ""),
                folderPath: FolderRepository.path(of: note.folderId, in: folders))
            return (hit, title)
        }
        if long.isEmpty, let first = short.first {
            // No ranking without MATCH: title matches first (stable, so most recent next).
            hits = hits.filter { $0.1.contains(first) } + hits.filter { !$0.1.contains(first) }
        }
        return Array(hits.map(\.0).prefix(limit ?? Int.max))
    }

    // MARK: Shared with other repositories and sync

    /// `title` trimmed, 1–200 characters, without `[ ] | #` or a backtick.
    public static func cleanTitle(_ title: String) throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw BadgerError("Title is required") }
        if trimmed.unicodeScalars.count > maxTitleCharacters { throw BadgerError("Title is too long") }
        if trimmed.contains(where: { "[]|#`".contains($0) }) { throw BadgerError("Title can't contain [ ] | # or `") }
        return trimmed
    }

    /// `base (2)`, `base (3)`, … — the first title not in `taken` (lowercased), `base` shortened
    /// so the whole title fits in 200 characters (`free_note_title` on the Mac).
    static func freeTitle(_ base: String, taken: Set<String>) -> String {
        var n = 2
        while true {
            let suffix = " (\(n))"
            let keep = maxTitleCharacters - suffix.unicodeScalars.count
            let stem = String(String.UnicodeScalarView(base.unicodeScalars.prefix(keep))).trimmingTrailingWhitespace()
            let candidate = stem + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    /// Validates `title` and inserts a note, inside the caller's transaction.
    static func insertTitled(
        _ title: String, _ body: String, _ kind: NoteKind, _ folderId: Int64?, _ now: String, _ db: Database
    ) throws -> Int64 {
        let title = try cleanTitle(title)
        if try lowercaseTitles(except: nil, db).contains(title.lowercased()) { throw duplicateTitle(title) }
        return try insert(title, body, kind, folderId, now, db)
    }

    /// Inserts a note at the top of its folder and indexes it.
    private static func insert(
        _ title: String, _ body: String, _ kind: NoteKind, _ folderId: Int64?, _ now: String, _ db: Database
    ) throws -> Int64 {
        if kind == .json && body.utf8.count > maxJSONBytes { throw BadgerError(jsonTooLarge) }
        try mapUnique(title) {
            try db.execute(
                sql: """
                    INSERT INTO notes (FolderId, Title, Body, Kind, Pinned, CreatedAt, UpdatedAt, Position)
                    VALUES (?, ?, ?, ?, 0, ?, ?, (SELECT COALESCE(MIN(Position) - 1, 0) FROM notes WHERE FolderId IS ?))
                    """, arguments: [folderId, title, body, kind.rawValue, now, now, folderId])
        }
        let id = db.lastInsertedRowID
        try index(id, db)
        return id
    }

    /// Rewrites one note's `notes_fts` and `note_refs` rows from its stored title, body and kind.
    static func index(_ id: Int64, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM notes_fts WHERE rowid = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM note_refs WHERE NoteId = ?", arguments: [id])
        guard let row = try Row.fetchOne(db, sql: "SELECT Title, Body, Kind FROM notes WHERE id = ?", arguments: [id])
        else { return }
        let json = (row["Kind"] as String) == NoteKind.json.rawValue
        let body: String = json ? "" : row["Body"]
        try db.execute(
            sql: "INSERT INTO notes_fts (rowid, Title, Body) VALUES (?, ?, ?)",
            arguments: [
                id, stripHitMarkers(row["Title"]), json ? "" : stripHitMarkers(MarkdownDocument.plainText(body)),
            ])
        guard !json else { return }
        var seen = Set<String>()
        for ref in NoteLinksExtractor.extract(body) where seen.insert("\(ref.kind.rawValue):\(ref.target)").inserted {
            try db.execute(
                sql: "INSERT INTO note_refs (NoteId, Kind, Target) VALUES (?, ?, ?)",
                arguments: [id, ref.kind.rawValue, ref.target])
        }
    }

    /// Lowercased titles of every note but `except`. Swift's `lowercased()` folds non-ASCII
    /// letters (`Å` → `å`), which SQLite's `NOCASE` does not.
    static func lowercaseTitles(except id: Int64?, _ db: Database) throws -> Set<String> {
        Set(
            try String.fetchAll(db, sql: "SELECT Title FROM notes WHERE id IS NOT ?", arguments: [id]).map {
                $0.lowercased()
            })
    }

    /// The notes in `folderId` other than `except`, in display order, as (pinned, unpinned).
    static func groups(_ folderId: Int64?, except id: Int64?, _ db: Database) throws -> ([Int64], [Int64]) {
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT id, Pinned FROM notes WHERE FolderId IS ? AND id IS NOT ? ORDER BY Pinned DESC, Position, id",
            arguments: [folderId, id])
        return (rows.filter { $0["Pinned"] }.map { $0["id"] }, rows.filter { !$0["Pinned"] }.map { $0["id"] })
    }

    static func writePositions(_ ids: [Int64], _ db: Database) throws {
        for (position, id) in ids.enumerated() {
            try db.execute(sql: "UPDATE notes SET Position = ? WHERE id = ?", arguments: [position, id])
        }
    }

    static func fetch(_ id: Int64, _ db: Database) throws -> Note {
        guard let row = try Row.fetchOne(db, sql: "\(selectNotes) WHERE id = ?", arguments: [id]) else {
            throw BadgerError("Note not found")
        }
        return make(row)
    }

    static func duplicateTitle(_ title: String) -> BadgerError {
        BadgerError("A note named \"\(title)\" already exists")
    }

    /// A unique-index violation (a race past the Swift-side check) as the duplicate message.
    private static func mapUnique(_ title: String, _ write: () throws -> Void) throws {
        do {
            try write()
        } catch let error as DatabaseError where error.extendedResultCode == .SQLITE_CONSTRAINT_UNIQUE {
            throw duplicateTitle(title)
        }
    }

    static func stripHitMarkers(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != hitStart && $0 != hitEnd }))
    }

    private static let selectNotes =
        "SELECT id, SyncId, FolderId, Title, Body, Pinned, CreatedAt, UpdatedAt, Position, Kind FROM notes"
    /// The list never reads JSON bodies (their excerpt is empty).
    private static let selectList = """
        SELECT id, SyncId, FolderId, Title, CASE WHEN Kind = 'json' THEN '' ELSE Body END AS Body, Pinned, CreatedAt,
            UpdatedAt, Position, Kind
        FROM notes
        """

    private static func make(_ row: Row) -> Note {
        Note(
            id: row["id"], syncId: row["SyncId"] ?? "", folderId: row["FolderId"], title: row["Title"],
            body: row["Body"],
            pinned: row["Pinned"], createdAt: row["CreatedAt"], updatedAt: row["UpdatedAt"], position: row["Position"],
            kind: NoteKind(rawValue: row["Kind"]) ?? .markdown)
    }

    /// The line around the first wikilink to one of `targets`: markers stripped, at most 120
    /// characters, starting up to 40 characters before the link when cut.
    static func backlinkSnippet(_ body: String, _ targets: [String]) -> String {
        let src = Array(body.unicodeScalars)
        guard
            let at = NoteLinksExtractor.extract(src).first(where: { $0.kind == .link && targets.contains($0.target) })?
                .range.lowerBound
        else { return "" }
        var lineStart = at
        while lineStart > 0 && src[lineStart - 1] != "\n" { lineStart -= 1 }
        var lineEnd = at
        while lineEnd < src.count && src[lineEnd] != "\n" { lineEnd += 1 }
        let line = FrontmatterParser.string(src, lineStart..<lineEnd)
        var text = Substring(line.trimmingCharacters(in: .whitespacesAndNewlines))
        while let rest = MarkdownDocument.stripMarker(text) { text = rest.drop { $0.isWhitespace } }
        if text.hasSuffix("|") { text = text.dropLast() }
        let scalars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)
        let limit = MarkdownDocument.maxExcerptCharacters
        if scalars.count <= limit { return String(String.UnicodeScalarView(scalars)) }
        // Where the link sits in the stripped text: count from its end, which stripping keeps.
        let linkFromEnd = lineEnd - at
        let link = max(0, scalars.count - linkFromEnd)
        let skip = max(0, link - 40)
        let window = String(String.UnicodeScalarView(scalars.dropFirst(skip).prefix(limit)))
            .trimmingCharacters(in: .whitespaces)
        return (skip > 0 ? "…" : "") + window + (skip + limit < scalars.count ? "…" : "")
    }
}

/// The notes tree as the Mac shows it (`src/lib/folders.ts`): in each folder its notes first
/// (pinned, then unpinned, each by `Position`, then id), then its subfolders (`Position`, then id).
public enum NoteTree {
    public enum Node: Identifiable, Equatable, Sendable {
        case note(NoteSummary)
        case folder(Folder)

        /// Unique across both kinds (notes and folders have separate id spaces).
        public var id: String {
            switch self {
            case .note(let note): "note-\(note.id)"
            case .folder(let folder): "folder-\(folder.id)"
            }
        }
    }

    /// The children of `folderId` (root = `nil`).
    public static func children(of folderId: Int64?, notes: [NoteSummary], folders: [Folder]) -> [Node] {
        let ownNotes = notes.filter { $0.folderId == folderId }.sorted {
            ($0.pinned ? 0 : 1, $0.position, $0.id) < ($1.pinned ? 0 : 1, $1.position, $1.id)
        }
        let ownFolders = folders.filter { $0.parentId == folderId }.sorted {
            ($0.position, $0.id) < ($1.position, $1.id)
        }
        return ownNotes.map(Node.note) + ownFolders.map(Node.folder)
    }

    /// One flattened row of the tree with its depth, for a list: expanded folders show their
    /// children below them.
    public struct Row: Identifiable, Equatable, Sendable {
        public var node: Node
        public var depth: Int
        public var id: String { node.id }
    }

    public static func rows(notes: [NoteSummary], folders: [Folder], expanded: Set<Int64>) -> [Row] {
        var out: [Row] = []
        var visited = Set<Int64>()
        func walk(_ folderId: Int64?, _ depth: Int) {
            for node in children(of: folderId, notes: notes, folders: folders) {
                out.append(Row(node: node, depth: depth))
                if case .folder(let folder) = node, expanded.contains(folder.id), visited.insert(folder.id).inserted {
                    walk(folder.id, depth + 1)
                }
            }
        }
        walk(nil, 0)
        return out
    }
}
