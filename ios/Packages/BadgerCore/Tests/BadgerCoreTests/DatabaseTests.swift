import BadgerCloudKit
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

    // MARK: Stage 3 (v2)

    /// A Stage 2 (`v1`) store at `url` that has synced: a linked task with a reminder, a handover,
    /// settings and a persisted change token.
    static func makeStage2Store(at url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        try BadgerDatabase.migrator.migrate(queue, upTo: "v1")
        try queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO tasks (Title, NoteSyncId, DueDate, CreatedAt, UpdatedAt, SyncId, UpdatedAtUtc)
                    VALUES ('Review pull request', 'note-1', '2026-11-09', 'c', 'u', 'task-1', '2026-11-01T00:00:00.000Z');
                    INSERT INTO task_reminders (TaskId, OffsetMinutes, CreatedAt, SyncId, UpdatedAtUtc)
                    VALUES (1, 15, 'c', 'rem-1', '2026-11-01T00:00:00.000Z');
                    INSERT INTO handovers (Date, Body, CreatedAt, UpdatedAt) VALUES ('2026-11-06', 'Done', 'c', 'u');
                    INSERT INTO app_settings (Key, Value) VALUES ('theme', 'dark'), ('cloud_sync_enabled', 'true');
                    DELETE FROM sync_outbox;
                    INSERT INTO sync_meta (Key, Value) VALUES ('ck_state', 'token'), ('initial_sync_done', '1'),
                        ('last_sync_at_utc', '2026-11-08T00:00:00.000Z');
                    """)
        }
    }

    @Test func v2UpgradeAddsNotesTablesClearsTheChangeTokenAndKeepsStage2Data() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("badger.db")
        try Self.makeStage2Store(at: url)

        let database = try BadgerDatabase.open(at: url)
        try database.writer.read { db in
            for table in ["folders", "notes", "scratchpad", "notes_fts", "note_refs"] {
                #expect(try db.tableExists(table), "\(table)")
            }
            let triggers = try String.fetchAll(
                db,
                sql: """
                    SELECT name FROM sqlite_master WHERE type = 'trigger' AND name GLOB '[fns]*_sync_*' ORDER BY 1
                    """)
            #expect(
                triggers == [
                    "folders_sync_delete", "folders_sync_insert", "folders_sync_update", "notes_sync_delete",
                    "notes_sync_insert", "notes_sync_update",
                ])
            #expect(try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = 'ck_state'") == nil)
            #expect(try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = 'initial_sync_done'") == "1")
            #expect(try String.fetchOne(db, sql: "SELECT NoteSyncId FROM tasks WHERE SyncId = 'task-1'") == "note-1")
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM task_reminders") == 1)
            #expect(try String.fetchOne(db, sql: "SELECT Body FROM handovers") == "Done")
            #expect(try String.fetchOne(db, sql: "SELECT Value FROM app_settings WHERE Key = 'theme'") == "dark")
            // Nothing untouched (settings, an unwritten scratchpad) was queued by the upgrade.
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox") == 0)
        }
        // Reopening doesn't run v2 again.
        try database.writer.write { db in try db.execute(sql: "INSERT INTO sync_meta VALUES ('ck_state', 'new')") }
        let reopened = try BadgerDatabase.open(at: url)
        let token = try reopened.writer.read { db in
            try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = 'ck_state'")
        }
        #expect(token == "new")
    }

    @Test func stage3TriggersStampQueueAndTombstoneFoldersAndNotesOnly() throws {
        let env = try Env()
        try env.execute("INSERT INTO folders (Name) VALUES ('Clients')")
        try env.execute(
            "INSERT INTO notes (FolderId, Title, CreatedAt, UpdatedAt) VALUES (1, 'A', 'c', 'u')")
        try env.execute("INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 'x', 'u')")
        let folder: String = try #require(try env.scalar("SELECT SyncId FROM folders"))
        let note: String = try #require(try env.scalar("SELECT SyncId FROM notes"))
        #expect(try env.outbox() == ["BadgerFolder:\(folder)", "BadgerNote:\(note)"])
        try env.clearSyncQueues()
        // Deleting the folder sets the note's FolderId to NULL: an edit that queues it.
        try env.execute("DELETE FROM folders")
        try env.execute("DELETE FROM scratchpad")
        #expect(try env.tombstones() == ["BadgerFolder:\(folder)"])
        #expect(try env.outbox() == ["BadgerNote:\(note)"])
        #expect(throws: DatabaseError.self) {
            try env.execute("INSERT INTO notes (Title, CreatedAt, UpdatedAt) VALUES ('a', 'c', 'u')")
        }
        #expect(throws: DatabaseError.self) {
            try env.execute("INSERT INTO notes (Title, Kind, CreatedAt, UpdatedAt) VALUES ('b', 'xml', 'c', 'u')")
        }
    }

    @Test func v3UpgradeDropsScratchpadSyncArtifactsPreservesDataAndSyncsSettingsCleanly() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("badger.db")

        // Create a v2 database before v3 runs, with legacy scratchpad triggers and a stuck outbox row.
        let queue = try DatabaseQueue(path: url.path)
        try BadgerDatabase.migrator.migrate(queue, upTo: "v2")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO scratchpad (id, Body, UpdatedAt) VALUES (1, 'keep me', '2026-11-01T09:00:00.000');
                    INSERT INTO sync_tombstones (RecordType, SyncId, DeletedAtUtc)
                        VALUES ('BadgerScratchpad', 'singleton', '2026-11-01T00:00:00.000Z');
                    INSERT INTO sync_pending_inbound (RecordType, SyncId, PayloadJson, UpdatedAtUtc)
                        VALUES ('BadgerScratchpad', 'singleton', '{}', '2026-11-01T00:00:00.000Z');
                    INSERT INTO sync_meta (Key, Value)
                        VALUES ('ck_state', 'keep-token'),
                               ('last_error', 'A change couldn''t sync: BadgerScratchpad singleton: type mismatch');
                    INSERT INTO app_settings (Key, Value) VALUES ('theme', 'dark');
                    """)
        }
        try queue.close()

        let database = try BadgerDatabase.open(at: url)
        try await database.writer.read { db in
            let padTriggers = try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'scratchpad_sync_%'")
            #expect(padTriggers.isEmpty)
            for table in ["sync_outbox", "sync_tombstones", "sync_pending_inbound"] {
                let count = try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM \(table) WHERE RecordType = 'BadgerScratchpad'")
                #expect(count == 0, "\(table)")
            }
            #expect(try String.fetchOne(db, sql: "SELECT Body FROM scratchpad WHERE id = 1") == "keep me")
            #expect(try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = 'ck_state'") == "keep-token")
            let settingsQueued = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM sync_outbox WHERE RecordType = 'BadgerSettings' AND SyncId = 'singleton'")
            #expect(settingsQueued == 1)
        }

        // Sync now completes cleanly, clears last_error, and uploads BadgerSettings.
        try await database.writer.write { db in
            try db.execute(sql: "DELETE FROM sync_meta WHERE Key = 'ck_state'")
        }
        let server = FakeCloudKitServer()
        let clock = FixedClock(instant("2026-11-09T10:00"))
        let transport = FakeCloudKitTransport(server: server)
        let sync = SyncCoordinator(
            database: database, transport: transport, holdback: CompletionHoldback(clock: clock), clock: clock)
        let outcome = try await sync.syncOnce()
        #expect(outcome.problems.isEmpty)
        let records = await server.allRecords
        #expect(records.count == 1)
        #expect(records.first?.type == .settings)
        #expect(records.first?.string("theme") == "dark")
        let lastError = try await database.writer.read { db in
            try String.fetchOne(db, sql: "SELECT Value FROM sync_meta WHERE Key = 'last_error'")
        }
        #expect(lastError == nil)
    }
}
