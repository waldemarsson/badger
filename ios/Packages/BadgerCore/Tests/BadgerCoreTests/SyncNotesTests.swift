import BadgerCloudKit
import Foundation
import GRDB
import Testing

@testable import BadgerCore

/// A folder as the Mac app sends it.
func macFolder(_ name: String, _ title: String, parent: String? = nil, utc: String, position: Int64 = 0)
    -> SyncRecord
{
    var fields: [String: FieldValue] = [
        "name": .string(title), "position": .int(position), "updatedAtUtc": .string(utc),
    ]
    if let parent { fields["parentSyncId"] = .string(parent) }
    return SyncRecord(type: .folder, name: name, fields: fields)
}

/// A note as the Mac app sends it.
func macNote(
    _ name: String, title: String, body: String = "", folder: String? = nil, kind: String = "markdown",
    utc: String
) -> SyncRecord {
    var fields: [String: FieldValue] = [
        "title": .string(title), "body": .string(body), "pinned": .int(0), "position": .int(0),
        "kind": .string(kind), "createdAt": .string("2026-11-01T09:00:00.000"),
        "updatedAt": .string("2026-11-01T09:00:00.000"), "updatedAtUtc": .string(utc),
    ]
    if let folder { fields["folderSyncId"] = .string(folder) }
    return SyncRecord(type: .note, name: name, fields: fields)
}

func macScratchpad(_ body: String, utc: String) -> SyncRecord {
    SyncRecord(
        type: .scratchpad, name: BadgerCloudKit.singletonName,
        fields: [
            "body": .string(body), "kind": .string("markdown"), "updatedAt": .string("2026-11-01T09:00:00.000"),
            "updatedAtUtc": .string(utc),
        ])
}

struct SyncNotesTests {
    static let old = "2026-11-01T00:00:00.000Z"
    static let newer = "2026-11-05T00:00:00.000Z"

    @Test func localFoldersNotesAndScratchpadRoundTrip() async throws {
        let h = try SyncHarness()
        let folder = try h.env.folders.create(name: "Clients")
        let note = try h.env.notes.createTitled("Plan", folderId: folder.id, body: "Body #tag")
        try h.env.notes.setPinned(id: note.id, true)
        try h.env.scratchpad.setBody("scratch")
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.sent == 3)
        let remoteNote = try #require(await h.remote(.note, note.syncId))
        #expect(remoteNote.string("title") == "Plan")
        #expect(remoteNote.string("folderSyncId") == folder.syncId)
        #expect(remoteNote.int("pinned") == 1)
        #expect(remoteNote.string("kind") == "markdown")
        #expect(await h.remote(.folder, folder.syncId)?.string("name") == "Clients")
        #expect(await h.remote(.scratchpad, "singleton")?.string("body") == "scratch")
        #expect(try h.env.outbox().isEmpty)

