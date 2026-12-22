import BadgerCloudKit
import Foundation
import Testing

@testable import BadgerCore

/// What the indicator and Settings show about iCloud Sync (tests run in Pacific/Auckland).
struct SyncStatusTextTests {
    private func status(
        error: String? = nil, offline: Bool = false, pending: Int = 0, waiting: Bool = false,
        lastSyncAt: String? = "2026-11-08T21:00:00.000Z", syncing: Bool = false
    ) -> CloudSyncStatus {
        CloudSyncStatus(
            enabled: true, syncing: syncing, lastSyncAt: lastSyncAt, error: error, offline: offline,
            pending: pending, waiting: waiting)
    }

    @Test func stateAndPriority() {
        #expect(CloudSyncStatus(enabled: false, error: "old").state == .off)
        #expect(status().state == .synced)
        #expect(status(pending: 2).state == .synced)
        #expect(status(pending: 2, waiting: true).state == .waiting)
        #expect(status(waiting: true).state == .synced)
        #expect(status(pending: 40, waiting: true, lastSyncAt: nil).state == .first)
        #expect(status(error: "x", offline: true, pending: 2, waiting: true).state == .offline)
        #expect(status(error: "x", pending: 2, waiting: true).state == .attention)
        #expect(status(error: "x", lastSyncAt: nil).state == .attention)
    }

    @Test func aRunningPassChangesTheTitleNotTheIcon() {
        let offline = status(error: "x", offline: true, pending: 1)
        let running = status(error: "x", offline: true, pending: 1, syncing: true)
        #expect(running.state == offline.state && running.indicatorLabel == offline.indicatorLabel)
        #expect(offline.label == "Offline" && running.label == "Syncing…")
        #expect(CloudSyncStatus(enabled: false, syncing: true).label == "Off")
    }

    @Test func countsAndAccessibleNames() {
        #expect(status().pendingText == nil)
        #expect(status(pending: 1).pendingText == "1 change waiting")
        #expect(status(pending: 3).pendingText == "3 changes waiting")
        #expect(status().indicatorLabel == "iCloud Sync: Synced")
        #expect(
            status(pending: 3, waiting: true).indicatorLabel == "iCloud Sync: Changes waiting, 3 changes waiting")
    }

    @Test(
        arguments: [
            ("2026-12-10T15:29:40", "Last synced just now"), ("2026-12-10T15:25", "Last synced 5 min ago"),
            ("2026-12-10T09:05", "Last synced at 09:05"), ("2026-12-08T09:05", "Last synced on 8 Dec"),
        ])
    func lastSyncedUsesTheMacWording(at: String, expected: String) {
        #expect(status(lastSyncAt: utcStamp(instant(at))).lastSyncedText(now: instant("2026-12-10T15:30")) == expected)
    }

    @Test func neverSyncedSaysSo() {
        #expect(status(lastSyncAt: nil).lastSyncedText(now: instant("2026-12-10T15:30")) == "Not synced yet")
    }
}

/// What a pass leaves behind for the status.
struct SyncStatusPassTests {
    private func harness() throws -> SyncHarness {
        let h = try SyncHarness()
        try h.env.settings.setCloudSyncEnabled(true)
        return h
    }

    @Test func countsLocalEditsAndDeletesUntilAPassSendsThem() async throws {
        let h = try harness()
        #expect(try h.env.settings.syncStatus().pending == 0)
        let task = try h.env.tasks.create(TaskInput(title: "Ship"))
        #expect(try h.env.settings.syncStatus().pending == 1)
        try await h.sync.syncOnce()
        #expect(try h.env.settings.syncStatus().pending == 0)

        try h.env.tasks.delete(id: task.id)
        #expect(try h.env.settings.syncStatus().pending == 1)
        try await h.sync.syncOnce()
        #expect(try h.env.settings.syncStatus().pending == 0)
    }

    @Test func aRejectedRecordStaysCountedAndIsNotOffline() async throws {
        let h = try harness()
        let task = try h.env.tasks.create(TaskInput(title: "Ship"))
        // iCloud holds a record of another type under the task's name, so its save is refused.
        await h.server.put(SyncRecord(type: .settings, name: task.syncId, fields: [:]))
        try await h.sync.syncOnce()
        let status = try h.env.settings.syncStatus()
        #expect(status.pending == 1)
        #expect(status.lastSyncAt != nil)
        #expect(status.state == .attention && !status.offline)
    }

