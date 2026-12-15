import Foundation
import GRDB
import Testing

@testable import BadgerCore

struct DatabaseTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("badger-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func fileDatabaseUsesWALAndForeignKeysAndKeepsData() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nested/badger.db")
        let clock = FixedClock(instant("2026-11-09T10:00"))

        let first = try BadgerDatabase.open(at: url)
        #expect(try first.journalMode() == "wal")
        #expect(try first.writer.read { db in try Int.fetchOne(db, sql: "PRAGMA foreign_keys") } == 1)
        try TaskRepository(database: first, clock: clock).create(TaskInput(title: "Persisted"))

        let reopened = try BadgerDatabase.open(at: url)
        #expect(try TaskRepository(database: reopened, clock: clock).list().map(\.title) == ["Persisted"])
    }

    @Test func unwritableLocationThrowsATypedErrorInsteadOfFallingBack() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let blocker = directory.appendingPathComponent("not-a-directory")
        try Data("x".utf8).write(to: blocker)
        #expect {
            _ = try BadgerDatabase.open(at: blocker.appendingPathComponent("badger.db"))
        } throws: { error in
            if case .cannotCreateDirectory = error as? StoreError { return true }
            return false
        }
    }

    @Test func corruptFileThrowsAndIsLeftAsIs() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("badger.db")
        let garbage = Data(repeating: 0x42, count: 4096)
        try garbage.write(to: url)
        #expect(throws: StoreError.self) { _ = try BadgerDatabase.open(at: url) }
        #expect(try Data(contentsOf: url) == garbage)
    }

    @Test func schemaChecksRejectInvalidRows() throws {
        let env = try Env()
        #expect(throws: DatabaseError.self) {
            try env.execute("INSERT INTO tasks (Title, DueTime, CreatedAt, UpdatedAt) VALUES ('x', '09:00', '', '')")
        }
        #expect(throws: DatabaseError.self) {
            try env.execute("INSERT INTO tasks (Title, Repeat, CreatedAt, UpdatedAt) VALUES ('x', 'daily', '', '')")
        }
        try env.execute("INSERT INTO tasks (Title, CreatedAt, UpdatedAt) VALUES ('x', '', '')")
        #expect(throws: DatabaseError.self) {
            try env.execute(
                "INSERT INTO task_reminders (TaskId, OffsetMinutes, At, CreatedAt) VALUES (1, 5, '2026-11-09T10:00', '')"
            )
        }
        #expect(throws: DatabaseError.self) {
            try env.execute("INSERT INTO task_reminders (TaskId, OffsetMinutes, CreatedAt) VALUES (99, 5, '')")
        }
    }

    @Test func localInsertStampsSyncIdAndQueuesIt() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "Write report"), reminders: [])
        #expect(
            task.syncId.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}/) != nil)
        let utc: String? = try env.scalar("SELECT UpdatedAtUtc FROM tasks")
        #expect(utc?.hasSuffix("Z") == true)
        #expect(try env.outbox() == ["BadgerTask:\(task.syncId)"])
    }

    @Test func localUpdateBumpsRevAndStampsUtcButNoOpUpdateDoesNot() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "A"))
        try env.execute("UPDATE tasks SET UpdatedAtUtc = '2000-01-01T00:00:00.000Z'")
        try env.execute("UPDATE tasks SET Title = Title")
        #expect(try env.scalar("SELECT Rev FROM sync_outbox") == 1)
        try env.tasks.update(id: task.id, TaskInput(title: "B"))
        #expect(try env.scalar("SELECT Rev FROM sync_outbox") == 2)
        let utc: String? = try env.scalar("SELECT UpdatedAtUtc FROM tasks")
        #expect(utc != "2000-01-01T00:00:00.000Z")
    }

    @Test func deletingATaskTombstonesItAndItsCascadedReminders() throws {
        let env = try Env()
        let task = try env.tasks.create(
            TaskInput(title: "A", dueDate: "2026-11-10"), reminders: [.offset(0), .offset(60)])
        try env.tasks.delete(id: task.id)
        let expected = (["BadgerTask:\(task.syncId)"] + task.reminders.map { "BadgerTaskReminder:\($0.syncId)" })
            .sorted()
        #expect(try env.tombstones() == expected)
        #expect(try env.outbox().isEmpty)
        #expect(try env.scalar("SELECT COUNT(*) FROM task_reminders") == 0)
    }

    @Test func handoverDeleteThenRecreateClearsTheTombstoneAtomically() throws {
        let env = try Env()
        try env.handovers.save(date: "2026-11-09", body: "Ship it")
        try env.handovers.save(date: "2026-11-09", body: "   ")
        #expect(try env.tombstones() == ["BadgerHandover:2026-11-09"])
        #expect(try env.outbox().isEmpty)
        try env.handovers.save(date: "2026-11-09", body: "Ship it again")
        #expect(try env.tombstones().isEmpty)
        #expect(try env.outbox() == ["BadgerHandover:2026-11-09"])
    }

    @Test func noteSyncIdIsPreservedAcrossLocalEdits() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "Linked"))
        try env.execute("UPDATE tasks SET NoteSyncId = 'note-123'")
        try env.tasks.update(id: task.id, TaskInput(title: "Linked, edited", dueDate: "2026-11-12"))
        try env.tasks.addReminder(taskId: task.id, .offset(15))
        _ = try env.tasks.complete(id: task.id)
        #expect(try env.tasks.task(id: task.id).noteSyncId == "note-123")
    }

    @Test func untouchedSettingsAreNeverQueuedButAChangeIs() throws {
        let env = try Env()
        try env.settings.setCloudSyncEnabled(true)
        #expect(try env.outbox().isEmpty)
        #expect(try env.scalar("SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc'") as String? == nil)
        try env.settings.setTheme(.dark)
        #expect(try env.outbox() == ["BadgerSettings:singleton"])
        #expect(try env.scalar("SELECT Value FROM sync_meta WHERE Key = 'settings_updated_at_utc'") as String? != nil)
    }

    @Test func applyingRemoteFlagSilencesTheTriggers() throws {
        let env = try Env()
        try env.execute("INSERT INTO sync_meta (Key, Value) VALUES ('applying_remote', '1')")
        try env.execute(
            "INSERT INTO tasks (Title, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc) VALUES ('x', '', '', 's1', 'u')")
        try env.execute("DELETE FROM tasks")
        #expect(try env.outbox().isEmpty)
        #expect(try env.tombstones().isEmpty)
    }
}