        // Another device edits the note and the pad: applied, re-indexed, flagged.
        var edited = remoteNote
        edited.fields["body"] = .string("Now about #migration")
        edited.fields["updatedAtUtc"] = .string("2099-01-01T00:00:00.000Z")
        await h.server.put(edited)
        await h.server.put(macScratchpad("from the Mac", utc: "2099-01-01T00:00:00.000Z"))
        let pulled = try await h.sync.syncOnce()
        #expect(pulled.notes && pulled.scratchpad && !pulled.folders)
        #expect(try h.env.notes.note(id: note.id).body == "Now about #migration")
        #expect(try h.env.notes.search("#migration").map(\.id) == [note.id])
        #expect(try h.env.notes.tagSuggestions() == ["migration"])
        #expect(try h.env.scratchpad.get().body == "from the Mac")
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func notesWaitForTheirFolderAndFoldersForTheirParent() async throws {
        let h = try SyncHarness()
        let now = h.env.clock.now()
        let outcome = try await h.env.database.writer.write { db in
            var outcome = SyncOutcome()
            try SyncCoordinator.setMeta(SyncMeta.applyingRemote, "1", db)
            let note = macNote("n1", title: "Inside", folder: "child", utc: Self.old)
            #expect(try SyncCoordinator.applyOne(note, db, &outcome, now: now) == .staged)
            let child = macFolder("child", "Child", parent: "parent", utc: Self.old)
            #expect(try SyncCoordinator.applyOne(child, db, &outcome, now: now) == .staged)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_pending_inbound") == 2)
            #expect(
                try SyncCoordinator.applyOne(macFolder("parent", "Parent", utc: Self.old), db, &outcome, now: now)
                    == .yes)
            try SyncCoordinator.retryPending(db, &outcome, now: now)
            try SyncCoordinator.deleteMeta(SyncMeta.applyingRemote, db)
            return outcome
        }
        #expect(try h.pending() == 0)
        let folders = try h.env.folders.list()
        let child = try #require(folders.first { $0.syncId == "child" })
        #expect(child.parentId == folders.first { $0.syncId == "parent" }?.id)
        #expect(try h.env.notes.note(syncId: "n1")?.folderId == child.id)
        #expect(outcome.folders && outcome.notes && outcome.applied == 3)
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func noteArrivingBeforeItsFolderInAnEarlierBatchIsAppliedLater() async throws {
        let h = try SyncHarness(batchSize: 1)
        await h.server.put(macNote("n1", title: "Inside", folder: "f1", utc: Self.old))
        await h.server.put(macFolder("f1", "Work", utc: Self.old))
        try await h.sync.syncOnce()
        #expect(try h.pending() == 0)
        #expect(try h.env.notes.note(syncId: "n1")?.folderId == h.env.folders.list().first?.id)
    }

    @Test func offlineDuplicateTitleRenamesTheOlderLocalNote() async throws {
        let h = try SyncHarness()
        let local = try h.env.notes.createTitled("Plan")
        try h.env.execute("UPDATE notes SET UpdatedAtUtc = ?", [Self.old])
        try await h.sync.syncOnce()
        await h.server.put(macNote("mac", title: "plan", body: "Mac's", utc: Self.newer))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.notes)
        #expect(try h.env.notes.note(id: local.id).title == "Plan (2)")
        #expect(try h.env.notes.note(syncId: "mac")?.title == "plan")
        #expect(await h.remote(.note, local.syncId)?.string("title") == "Plan (2)")
        #expect(try h.env.notes.search("Plan (2)").map(\.id) == [local.id])
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func offlineDuplicateTitleRenamesTheOlderIncomingNoteAndSendsItBack() async throws {
        let h = try SyncHarness()
        let base = String(repeating: "Å", count: 200)
        let local = try h.env.notes.createTitled(base)
        try h.env.execute("UPDATE notes SET UpdatedAtUtc = ?", [Self.newer])
        try await h.sync.syncOnce()
        await h.server.put(macNote("mac", title: base.lowercased(), utc: Self.old))
        try await h.sync.syncOnce()
        #expect(try h.env.notes.note(id: local.id).title == base)
        let renamed = try #require(try h.env.notes.note(syncId: "mac")?.title)
        #expect(renamed.unicodeScalars.count == 200)
        #expect(renamed == String(repeating: "å", count: 196) + " (2)")
        #expect(await h.remote(.note, "mac")?.string("title") == renamed)
        let stamp = try #require(await h.remote(.note, "mac")?.string("updatedAtUtc"))
        #expect(SyncCoordinator.isNewer(stamp, than: Self.old))
    }

