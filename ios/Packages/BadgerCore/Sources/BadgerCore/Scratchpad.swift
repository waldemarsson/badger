import Foundation
import GRDB

/// The scratchpad's text. `updatedAt` is `nil` until the first save.
public struct Scratchpad: Equatable, Sendable {
    public var body: String
    public var updatedAt: String?
    /// Kept when the pad is cleared or saved as a note.
    public var kind: NoteKind

    public init(body: String = "", updatedAt: String? = nil, kind: NoteKind = .markdown) {
        self.body = body
        self.updatedAt = updatedAt
        self.kind = kind
    }
}

/// The scratchpad, ported from `src-tauri/src/commands/scratchpad.rs`: one persistent buffer
/// (row 1, written on first save) that stays out of notes search and links. A pad that was never
/// written is never synced.
public struct ScratchpadRepository: Sendable {
    let database: BadgerDatabase
    let clock: any BadgerClock

    public init(database: BadgerDatabase, clock: any BadgerClock) {
        self.database = database
        self.clock = clock
    }

    /// The pad; empty Markdown before its first save (nothing is written).
    public func get() throws -> Scratchpad {
        try database.writer.read { db in try Self.fetch(db) }
    }

    /// Replaces the text (empty clears it; the kind stays). JSON is limited to 5 MB.
    @discardableResult
    public func setBody(_ body: String) throws -> Scratchpad {
        let now = clock.localNow().description
        let overLimit = body.utf8.count > NoteRepository.maxJSONBytes
        return try database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET Body = excluded.Body, UpdatedAt = excluded.UpdatedAt
                    WHERE Body IS NOT excluded.Body AND NOT (? AND Kind = 'json')
                    """, arguments: [body, now, overLimit])
            if db.changesCount == 0, overLimit, try Self.fetch(db).kind == .json {
                throw BadgerError(NoteRepository.jsonTooLarge)
            }
            return try Self.fetch(db)
        }
    }

    /// Switches between Markdown and JSON, first storing `body` (the editor's pending text) when
    /// given; the text is never converted. Switching to JSON checks the 5 MB limit; nothing
    /// changes when it fails.
    @discardableResult
    public func setKind(_ kind: NoteKind, body: String? = nil) throws -> Scratchpad {
        let now = clock.localNow().description
        return try database.writer.write { db in
            if let body { try Self.store(body, now, db) }
            try db.execute(
                sql: """
                    INSERT INTO scratchpad (id, Body, UpdatedAt, Kind) VALUES (1, '', ?, ?)
                    ON CONFLICT (id) DO UPDATE SET Kind = excluded.Kind
                    """, arguments: [now, kind.rawValue])
            let bytes = try Int.fetchOne(db, sql: "SELECT length(CAST(Body AS BLOB)) FROM scratchpad WHERE id = 1") ?? 0
            if kind == .json && bytes > NoteRepository.maxJSONBytes { throw BadgerError(NoteRepository.jsonTooLarge) }
            return try Self.fetch(db)
        }
    }

    /// Empties the pad, keeping its kind.
    @discardableResult
    public func clear() throws -> Scratchpad {
        try setBody("")
    }

    /// Turns the pad into a root note of its kind titled `title` with `body` (its live text),
    /// then clears it (keeping the kind), in one transaction. The title follows the notes rules
    /// and a JSON body the size limit; on any error nothing changes.
    @discardableResult
    public func saveAsNote(title: String, body: String) throws -> Note {
        let now = clock.localNow().description
        return try database.writer.write { db in
            let kind = try Self.fetch(db).kind
            let id = try NoteRepository.insertTitled(title, body, kind, nil, now, db)
            try Self.store("", now, db)
            return try NoteRepository.fetch(id, db)
        }
    }

    /// Writes the body (creating the row); an identical body keeps `UpdatedAt`.
    private static func store(_ body: String, _ now: String, _ db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, ?, ?)
                ON CONFLICT (id) DO UPDATE SET Body = excluded.Body, UpdatedAt = excluded.UpdatedAt
                WHERE Body IS NOT excluded.Body
                """, arguments: [body, now])
    }

    private static func fetch(_ db: Database) throws -> Scratchpad {
        guard let row = try Row.fetchOne(db, sql: "SELECT Body, UpdatedAt, Kind FROM scratchpad WHERE id = 1") else {
            return Scratchpad()
        }
        return Scratchpad(
            body: row["Body"], updatedAt: row["UpdatedAt"], kind: NoteKind(rawValue: row["Kind"]) ?? .markdown)
    }
}

extension HandoverRepository {
    /// The note title a handover is saved under.
    public static func noteTitle(date: String) -> String { "Handover \(date)" }

    /// Copies the handover for `date` into a root Markdown note titled `Handover YYYY-MM-DD`
    /// (`handovers.rs` on the Mac). The handover stays; the title must be free.
    @discardableResult
    public func saveAsNote(date: String) throws -> Note {
        let date = try Self.checkDate(date)
        let now = clock.localNow().description
        return try database.writer.write { db in
            guard
                let body = try String.fetchOne(db, sql: "SELECT Body FROM handovers WHERE Date = ?", arguments: [date])
            else { throw BadgerError("Handover not found") }
            let id = try NoteRepository.insertTitled(Self.noteTitle(date: date), body, .markdown, nil, now, db)
            return try NoteRepository.fetch(id, db)
        }
    }
}