    @Test func onlyANetworkFailureIsOfflineAndACleanPassClearsIt() async throws {
        let h = try harness()
        try await h.sync.syncOnce()
        let syncedAt = try h.env.settings.syncStatus().lastSyncAt

        h.env.clock.advance(by: 60)
        await h.transport.failNext(.offline("No network"))
        await #expect(throws: TransportError.self) { try await h.sync.syncOnce() }
        var status = try h.env.settings.syncStatus()
        #expect(status.state == .offline && status.error == "No network")
        #expect(status.lastSyncAt == syncedAt)

        await h.transport.failNext(.failed("Quota exceeded"))
        await #expect(throws: TransportError.self) { try await h.sync.syncOnce() }
        status = try h.env.settings.syncStatus()
        #expect(status.state == .attention && !status.offline)
        #expect(status.lastSyncAt == syncedAt)

        await h.transport.failNext(.offline("No network"))
        await #expect(throws: TransportError.self) { try await h.sync.syncOnce() }
        try await h.sync.syncOnce()
        status = try h.env.settings.syncStatus()
        #expect(status.state == .synced && status.error == nil && !status.offline)
        #expect(status.lastSyncAt != syncedAt)

        await h.transport.failNext(.offline("No network"))
        await #expect(throws: TransportError.self) { try await h.sync.syncOnce() }
        try h.env.settings.setCloudSyncEnabled(false)
        #expect(try h.env.settings.syncStatus().offline == false)
    }

    @Test func anErrorStoredWithoutTheOfflineMarkerNeedsAttention() throws {
        let env = try Env()
        try env.settings.setCloudSyncEnabled(true)
        try env.execute("INSERT INTO sync_meta (Key, Value) VALUES ('last_error', 'Network down')")
        #expect(try env.settings.syncStatus().state == .attention)
    }
}

@MainActor
struct SyncIndicatorViewModelTests {
    private func store(
        syncState: LaunchConfig.SyncState? = nil, clock: FixedClock
    ) async throws -> (AppStore, BadgerDatabase) {
        let database = try BadgerDatabase.inMemory()
        let store = AppStore(clock: clock, openDatabase: { database }, seed: .sample, syncState: syncState)
        await store.bootstrap()
        return (store, database)
    }

    @Test func waitingShowsOnlyAfterTenSecondsWithoutABreak() async throws {
        let clock = FixedClock(instant("2026-11-11T10:00"))
        let (store, database) = try await store(syncState: .synced, clock: clock)
        let settings = try #require(store.settings)
        let queue = {
            try await database.writer.write { db in
                try db.execute(sql: "INSERT INTO sync_outbox (RecordType, SyncId, Rev) VALUES ('BadgerTask', 'a', 1)")
            }
        }

        try await queue()
        settings.reload()
        clock.advance(by: 9)
        settings.updateWaiting()
        #expect(settings.syncStatus.state == .synced && settings.syncStatus.pending == 1)

        // Sent before the ten seconds are up: the wait starts over.
        try await database.writer.write { db in try db.execute(sql: "DELETE FROM sync_outbox") }
        settings.reload()
        try await queue()
        settings.reload()
        clock.advance(by: 9)
        settings.reload()
        #expect(settings.syncStatus.state == .synced)
        clock.advance(by: 1)
        settings.updateWaiting()
        #expect(settings.syncStatus.state == .waiting)

        try await database.writer.write { db in try db.execute(sql: "DELETE FROM sync_outbox") }
        settings.reload()
        #expect(settings.syncStatus.state == .synced && !settings.syncStatus.waiting)
    }

    @Test func turningSyncOffAndOnChangesTheStatusAtOnce() async throws {
        let clock = FixedClock(instant("2026-11-11T10:00"))
        let database = try BadgerDatabase.inMemory()
        let store = AppStore(clock: clock, openDatabase: { database }, transport: FakeCloudKitTransport())
        await store.bootstrap()
        let settings = try #require(store.settings)
        #expect(settings.syncStatus.state == .off)
        await settings.setCloudSync(true)
        #expect(settings.syncStatus.state == .synced)
        await settings.setCloudSync(false)
        #expect(settings.syncStatus.state == .off)
    }

    @Test(
        arguments: [
            (LaunchConfig.SyncState.synced, CloudSyncStatus.State.synced, 0),
            (.waiting, .synced, 3), (.offline, .offline, 3), (.attention, .attention, 3),
        ])
    func fakedSyncStates(state: LaunchConfig.SyncState, expected: CloudSyncStatus.State, pending: Int) async throws {
        let (store, _) = try await store(syncState: state, clock: FixedClock(instant("2026-11-11T10:00")))
        let settings = try #require(store.settings)
        #expect(settings.syncStatus.state == expected)
        #expect(settings.syncStatus.pending == pending)
        #expect((settings.syncErrorText != nil) == (state == .attention))
    }

    @Test func fakedFirstSyncHasNeverSynced() async throws {
        let (store, _) = try await store(syncState: .first, clock: FixedClock(instant("2026-11-11T10:00")))
        let status = try #require(store.settings).syncStatus
        #expect(status.state == .first && status.pending > 0)
        #expect(status.lastSyncAt == nil)
    }
}