    @Test func offlineDuplicateSiblingFolderNamesGetSuffixed() async throws {
        let h = try SyncHarness()
        let local = try h.env.folders.create(name: "Work")
        try h.env.execute("UPDATE folders SET UpdatedAtUtc = ?", [Self.old])
        try await h.sync.syncOnce()
        await h.server.put(macFolder("mac", "work", utc: Self.newer))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.folders)
        let folders = try h.env.folders.list()
        #expect(folders.first { $0.id == local.id }?.name == "Work 2")
        #expect(folders.first { $0.syncId == "mac" }?.name == "work")
        #expect(await h.remote(.folder, local.syncId)?.string("name") == "Work 2")
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func offlineFolderCycleMovesTheOlderFolderToTheRoot() async throws {
        let h = try SyncHarness()
        let a = try h.env.folders.create(name: "A")
        let b = try h.env.folders.create(name: "B", parentId: a.id)
        try h.env.execute("UPDATE folders SET UpdatedAtUtc = ? WHERE id = ?", [Self.old, a.id])
        try h.env.execute("UPDATE folders SET UpdatedAtUtc = ? WHERE id = ?", ["2026-11-02T00:00:00.000Z", b.id])
        try await h.sync.syncOnce()
        // Another device moved A under B: A → B → A.
        await h.server.put(macFolder(a.syncId, "A", parent: b.syncId, utc: Self.newer))
        try await h.sync.syncOnce()
        let folders = try h.env.folders.list()
        let afterB = try #require(folders.first { $0.id == b.id })
        let afterA = try #require(folders.first { $0.id == a.id })
        #expect(afterB.parentId == nil)
        #expect(afterA.parentId == b.id)
        #expect(await h.remote(.folder, b.syncId)?.string("parentSyncId") == nil)
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func largeBodiesRoundTripThroughACKAsset() throws {
        let env = try Env()
        let body = "# Big\n" + String(repeating: "Lorem ipsum dolor sit amet åäö 🚀\n", count: 20_000)
        #expect(body.utf8.count > BadgerCloudKit.assetThresholdBytes)
        let note = try env.notes.createTitled("Big", body: body)
        try env.scratchpad.setBody(body)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("badger-assets-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let codec = RecordCodec(zoneName: BadgerCloudKit.debugZoneName, assetDirectory: directory)
        for ref in [RecordRef(type: .note, name: note.syncId), RecordRef(type: .scratchpad, name: "singleton")] {
            let record = try #require(try env.database.writer.read { db in try SyncRecords.load(ref, db) })
            let encoded = try codec.encode(record)
            #expect(encoded["body"] as? String == "")
            #expect(encoded["bodyAsset"] != nil)
            let decoded = try codec.decode(encoded)
            #expect(decoded == record)
        }
        // Applied on another device, the body is whole and indexed.
        let other = try Env()
        let record = try #require(
            try env.database.writer.read { db in try SyncRecords.load(RecordRef(type: .note, name: note.syncId), db) })
        let decoded = try codec.decode(try codec.encode(record))
        try other.database.writer.write { db in
            var outcome = SyncOutcome()
            try SyncCoordinator.setMeta(SyncMeta.applyingRemote, "1", db)
            #expect(try SyncCoordinator.applyOne(decoded, db, &outcome, now: Date()) == .yes)
            try SyncCoordinator.deleteMeta(SyncMeta.applyingRemote, db)
        }
        #expect(try other.notes.note(syncId: note.syncId)?.body == body)
        #expect(try other.notes.search("ipsum").count == 1)
    }

    @Test func untouchedScratchpadIsNeverSentEvenAfterAZoneReset() async throws {
        let h = try SyncHarness()
        try h.env.tasks.create(TaskInput(title: "Task"))
        try await h.sync.syncOnce()
        #expect(await h.remote(.scratchpad, "singleton") == nil)
        await h.transport.resetZoneOnNextFetch()
        try await h.sync.syncOnce()
        #expect(await h.remote(.scratchpad, "singleton") == nil)
        try h.env.scratchpad.setBody("now written")
        await h.transport.resetZoneOnNextFetch()
        try await h.sync.syncOnce()
        #expect(await h.remote(.scratchpad, "singleton")?.string("body") == "now written")
    }

    @Test func remoteNoteDeleteUnlinksTasksQuietly() async throws {
        let h = try SyncHarness()
        await h.server.put(macNote("n1", title: "Spec", body: "#tag", utc: Self.old))
        await h.server.put(macTask("t1", title: "Linked", utc: Self.old, noteSyncId: "n1"))
        try await h.sync.syncOnce()
        #expect(try h.env.notes.noteTitle(forSyncId: "n1") == "Spec")
        await h.server.remove(RecordRef(type: .note, name: "n1"))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.notes)
        #expect(try h.env.notes.note(syncId: "n1") == nil)
        #expect(try h.env.tasks.list().first?.noteSyncId == nil)
        #expect(try h.env.scalar("SELECT COUNT(*) FROM notes_fts") == 0)
        #expect(try h.env.scalar("SELECT COUNT(*) FROM note_refs") == 0)
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func localNoteDeleteSendsTheTombstoneAndTheUnlinkedTask() async throws {
        let h = try SyncHarness()
        await h.server.put(macNote("n1", title: "Spec", utc: Self.old))
        await h.server.put(macTask("t1", title: "Linked", utc: Self.old, noteSyncId: "n1"))
        try await h.sync.syncOnce()
        let note = try #require(try h.env.notes.note(syncId: "n1"))
        try h.env.notes.delete(id: note.id)
        try await h.sync.syncOnce()
        #expect(await h.remote(.note, "n1") == nil)
        let task = try #require(await h.remote(.task, "t1"))
        #expect(task.string("noteSyncId") == nil)
        #expect(try h.env.outbox().isEmpty && h.env.tombstones().isEmpty)
    }

    @Test func remoteFolderDeleteMovesItsNotesToTheRootQuietly() async throws {
        let h = try SyncHarness()
        await h.server.put(macFolder("f1", "Work", utc: Self.old))
        await h.server.put(macNote("n1", title: "Inside", folder: "f1", utc: Self.old))
        try await h.sync.syncOnce()
        await h.server.remove(RecordRef(type: .folder, name: "f1"))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.folders)
        #expect(try h.env.folders.list().isEmpty)
        #expect(try h.env.notes.note(syncId: "n1")?.folderId == nil)
        #expect(try h.env.outbox().isEmpty)
    }

