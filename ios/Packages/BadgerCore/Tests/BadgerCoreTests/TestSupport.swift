import Foundation
import GRDB
import Testing

@testable import BadgerCore

/// A local wall-clock time (`2026-11-09T10:00`); fails the test when it doesn't parse.
func local(_ string: String, sourceLocation: SourceLocation = #_sourceLocation) -> LocalDateTime {
    guard let time = LocalDateTime(string) else {
        Issue.record("Bad test time \(string)", sourceLocation: sourceLocation)
        return LocalDateTime(date: LocalDate(daysSinceEpoch: 0))
    }
    return time
}

/// The instant a local wall-clock time means in the test time zone (Pacific/Auckland).
func instant(_ string: String, sourceLocation: SourceLocation = #_sourceLocation) -> Date {
    guard let date = local(string, sourceLocation: sourceLocation).instant() else {
        Issue.record("\(string) doesn't exist locally", sourceLocation: sourceLocation)
        return Date(timeIntervalSince1970: 0)
    }
    return date
}

/// An in-memory database with repositories on a fixed clock.
struct Env {
    let database: BadgerDatabase
    let clock: FixedClock
    let holdback: CompletionHoldback
    let tasks: TaskRepository
    let handovers: HandoverRepository
    let settings: SettingsRepository

    init(now: String = "2026-11-09T10:00") throws {
        database = try BadgerDatabase.inMemory()
        clock = FixedClock(instant(now))
        holdback = CompletionHoldback(clock: clock)
        tasks = TaskRepository(database: database, clock: clock, holdback: holdback)
        handovers = HandoverRepository(database: database, clock: clock)
        settings = SettingsRepository(database: database)
    }

    var notes: NoteRepository { NoteRepository(database: database, clock: clock) }
    var folders: FolderRepository { FolderRepository(database: database) }
    var scratchpad: ScratchpadRepository { ScratchpadRepository(database: database, clock: clock) }

    func setNow(_ string: String) {
        clock.set(instant(string))
    }

    func scalar<T: DatabaseValueConvertible>(_ sql: String, _ arguments: StatementArguments = []) throws -> T? {
        try database.writer.read { db in try T.fetchOne(db, sql: sql, arguments: arguments) }
    }

    func execute(_ sql: String, _ arguments: StatementArguments = []) throws {
        try database.writer.write { db in try db.execute(sql: sql, arguments: arguments) }
    }

    func outbox() throws -> [String] {
        try database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT RecordType || ':' || SyncId FROM sync_outbox ORDER BY 1")
        }
    }

    func tombstones() throws -> [String] {
        try database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT RecordType || ':' || SyncId FROM sync_tombstones ORDER BY 1")
        }
    }

    func clearSyncQueues() throws {
        try execute("DELETE FROM sync_outbox; DELETE FROM sync_tombstones")
    }
}

/// Throws `BadgerError` with exactly `message`.
func expectError(
    _ message: String, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void
) {
    do {
        try body()
        Issue.record("Expected error “\(message)”", sourceLocation: sourceLocation)
    } catch let error as BadgerError {
        #expect(error.message == message, sourceLocation: sourceLocation)
    } catch {
        Issue.record("Unexpected error \(error)", sourceLocation: sourceLocation)
    }
}
