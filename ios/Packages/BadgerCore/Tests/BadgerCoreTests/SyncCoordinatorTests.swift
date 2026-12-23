import BadgerCloudKit
import Foundation
import Testing

@testable import BadgerCore

/// A `FakeCloudKitTransport` that can make another device write between this one's fetch and
/// send (a `serverRecordChanged` conflict), or report a zone reset.
actor ScriptedTransport: CloudKitTransport {
    let inner: FakeCloudKitTransport
    private var beforeFirstSend: (@Sendable () async -> Void)?
    private var resetOnNextFetch = false
    private var nextFailure: TransportError?
    private(set) var sendRequests: [SyncRequest] = []

    init(inner: FakeCloudKitTransport) {
        self.inner = inner
    }

    func setBeforeFirstSend(_ action: @escaping @Sendable () async -> Void) {
        beforeFirstSend = action
    }

    func resetZoneOnNextFetch() {
        resetOnNextFetch = true
    }

    func failNext(_ error: TransportError) {
        nextFailure = error
    }

    func accountStatus() async -> AccountStatus { await inner.accountStatus() }

    func ensureSubscription() async throws { try await inner.ensureSubscription() }

    func sync(_ request: SyncRequest) async throws -> SyncResponse {
        if let error = nextFailure {
            nextFailure = nil
            throw error
        }
        if !request.saves.isEmpty || !request.deletes.isEmpty {
            sendRequests.append(request)
            if let action = beforeFirstSend {
                beforeFirstSend = nil
                await action()
            }
        } else if resetOnNextFetch {
            resetOnNextFetch = false
            var response = SyncResponse(stateSerialization: nil)
            response.zoneReset = true
            return response
        }
        return try await inner.sync(request)
    }
}

struct SyncHarness {
    let env: Env
    let server: FakeCloudKitServer
    let fake: FakeCloudKitTransport
    let transport: ScriptedTransport
    let sync: SyncCoordinator

    init(now: String = "2026-11-09T10:00", batchSize: Int = 400) throws {
        env = try Env(now: now)
        server = FakeCloudKitServer()
        fake = FakeCloudKitTransport(server: server, batchSize: batchSize)
        transport = ScriptedTransport(inner: fake)
        sync = SyncCoordinator(database: env.database, transport: transport, holdback: env.holdback, clock: env.clock)
    }

    func remote(_ type: RecordType, _ name: String) async -> SyncRecord? {
        await server.allRecords.first { $0.type == type && $0.name == name }
    }

    func pending() throws -> Int { try env.scalar("SELECT COUNT(*) FROM sync_pending_inbound") ?? -1 }
}

/// A task as the Mac app sends it.
func macTask(
    _ name: String, title: String, utc: String, done: Int64 = 0, dueDate: String? = nil,
    noteSyncId: String? = nil
) -> SyncRecord {
    var fields: [String: FieldValue] = [
        "title": .string(title), "done": .int(done), "repeatRule": .string("none"), "weekdays": .string(""),
        "createdAt": .string("2026-11-01T09:00:00.000"), "updatedAt": .string("2026-11-01T09:00:00.000"),
        "updatedAtUtc": .string(utc),
    ]
    if let dueDate { fields["dueDate"] = .string(dueDate) }
    if let noteSyncId { fields["noteSyncId"] = .string(noteSyncId) }
    return SyncRecord(type: .task, name: name, fields: fields)
}

func handover(_ date: String) -> SyncRecord {
    SyncRecord(
        type: .handover, name: date,
        fields: [
            "date": .string(date), "body": .string("From the Mac"), "createdAt": .string("\(date)T17:00:00.000"),
            "updatedAt": .string("\(date)T17:00:00.000"), "updatedAtUtc": .string("2026-11-01T00:00:00.000Z"),
        ])
}

func macReminder(_ name: String, task: String, utc: String, offset: Int64 = 0) -> SyncRecord {
    SyncRecord(
        type: .taskReminder, name: name,
        fields: [
            "taskSyncId": .string(task), "offsetMinutes": .int(offset), "state": .string("pending"),
            "createdAt": .string("2026-11-01T09:00:00.000"), "updatedAtUtc": .string(utc),
        ])
}