    /// AC2: a device upgrading from Stage 2 had synced past the Mac's notes, folders and
    /// scratchpad (ignoring them). The `v2` migration forgets the change token, so the next sync
    /// fetches them all, and a task's note link resolves.
    @Test func stage2UpgradeFetchesNotesStage2Ignored() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("badger-upgrade-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("badger.db")

        let server = FakeCloudKitServer()
        await server.put(macFolder("f1", "Clients", utc: Self.old))
        await server.put(macNote("note-1", title: "Checkout redesign", body: "#acme", folder: "f1", utc: Self.old))
        await server.put(macScratchpad("Mac pad", utc: Self.old))
        await server.put(
            macTask("task-1", title: "Review pull request", utc: "2026-11-01T00:00:00.000Z", noteSyncId: "note-1"))
        try DatabaseTests.makeStage2Store(at: url)
        // Stage 2 had fetched the whole log (cursor 4) and ignored the Stage 3 records.
        let token = try JSONEncoder().encode(["cursor": 4]).base64EncodedString()
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: "UPDATE sync_meta SET Value = ? WHERE Key = 'ck_state'", arguments: [token])
        }
        try queue.close()

        let database = try BadgerDatabase.open(at: url)
        let clock = FixedClock(instant("2026-11-09T10:00"))
        let transport = FakeCloudKitTransport(server: server)
        let sync = SyncCoordinator(
            database: database, transport: transport, holdback: CompletionHoldback(clock: clock), clock: clock)
        let outcome = try await sync.syncOnce()

        let notes = NoteRepository(database: database, clock: clock)
        #expect(outcome.folders && outcome.notes && outcome.scratchpad)
        #expect(try notes.noteTitle(forSyncId: "note-1") == "Checkout redesign")
        #expect(try notes.search("#acme").first?.folderPath == ["Clients"])
        #expect(try ScratchpadRepository(database: database, clock: clock).get().body == "Mac pad")
        let tasks = try TaskRepository(database: database, clock: clock).list()
        #expect(tasks.map(\.title).contains("Review pull request"))
        #expect(tasks.first { $0.syncId == "task-1" }?.reminders.count == 1)
        #expect(try HandoverRepository(database: database, clock: clock).handover(on: "2026-11-06")?.body == "Done")
        // Untouched settings stayed unsent; the scratchpad from the Mac isn't echoed back.
        #expect(await server.allRecords.contains { $0.type == .settings } == false)
        #expect(await server.allRecords.first { $0.type == .scratchpad }?.string("body") == "Mac pad")
    }
}
