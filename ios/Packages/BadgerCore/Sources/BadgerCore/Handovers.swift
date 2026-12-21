import Foundation
import GRDB

/// One day's end-of-day note. `dismissedAt` is set once its incoming card was dismissed.
public struct Handover: Equatable, Sendable {
    /// `YYYY-MM-DD`, the local day it was written.
    public var date: String
    public var body: String
    public var dismissedAt: String?
    public var createdAt: String
    public var updatedAt: String

    public init(date: String, body: String, dismissedAt: String? = nil, createdAt: String = "", updatedAt: String = "")
    {
        self.date = date
        self.body = body
        self.dismissedAt = dismissedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Handovers, ported from the Mac app (`src-tauri/src/commands/handovers.rs`, `src/lib/handovers.ts`).
public struct HandoverRepository: Sendable {
    let database: BadgerDatabase
    let clock: any BadgerClock

    public init(database: BadgerDatabase, clock: any BadgerClock) {
        self.database = database
        self.clock = clock
    }

    /// The handover written on `date`, `nil` when there is none.
    public func handover(on date: String) throws -> Handover? {
        let date = try Self.checkDate(date)
        return try database.writer.read { db in try fetch(date, db) }
    }

    /// Every handover, newest date first (dismissed ones included).
    public func list() throws -> [Handover] {
        try database.writer.read { db in
            try Row.fetchAll(db, sql: "\(selectHandovers) ORDER BY Date DESC").map(Self.make)
        }
    }

    /// Stores `body` for `date`, creating it on first save. An empty or whitespace-only body deletes
    /// it (and tombstones it for sync; typing again clears the tombstone). An identical body is a
    /// no-op that keeps `UpdatedAt`; `DismissedAt` is never touched.
    @discardableResult
    public func save(date: String, body: String) throws -> Handover? {
        let date = try Self.checkDate(date)
        let stamp = clock.localNow().description
        return try database.writer.write { db in
            if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try db.execute(sql: "DELETE FROM handovers WHERE Date = ?", arguments: [date])
                return nil
            }
            try db.execute(
                sql: """
                    INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES (?, ?, ?, ?)
                    ON CONFLICT(Date) DO UPDATE SET Body = excluded.Body, UpdatedAt = excluded.UpdatedAt
                    WHERE Body IS NOT excluded.Body
                    """, arguments: [date, body, stamp, stamp])
            return try fetch(date, db)
        }
    }

    /// Hides the handover's incoming card for good (it stays in history).
    @discardableResult
    public func dismiss(date: String) throws -> Handover {
        let date = try Self.checkDate(date)
        let stamp = clock.localNow().description
        return try database.writer.write { db in
            try db.execute(sql: "UPDATE handovers SET DismissedAt = ? WHERE Date = ?", arguments: [stamp, date])
            guard db.changesCount > 0, let handover = try fetch(date, db) else {
                throw BadgerError("Handover not found")
            }
            return handover
        }
    }

    /// Ticks or unticks the `index`th markdown task checkbox of the handover on `date`.
    @discardableResult
    public func toggleCheckbox(date: String, index: Int) throws -> Handover? {
        guard let handover = try handover(on: date) else { throw BadgerError("Handover not found") }
        guard let body = Self.toggleCheckbox(in: handover.body, index: index) else {
            throw BadgerError("Checkbox not found")
        }
        return try save(date: date, body: body)
    }

    // MARK: Pure helpers

    /// The first Monday–Friday after `date` (no holidays): Fri, Sat and Sun all give Monday.
    public static func nextWorkingDay(after date: LocalDate) -> LocalDate {
        var day = date.adding(days: 1)
        while day.isWeekend { day = day.adding(days: 1) }
        return day
    }

    /// The handover to show on Today: the single newest one written before `today`, if it is not
    /// dismissed and `today` is on or after its next working day. Older ones never stand in.
    public static func selectIncoming(_ handovers: [Handover], today: LocalDate) -> Handover? {
        let todayString = today.description
        guard
            let newest = handovers.filter({ $0.date < todayString }).max(by: { $0.date < $1.date }),
            newest.dismissedAt == nil, let written = LocalDate(newest.date)
        else { return nil }
        return today >= nextWorkingDay(after: written) ? newest : nil
    }

    /// `body` with its `index`th (0-based) task checkbox (`- [ ]` / `- [x]`, also `*` and `+`
    /// bullets, any indent) flipped; `nil` when there is no such checkbox.
    public static func toggleCheckbox(in body: String, index: Int) -> String? {
        var lines = body.components(separatedBy: "\n")
        var seen = 0
        for (i, line) in lines.enumerated() {
            guard let (ticked, _) = checkbox(line) else { continue }
            if seen == index {
                let indent = line.prefix { $0 == " " || $0 == "\t" }
                let rest = line.dropFirst(indent.count)
                lines[i] = "\(indent)\(rest.prefix(1)) [\(ticked ? " " : "x")]\(rest.dropFirst(5))"
                return lines.joined(separator: "\n")
            }
            seen += 1
        }
        return nil
    }

    /// One line of a handover body, for rendering its checkboxes as buttons.
    public struct Line: Equatable, Sendable {
        public var text: String
        /// The checkbox's index for `toggleCheckbox`; `nil` for plain text.
        public var checkbox: Int?
        public var ticked = false
    }

    /// `body` split into lines, checkboxes numbered exactly as `toggleCheckbox(in:index:)` counts them.
    public static func lines(of body: String) -> [Line] {
        var seen = 0
        return body.components(separatedBy: "\n").map { line in
            guard let (ticked, text) = checkbox(line) else { return Line(text: line) }
            defer { seen += 1 }
            return Line(text: text, checkbox: seen, ticked: ticked)
        }
    }

    /// Whether `line` is a task checkbox, and its text after the marker.
    private static func checkbox(_ line: String) -> (ticked: Bool, text: String)? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(indent.count)
        guard let bullet = rest.first, "-*+".contains(bullet) else { return nil }
        let ticked: Bool
        switch rest.dropFirst().prefix(4) {
        case " [ ]": ticked = false
        case " [x]", " [X]": ticked = true
        default: return nil
        }
        let after = rest.dropFirst(5)
        guard after.isEmpty || after.first == " " else { return nil }
        return (ticked, after.trimmingCharacters(in: .whitespaces))
    }

    /// A real date written exactly as `YYYY-MM-DD`.
    static func checkDate(_ date: String) throws -> String {
        guard LocalDate(date) != nil else { throw BadgerError("Invalid date") }
        return date
    }

    private func fetch(_ date: String, _ db: Database) throws -> Handover? {
        try Row.fetchOne(db, sql: "\(selectHandovers) WHERE Date = ?", arguments: [date]).map(Self.make)
    }

    private static func make(_ row: Row) -> Handover {
        Handover(
            date: row["Date"], body: row["Body"], dismissedAt: row["DismissedAt"], createdAt: row["CreatedAt"],
            updatedAt: row["UpdatedAt"])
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

private let selectHandovers = "SELECT Date, Body, DismissedAt, CreatedAt, UpdatedAt FROM handovers"