struct SyncCoordinatorTests {
    @Test func firstSyncPushesLocalTasksAndRemindersAndClearsTheOutbox() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(TaskInput(title: "Ship", dueDate: "2026-11-10"), reminders: [.offset(0)])
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.sent == 2)
        #expect(await h.remote(.task, task.syncId)?.string("title") == "Ship")
        #expect(await h.remote(.taskReminder, task.reminders[0].syncId)?.string("taskSyncId") == task.syncId)
        #expect(try h.env.outbox().isEmpty)
        #expect(try h.env.settings.syncStatus().lastSyncAt == "2026-11-08T21:00:00.000Z")
    }

    @Test func lastWriteWinsOnUpdatedAtUtc() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(TaskInput(title: "Local"))
        try await h.sync.syncOnce()

        await h.server.put(macTask(task.syncId, title: "Newer on Mac", utc: "2099-01-01T00:00:00.000Z"))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.tasks && outcome.applied == 1)
        #expect(try h.env.tasks.task(id: task.id).title == "Newer on Mac")
        #expect(try h.env.outbox().isEmpty)

        await h.server.put(macTask(task.syncId, title: "Older on Mac", utc: "2000-01-01T00:00:00.000Z"))
        try await h.sync.syncOnce()
        #expect(try h.env.tasks.task(id: task.id).title == "Newer on Mac")
    }

    @Test func localEditBeatsAnOlderRemoteCopy() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(TaskInput(title: "Local"))
        try await h.sync.syncOnce()
        try h.env.tasks.update(id: task.id, TaskInput(title: "Edited here"))
        await h.server.put(macTask(task.syncId, title: "Old Mac edit", utc: "2000-01-01T00:00:00.000Z"))
        try await h.sync.syncOnce()
        #expect(try h.env.tasks.task(id: task.id).title == "Edited here")
        #expect(await h.remote(.task, task.syncId)?.string("title") == "Edited here")
    }

    // With one change per fetch batch, the other device's task edit (queued behind another
    // change) is not fetched before the save, so the save comes back as a conflict.
    @Test func serverRecordChangedConflictIsRebasedAndResent() async throws {
        let h = try SyncHarness(batchSize: 1)
        let task = try h.env.tasks.create(TaskInput(title: "v1"))
        try await h.sync.syncOnce()
        try h.env.tasks.update(id: task.id, TaskInput(title: "Edited here"))
        // Another device saves an older edit between this pass's fetch and send.
        let server = h.server
        let name = task.syncId
        await h.transport.setBeforeFirstSend {
            await server.put(handover("2026-11-06"))
            await server.put(macTask(name, title: "Stale Mac edit", utc: "2000-01-01T00:00:00.000Z"))
        }
        let outcome = try await h.sync.syncOnce()
        // Initial push, the send that lost the conflict, and the re-send.
        #expect(await h.transport.sendRequests.count == 3)
        #expect(outcome.sent == 2)
        #expect(await h.remote(.task, name)?.string("title") == "Edited here")
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func conflictWithANewerServerCopyTakesTheServerCopy() async throws {
        let h = try SyncHarness(batchSize: 1)
        let task = try h.env.tasks.create(TaskInput(title: "v1"))
        try await h.sync.syncOnce()
        try h.env.tasks.update(id: task.id, TaskInput(title: "Edited here"))
        let server = h.server
        let name = task.syncId
        await h.transport.setBeforeFirstSend {
            await server.put(handover("2026-11-06"))
            await server.put(macTask(name, title: "Newer Mac edit", utc: "2099-01-01T00:00:00.000Z"))
        }
        try await h.sync.syncOnce()
        // Initial push and the send that lost; nothing is re-sent.
        #expect(await h.transport.sendRequests.count == 2)
        #expect(try h.env.tasks.task(id: task.id).title == "Newer Mac edit")
        #expect(await h.remote(.task, name)?.string("title") == "Newer Mac edit")
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func oneOffCompletionIsHeldBackForTheUndoWindow() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-10"), reminders: [.offset(0)])
        try await h.sync.syncOnce()
        _ = try h.env.tasks.complete(id: task.id)
        try h.env.tasks.dismissReminder(id: task.reminders[0].id)
        h.env.clock.advance(by: 4.9)
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, task.syncId)?.int("done") == 0)
        #expect(await h.remote(.taskReminder, task.reminders[0].syncId)?.string("state") == "pending")
        h.env.clock.advance(by: 0.2)
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, task.syncId)?.int("done") == 1)
        #expect(await h.remote(.taskReminder, task.reminders[0].syncId)?.string("state") == "dismissed")
    }

    @Test func repeatingCompletionIsHeldBackAndAnUndoneOneNeverLeaks() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(
            TaskInput(title: "Daily", dueDate: "2026-11-09", dueTime: "11:00", repeatRule: "daily"),
            reminders: [.offset(0)])
        try await h.sync.syncOnce()
        let completion = try h.env.tasks.complete(id: task.id)
        #expect(completion.task.dueDate == "2026-11-10")
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, task.syncId)?.string("dueDate") == "2026-11-09")
        #expect(
            await h.remote(.taskReminder, task.reminders[0].syncId)?.string("firedFor") == "2026-11-09T11:00:00.000")

        // Undone inside the window: the Mac never sees the advance.
        try h.env.tasks.undoComplete(try #require(completion.undo))
        h.env.clock.advance(by: 6)
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, task.syncId)?.string("dueDate") == "2026-11-09")
        #expect(try h.env.outbox().isEmpty)

        _ = try h.env.tasks.complete(id: task.id)
        h.env.clock.advance(by: 6)
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, task.syncId)?.string("dueDate") == "2026-11-10")
        #expect(
            await h.remote(.taskReminder, task.reminders[0].syncId)?.string("firedFor") == "2026-11-10T11:00:00.000")
    }

    @Test func noteSyncIdIsKeptOpaquelyInboundAndOutbound() async throws {
        let h = try SyncHarness()
        await h.server.put(macTask("mac-task", title: "Linked", utc: "2026-11-01T00:00:00.000Z", noteSyncId: "note-1"))
        try await h.sync.syncOnce()
        let task = try #require(try h.env.tasks.task(syncId: "mac-task"))
        #expect(task.noteSyncId == "note-1")
        try h.env.tasks.update(id: task.id, TaskInput(title: "Linked, edited on iPhone"))
        try await h.sync.syncOnce()
        let pushed = await h.remote(.task, "mac-task")
        #expect(pushed?.string("title") == "Linked, edited on iPhone")
        #expect(pushed?.string("noteSyncId") == "note-1")
    }

    @Test func untouchedDefaultSettingsNeverClobberTheMacs() async throws {
        let h = try SyncHarness()
        try await h.sync.syncOnce()
        #expect(await h.remote(.settings, "singleton") == nil)

        await h.server.put(
            SyncRecord(
                type: .settings, name: "singleton",
                fields: [
                    "theme": .string("dark"), "dailyTarget": .double(7.5),
                    "updatedAtUtc": .string("2026-11-01T00:00:00.000Z"),
                ]))
        try await h.sync.syncOnce()
        #expect(try h.env.settings.theme() == .dark)
        #expect(try h.env.settings.dailyTarget() == 7.5)
        #expect(try h.env.outbox().isEmpty)

        try h.env.settings.setTheme(.light)
        try await h.sync.syncOnce()
        let pushed = await h.remote(.settings, "singleton")
        #expect(pushed?.string("theme") == "light")
        #expect(pushed?.double("dailyTarget") == 7.5)
    }

    @Test func reminderArrivingBeforeItsTaskIsStagedThenApplied() async throws {
        let h = try SyncHarness()
        await h.server.put(macReminder("r1", task: "t1", utc: "2026-11-01T00:00:00.000Z"))
        try await h.sync.syncOnce()
        #expect(try h.pending() == 1)
        #expect(try h.env.scalar("SELECT COUNT(*) FROM task_reminders") == 0)
        #expect(try h.env.settings.syncStatus().error == nil)

        await h.server.put(macTask("t1", title: "Parent", utc: "2026-11-01T00:00:00.000Z", dueDate: "2026-11-12"))
        try await h.sync.syncOnce()
        #expect(try h.pending() == 0)
        #expect(try h.env.tasks.task(syncId: "t1")?.reminders.map(\.syncId) == ["r1"])
        #expect(try h.env.outbox().isEmpty)
    }

    @Test func reminderBeforeTaskAcrossBatchesInOnePass() async throws {
        let h = try SyncHarness(batchSize: 1)
        await h.server.put(macReminder("r1", task: "t1", utc: "2026-11-01T00:00:00.000Z"))
        await h.server.put(macTask("t1", title: "Parent", utc: "2026-11-01T00:00:00.000Z", dueDate: "2026-11-12"))
        try await h.sync.syncOnce()
        #expect(try h.pending() == 0)
        #expect(try h.env.tasks.task(syncId: "t1")?.reminders.count == 1)
    }

    @Test func deletingATaskDeletesItsRemindersInICloud() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-12"), reminders: [.offset(0), .offset(60)])
        try await h.sync.syncOnce()
        #expect(await h.server.allRecords.count == 3)
        try h.env.tasks.delete(id: task.id)
        try await h.sync.syncOnce()
        #expect(await h.server.allRecords.isEmpty)
        #expect(try h.env.tombstones().isEmpty)
    }

    @Test func inboundDeleteRemovesTheRowWithoutTombstones() async throws {
        let h = try SyncHarness()
        await h.server.put(macTask("t1", title: "Mac", utc: "2026-11-01T00:00:00.000Z", dueDate: "2026-11-12"))
        await h.server.put(macReminder("r1", task: "t1", utc: "2026-11-01T00:00:00.000Z"))
        try await h.sync.syncOnce()
        await h.server.remove(RecordRef(type: .task, name: "t1"))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.tasks)
        #expect(try h.env.tasks.list().isEmpty)
        #expect(try h.env.scalar("SELECT COUNT(*) FROM task_reminders") == 0)
        #expect(try h.env.tombstones().isEmpty)
    }

    @Test func zoneResetRequeuesEverything() async throws {
        let h = try SyncHarness()
        let task = try h.env.tasks.create(TaskInput(title: "Keep me"), reminders: [])
        try h.env.handovers.save(date: "2026-11-09", body: "Notes")
        try await h.sync.syncOnce()
        for record in await h.server.allRecords { await h.server.remove(record.ref) }
        await h.transport.resetZoneOnNextFetch()
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, task.syncId)?.string("title") == "Keep me")
        #expect(await h.remote(.handover, "2026-11-09")?.string("body") == "Notes")
    }

    @Test func invalidRecordsAreReportedInTheStatus() async throws {
        let h = try SyncHarness()
        await h.server.put(
            SyncRecord(type: .task, name: "t1", fields: ["updatedAtUtc": .string("2026-11-01T00:00:00.000Z")]))
        let outcome = try await h.sync.syncOnce()
        #expect(outcome.problems == ["BadgerTask is missing title"])
        #expect(try h.env.settings.syncStatus().error == "A change couldn't sync: BadgerTask is missing title")
    }

    @Test func accountProblemsAreRecordedInIPhoneWordingThenCleared() async throws {
        let h = try SyncHarness()
        await h.fake.setStatus(.noAccount)
        await #expect(throws: TransportError.self) { try await h.sync.syncOnce() }
        let failed = try h.env.settings.syncStatus()
        #expect(failed.error == "Sign in to iCloud in Settings to use iCloud Sync")
        #expect(failed.lastSyncAt == nil)
        await h.fake.setStatus(.available)
        try await h.sync.syncOnce()
        let ok = try h.env.settings.syncStatus()
        #expect(ok.error == nil && ok.lastSyncAt != nil)
    }

    @Test func handoverEditsAndDeletesSync() async throws {
        let h = try SyncHarness()
        try h.env.handovers.save(date: "2026-11-09", body: "First")
        try await h.sync.syncOnce()
        try h.env.handovers.save(date: "2026-11-09", body: "")
        try h.env.handovers.save(date: "2026-11-09", body: "Second")
        try await h.sync.syncOnce()
        #expect(await h.remote(.handover, "2026-11-09")?.string("body") == "Second")
        try h.env.handovers.save(date: "2026-11-09", body: " ")
        try await h.sync.syncOnce()
        #expect(await h.remote(.handover, "2026-11-09") == nil)
    }

    // MARK: One pass at a time

    @Test func aBurstOfCallsDuringAPassSharesOneFollowUpPass() async throws {
        let env = try Env()
        let gate = GatedTransport(inner: FakeCloudKitTransport())
        let sync = SyncCoordinator(
            database: env.database, transport: gate, holdback: env.holdback, clock: env.clock)

        let first = Task { try await sync.syncOnce() }
        while await gate.waiting < 1 { await Task.yield() }
        let burst = (0..<3).map { _ in Task { try await sync.syncOnce() } }
        while await sync.callers < 4 { await Task.yield() }
        #expect(await gate.calls == 1)

        await gate.open()
        _ = try await first.value
        for call in burst { _ = try await call.value }
        #expect(await gate.calls == 2)
        #expect(await gate.maxInside == 1)
    }

    @Test func aWriteMadeDuringAPassIsSentByTheFollowUp() async throws {
        let env = try Env()
        let server = FakeCloudKitServer()
        let gate = GatedTransport(inner: FakeCloudKitTransport(server: server))
        let sync = SyncCoordinator(
            database: env.database, transport: gate, holdback: env.holdback, clock: env.clock)
        let early = try env.tasks.create(TaskInput(title: "Early"))

        let first = Task { try await sync.syncOnce() }
        while await gate.waiting < 1 { await Task.yield() }
        await gate.releaseOldest()
        // Stopped in the send: what the first pass sends is already collected.
        while await gate.waiting < 1 { await Task.yield() }
        let late = try env.tasks.create(TaskInput(title: "Late"))
        let second = Task { try await sync.syncOnce() }
        while await sync.callers < 2 { await Task.yield() }
        await gate.open()

        #expect(try await first.value.sent == 1)
        #expect(try await second.value.sent == 1)
        #expect(await server.allRecords.map(\.name).sorted() == [early.syncId, late.syncId].sorted())
        #expect(try env.outbox().isEmpty)
    }

    @Test func aFailedPassStillRunsTheFollowUp() async throws {
        let env = try Env()
        let fake = FakeCloudKitTransport()
        let gate = GatedTransport(inner: fake)
        let sync = SyncCoordinator(
            database: env.database, transport: gate, holdback: env.holdback, clock: env.clock)

        let first = Task { try await sync.syncOnce() }
        while await gate.waiting < 1 { await Task.yield() }
        let second = Task { try await sync.syncOnce() }
        while await sync.callers < 2 { await Task.yield() }

        await fake.setStatus(.temporarilyUnavailable)
        await gate.releaseOldest()
        await #expect(throws: TransportError.unavailable(.temporarilyUnavailable)) { try await first.value }
        while await gate.waiting < 1 { await Task.yield() }
        await fake.setStatus(.available)
        await gate.releaseOldest()
        _ = try await second.value
        #expect(await gate.calls == 2)
        #expect(await sync.isSyncing == false)
    }

    // MARK: Periodic tick

    @Test func aPassIsDueWithNoneYetAfterAFailureOrAfterFiveMinutes() async throws {
        let h = try SyncHarness()
        #expect(await h.sync.isPassDue())
        try await h.sync.syncOnce()
        #expect(await h.sync.isPassDue() == false)
        h.env.clock.advance(by: 299)
        #expect(await h.sync.isPassDue() == false)
        h.env.clock.advance(by: 1)
        #expect(await h.sync.isPassDue())

        await h.fake.setStatus(.temporarilyUnavailable)
        await #expect(throws: TransportError.self) { try await h.sync.syncOnce() }
        #expect(await h.sync.isPassDue())
        await h.fake.setStatus(.available)
        try await h.sync.syncOnce()
        #expect(await h.sync.isPassDue() == false)
    }

    @Test func aPassIsDueWhileChangesOrDeletesAreWaiting() async throws {
        let h = try SyncHarness()
        try await h.sync.syncOnce()
        let task = try h.env.tasks.create(TaskInput(title: "Waiting"))
        #expect(await h.sync.isPassDue())
        try await h.sync.syncOnce()
        #expect(await h.sync.isPassDue() == false)

        try h.env.tasks.delete(id: task.id)
        #expect(try h.env.outbox().isEmpty)
        #expect(await h.sync.isPassDue())
        try await h.sync.syncOnce()
        #expect(await h.sync.isPassDue() == false)
    }
}
