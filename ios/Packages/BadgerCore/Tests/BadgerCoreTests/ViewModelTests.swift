import BadgerCloudKit
import Foundation
import Testing
import os

@testable import BadgerCore

/// Holds every `sync` call until released, and records how many calls came and overlapped.
actor GatedTransport: CloudKitTransport {
    let inner: FakeCloudKitTransport
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private var inside = 0
    private(set) var calls = 0
    private(set) var maxInside = 0

    init(inner: FakeCloudKitTransport) {
        self.inner = inner
    }

    var waiting: Int { gates.count }

    func releaseOldest() {
        if !gates.isEmpty { gates.removeFirst().resume() }
    }

    /// Releases everyone and lets later calls straight through.
    func open() {
        isOpen = true
        while !gates.isEmpty { releaseOldest() }
    }

    func accountStatus() async -> AccountStatus { .available }

    func ensureSubscription() async throws { try await inner.ensureSubscription() }

    func sync(_ request: SyncRequest) async throws -> SyncResponse {
        calls += 1
        inside += 1
        maxInside = max(maxInside, inside)
        defer { inside -= 1 }
        if !isOpen { await withCheckedContinuation { gates.append($0) } }
        return try await inner.sync(request)
    }
}

/// Now is Wednesday 2026-11-11 10:00 unless a test says otherwise.
@MainActor
struct ViewModelTests {
    @MainActor struct Harness {
        let store: AppStore
        let clock: FixedClock
        let center: FakeNotificationCenter
        let server: FakeCloudKitServer
        let transport: FakeCloudKitTransport

        var today: TodayViewModel { store.today! }
        var tasks: TasksViewModel { store.tasks! }
        var settings: SettingsViewModel { store.settings! }
        var services: AppServices { store.services! }
    }

    private func make(now: String = "2026-11-11T10:00", seed: LaunchConfig.Seed? = nil) async throws -> Harness {
        let database = try BadgerDatabase.inMemory()
        let clock = FixedClock(instant(now))
        let center = FakeNotificationCenter()
        let server = FakeCloudKitServer()
        let transport = FakeCloudKitTransport(server: server)
        let store = AppStore(
            clock: clock, openDatabase: { database }, notificationCenter: center, transport: transport, seed: seed)
        await store.bootstrap()
        #expect(store.phase == .ready)
        return Harness(store: store, clock: clock, center: center, server: server, transport: transport)
    }

    // MARK: AppStore

    @Test func storeOpenFailureShowsRecoveryAndRetryRecovers() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")),
            openDatabase: {
                let attempt = attempts.withLock { count in
                    count += 1
                    return count
                }
                if attempt == 1 { throw StoreError.cannotOpen(path: "/x/badger.db", reason: "disk I/O error") }
                return try BadgerDatabase.inMemory()
            })
        await store.bootstrap()
        #expect(store.phase == .failed(diagnostics: "Couldn't open the database at /x/badger.db: disk I/O error"))
        #expect(store.services == nil && store.today == nil && store.tasks == nil && store.settings == nil)
        await store.bootstrap()
        #expect(store.phase == .ready)
        #expect(store.tasks?.all == [])
    }

    @Test func storeErrorSeedFailsWithoutTouchingTheRealStore() async {
        let store = AppStore.live(
            config: LaunchConfig.parse(["Badger", "-badger-seed-store-error", "-badger-disable-sync"]))
        await store.bootstrap()
        guard case .failed(let diagnostics) = store.phase else {
            Issue.record("Expected the recovery state, got \(store.phase)")
            return
        }
        #expect(diagnostics.contains("-badger-seed-store-error"))
    }

    @Test func sampleSeedFillsEveryState() async throws {
        let h = try await make(seed: .sample)
        #expect(
            h.today.tasks.map(\.title) == ["Send the invoice", "Review pull request", "Call the bank", "Standup notes"])
        #expect(h.today.incoming?.date == "2026-11-10")
        #expect(h.today.past.map(\.date) == ["2026-11-10", "2026-11-09"])
        let bank = try #require(h.tasks.all.first { $0.title == "Call the bank" })
        #expect(bank.reminders.map(\.state) == [.sent])
        #expect(
            TaskLists.sentReminders(h.tasks.all).map(\.task.title) == [
                "Call the bank", "Send the invoice", "Review pull request",
            ])
        #expect(h.tasks.counts == TaskLists.ScopeCounts(all: 7, today: 4, tomorrow: 1, week: 6, attention: 3))
        #expect(h.tasks.completed.thisWeek.map(\.title) == ["Renew passport"])
        // The 09:00 standup reminder had passed when the sample was written, so only 15:45 is scheduled.
        await h.store.settle()
        #expect(await h.center.pending.map(\.value.fireAt) == [local("2026-11-11T15:45")])
        await h.store.settle()
        #expect(await h.center.badge == 3)
    }

    @Test func emptySeedShowsEmptyStates() async throws {
        let h = try await make(seed: .empty)
        #expect(h.today.tasks.isEmpty && h.today.incoming == nil && h.today.handoverText.isEmpty)
        #expect(h.tasks.emptyText == "Nothing open. Nice.")
        h.tasks.scope = .tomorrow
        #expect(h.tasks.emptyText == "Nothing due tomorrow")
    }

    // MARK: Today

    @Test func completeFromTodayWithUndoInsideTheWindow() async throws {
        let h = try await make()
        try h.services.tasks.create(TaskInput(title: "Pay rent", dueDate: "2026-11-11"))
        await h.store.refresh()
        let task = try #require(h.today.tasks.first)
        await h.today.complete(task)
        #expect(h.today.tasks.isEmpty)
        #expect(h.today.pendingUndo?.message == "Completed “Pay rent”")
        #expect(h.today.undoAvailable)
        h.clock.advance(by: 4)
        await h.today.undo()
        #expect(h.today.tasks.map(\.title) == ["Pay rent"])
        #expect(h.today.pendingUndo == nil)
    }

    @Test func undoAfterTheWindowDoesNothing() async throws {
        let h = try await make()
        try h.services.tasks.create(TaskInput(title: "Pay rent", dueDate: "2026-11-11"))
        await h.store.refresh()
        await h.today.complete(try #require(h.today.tasks.first))
        h.clock.advance(by: 5)
        #expect(!h.today.undoAvailable)
        await h.today.undo()
        #expect(h.today.tasks.isEmpty)
        #expect(try h.services.tasks.list().first?.done == true)
    }

    @Test func repeatingCompletionSaysWhenItIsNextDue() async throws {
        let h = try await make()
        try h.services.tasks.create(TaskInput(title: "Standup", dueDate: "2026-11-11", repeatRule: "weekdays"))
        await h.store.refresh()
        await h.today.complete(try #require(h.today.tasks.first))
        #expect(h.today.pendingUndo?.message == "“Standup” is next due Thu 12 Nov")
    }

    @Test func handoverEditingDismissAndCheckbox() async throws {
        let h = try await make()
        try h.services.handovers.save(date: "2026-11-10", body: "- [ ] Reply to Sam")
        await h.store.refresh()
        #expect(h.today.incoming?.body == "- [ ] Reply to Sam")
        await h.today.toggleIncomingCheckbox(0)
        #expect(h.today.incoming?.body == "- [x] Reply to Sam")
        await h.today.saveHandover("Tomorrow: deploy")
        #expect(h.today.handoverText == "Tomorrow: deploy")
        await h.today.saveHandover("  ")
        #expect(h.today.handoverText.isEmpty)
        await h.today.dismissIncoming()
        #expect(h.today.incoming == nil)
        #expect(try h.services.handovers.handover(on: "2026-11-10")?.dismissedAt != nil)
    }

    @Test func handoverHistoryBrowsing() async throws {
        let h = try await make()
        for (date, body) in [("2026-11-06", "Fri"), ("2026-11-09", "- [ ] Mon"), ("2026-11-10", "Tue")] {
            try h.services.handovers.save(date: date, body: body)
        }
        await h.store.refresh()
        #expect(h.today.shownHandover?.date == "2026-11-10")
        #expect(!h.today.canShowNewer)
        h.today.showOlder()
        #expect(h.today.shownHandover?.date == "2026-11-09")
        await h.today.toggleIncomingCheckbox(0)
        #expect(h.today.shownHandover?.body == "- [x] Mon")
        h.today.showOlder()
        #expect(h.today.shownHandover?.date == "2026-11-06")
        #expect(!h.today.canShowOlder)
        h.today.showNewer()
        h.today.showNewer()
        #expect(h.today.historyIndex == nil)
        #expect(h.today.shownHandover?.date == "2026-11-10")

        // Dismissed: no incoming card, but ← still browses every past one, newest first.
        await h.today.dismissIncoming()
        #expect(h.today.shownHandover == nil)
        h.today.showOlder()
        #expect(h.today.shownHandover?.date == "2026-11-10")
        #expect(h.today.shownHandover?.dismissedAt != nil)
        h.today.showNewer()
        #expect(h.today.shownHandover == nil)
    }

    @Test func handoverSavedAcrossMidnightKeepsItsDay() async throws {
        let h = try await make(now: "2026-11-11T23:59")
        h.clock.set(instant("2026-11-12T00:01"))
        await h.store.refresh()
        await h.today.saveHandover("Late note", date: "2026-11-11")
        #expect(try h.services.handovers.handover(on: "2026-11-11")?.body == "Late note")
        #expect(h.today.handoverText.isEmpty)
    }

    @Test func todaySnoozeAndDismissMoveTheReminder() async throws {
        let h = try await make(now: "2026-11-11T09:00")
        try h.services.tasks.create(
            TaskInput(title: "Call", dueDate: "2026-11-20"), reminders: [.at("2026-11-11T09:30")])
        h.clock.set(instant("2026-11-11T09:30"))
        await h.store.refresh()
        let reminder = try #require(h.today.tasks.first?.reminders.first)
        #expect(reminder.state == .sent)
        await h.today.snooze(reminder, .oneHour)
        #expect(h.today.tasks.isEmpty)
        await h.store.settle()
        #expect(await h.center.pending.first?.value.fireAt == local("2026-11-11T10:30"))
        h.clock.set(instant("2026-11-11T10:30"))
        await h.store.refresh()
        let again = try #require(h.today.tasks.first?.reminders.first)
        await h.today.dismiss(again)
        #expect(h.today.tasks.isEmpty)
        await h.store.settle()
        #expect(await h.center.badge == 0)
    }

    @Test func rescheduleFromTodayAndTasksUpdatesStripAndBadge() async throws {
        let h = try await make(seed: .sample)
        await h.store.settle()
        #expect(await h.center.badge == 3)

        // Rescheduling sample's overdue custom-reminder task ("Send the invoice") clears its strip row and badge.
        let invoice = try #require(h.today.tasks.first { $0.title == "Send the invoice" })
        #expect(TaskLists.sentReminders(h.tasks.all).contains { $0.task.id == invoice.id })
        await h.today.reschedule(invoice, .tomorrow)
        await h.store.settle()
        #expect(!TaskLists.sentReminders(h.tasks.all).contains { $0.task.id == invoice.id })
        #expect(h.tasks.task(id: invoice.id)?.dueDate == "2026-11-12")
        #expect(await h.center.badge == 2)

        // Rescheduling from TasksViewModel works identically.
        let bank = try #require(h.tasks.all.first { $0.title == "Call the bank" })
        await h.tasks.reschedule(bank, .nextWeek)
        await h.store.settle()
        #expect(!TaskLists.sentReminders(h.tasks.all).contains { $0.task.id == bank.id })
        #expect(h.tasks.task(id: bank.id)?.dueDate == "2026-11-16")
        #expect(await h.center.badge == 1)
    }

    // MARK: Tasks

    @Test func scopesGroupsAndCounts() async throws {
        let h = try await make()
        for (title, due) in [
            ("a", "2026-11-10"), ("b", "2026-11-11"), ("c", "2026-11-12"), ("d", "2026-11-14"), ("e", "2026-11-20"),
        ] {
            try h.services.tasks.create(TaskInput(title: title, dueDate: due))
        }
        try h.services.tasks.create(TaskInput(title: "f"))
        await h.store.refresh()
        #expect(h.tasks.groups.map(\.group) == [.overdue, .today, .tomorrow, .week, .later, .none])
        h.tasks.scope = .today
        #expect(h.tasks.groups.flatMap(\.items).map(\.title) == ["a", "b"])
        h.tasks.scope = .week
        #expect(h.tasks.groups.map(\.group) == [.overdue, .today, .tomorrow, .week])
        #expect(h.tasks.counts == TaskLists.ScopeCounts(all: 6, today: 2, tomorrow: 1, week: 4, attention: 1))
    }

    @Test func createShowsValidationErrorsAndSchedules() async throws {
        let h = try await make()
        #expect(await !h.tasks.create(TaskInput(title: " ")))
        #expect(h.tasks.errorMessage == "Title is required")
        #expect(await !h.tasks.create(TaskInput(title: "x", repeatRule: "daily")))
        #expect(h.tasks.errorMessage == "A repeating task needs a due date")
        #expect(
            await h.tasks.create(
                TaskInput(title: "Dentist", dueDate: "2026-11-12", dueTime: "10:30"), reminders: [.offset(60)]))
        #expect(h.tasks.errorMessage == nil)
        #expect(h.tasks.all.map(\.title) == ["Dentist"])
        await h.store.settle()
        #expect(await h.center.pending.first?.value.fireAt == local("2026-11-12T09:30"))
    }

    @Test func problemMatchesWhatUpdateRejects() async throws {
        let h = try await make()
        let task = try h.services.tasks.create(TaskInput(title: "Offsite"))
        let cases: [(TaskInput, String?)] = [
            (TaskInput(title: "  "), "Title is required"),
            (TaskInput(title: "x", dueTime: "09:00"), "A due time needs a due date"),
            (TaskInput(title: "x", repeatRule: "weekly", weekdays: [1, 5]), "A repeating task needs a due date"),
            (TaskInput(title: "x", dueDate: "2026-11-11", repeatRule: "weekly", weekdays: [1, 5]), nil),
        ]
        for (input, expected) in cases {
            #expect(h.tasks.problem(with: input) == expected)
            #expect(await h.tasks.update(task, input) == (expected == nil))
            #expect(h.tasks.errorMessage == expected)
        }
    }

    @Test func presetsAndRemindersFollowTheUnsavedDue() async throws {
        let h = try await make()
        let task = try h.services.tasks.create(TaskInput(title: "Offsite"))
        #expect(h.tasks.reminderPresets(for: task).allSatisfy { $0.disabled && $0.hint == "Needs a due date" })

        var draft = TaskInput(task)
        draft.dueDate = "2026-11-12"
        draft.dueTime = "10:00"
        let presets = h.tasks.reminderPresets(for: task, draft: draft)
        #expect(presets.first { $0.offset == 60 }?.hint == "Tomorrow 09:00")
        #expect(presets.allSatisfy { !$0.disabled })

        // A draft that can't be saved adds nothing.
        var invalid = draft
        invalid.dueDate = nil
        #expect(await !h.tasks.addReminder(to: task, .offset(60), draft: invalid))
        #expect(h.tasks.errorMessage == "A due time needs a due date")
        #expect(try h.services.tasks.task(id: task.id).reminders.isEmpty)

        #expect(await h.tasks.addReminder(to: task, .offset(60), draft: draft))
        let saved = try h.services.tasks.task(id: task.id)
        #expect(saved.dueDate == "2026-11-12" && saved.dueTime == "10:00")
        #expect(saved.reminders.map(\.fireAt) == ["2026-11-12T09:00:00.000"])
        await h.store.settle()
        #expect(await h.center.pending.first?.value.fireAt == local("2026-11-12T09:00"))
    }

    @Test func completeUndoReopenDeleteAndReminderEdits() async throws {
        let h = try await make()
        #expect(await h.tasks.create(TaskInput(title: "x", dueDate: "2026-11-13")))
        var task = try #require(h.tasks.all.first)
        #expect(h.tasks.reminderPresets(for: task).first?.hint == "Fri 13 Nov 09:00")
        #expect(await h.tasks.addReminder(to: task, .offset(0)))
        task = try #require(h.tasks.task(id: task.id))
        await h.store.settle()
        #expect(await h.center.pending.count == 1)
        await h.tasks.complete(task)
        #expect(h.tasks.completed.thisWeek.map(\.id) == [task.id])
        await h.store.settle()
        #expect(await h.center.pending.isEmpty)
        await h.tasks.undo()
        #expect(h.tasks.task(id: task.id)?.done == false)
        await h.store.settle()
        #expect(await h.center.pending.count == 1)
        await h.tasks.complete(task)
        h.clock.advance(by: 10)
        await h.tasks.reopen(try #require(h.tasks.task(id: task.id)))
        #expect(h.tasks.task(id: task.id)?.done == false)
        await h.tasks.deleteReminder(try #require(h.tasks.task(id: task.id)?.reminders.first))
        await h.store.settle()
        #expect(await h.center.pending.isEmpty)
        await h.tasks.delete(try #require(h.tasks.task(id: task.id)))
        #expect(h.tasks.all.isEmpty)
    }

    @Test func undoAfterAnInboundSyncChangeIsRejected() async throws {
        let h = try await make()
        try h.services.settings.setCloudSyncEnabled(true)
        #expect(await h.tasks.create(TaskInput(title: "Shared")))
        let task = try #require(h.tasks.all.first)
        await h.store.settle()
        #expect(await h.server.allRecords.contains { $0.name == task.syncId })
        await h.tasks.complete(task)
        await h.server.put(macTask(task.syncId, title: "Shared, renamed on Mac", utc: "2099-01-01T00:00:00.000Z"))
        await h.store.syncNow()
        await h.tasks.undo()
        #expect(h.tasks.errorMessage == TaskRepository.changedMeanwhile)
        #expect(h.tasks.task(id: task.id)?.title == "Shared, renamed on Mac")
    }

    // MARK: Settings

    @Test func dailyTargetValidation() async throws {
        let h = try await make()
        #expect(h.settings.dailyTargetText == "8")
        h.settings.dailyTargetText = "7,5"
        await h.settings.commitDailyTarget()
        #expect(h.settings.dailyTargetError == nil)
        #expect(h.settings.dailyTargetText == "7.5")
        #expect(try h.services.settings.dailyTarget() == 7.5)
        h.settings.dailyTargetText = "25"
        await h.settings.commitDailyTarget()
        #expect(h.settings.dailyTargetError == SettingsRepository.dailyTargetError)
        #expect(h.settings.dailyTargetText == "25")
        #expect(try h.services.settings.dailyTarget() == 7.5)
        h.settings.dailyTargetText = "0"
        await h.settings.commitDailyTarget()
        #expect(h.settings.dailyTargetError == nil)
        #expect(try h.services.settings.dailyTarget() == 0)
    }

    @Test func themeChangeReachesTheStore() async throws {
        let h = try await make()
        await h.settings.setTheme(.dark)
        #expect(h.settings.theme == .dark)
        #expect(h.store.theme == .dark)
    }

    @Test func iCloudSyncNeedsAUsableAccount() async throws {
        let h = try await make()
        try h.services.tasks.create(TaskInput(title: "Local"))
        await h.transport.setStatus(.noAccount)
        await h.settings.setCloudSync(true)
        #expect(h.settings.syncProblem == "Sign in to iCloud in Settings to use iCloud Sync")
        #expect(!h.settings.syncStatus.enabled)
        #expect(h.settings.syncLabel == "Off")
        await h.transport.setStatus(.restricted)
        await h.settings.setCloudSync(true)
        #expect(h.settings.syncProblem == "iCloud is restricted on this iPhone")

        await h.transport.setStatus(.available)
        await h.settings.setCloudSync(true)
        #expect(h.settings.syncProblem == nil)
        #expect(h.settings.syncLabel == "Synced")
        await h.store.settle()
        #expect(await h.server.allRecords.map(\.type) == [.task])

        await h.settings.setCloudSync(false)
        #expect(h.settings.syncLabel == "Off")
    }

    @Test func syncFailureShowsNeedsAttention() async throws {
        let h = try await make()
        await h.settings.setCloudSync(true)
        await h.transport.setStatus(.temporarilyUnavailable)
        await h.settings.syncNow()
        #expect(h.settings.syncLabel == "Needs attention")
        #expect(h.settings.syncStatus.error == "iCloud is temporarily unavailable; try again later")
    }

    @Test func syncingStaysOnUntilTheLastOverlappingPassEnds() async throws {
        let database = try BadgerDatabase.inMemory()
        try SettingsRepository(database: database).setCloudSyncEnabled(true)
        let gate = GatedTransport(inner: FakeCloudKitTransport())
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")), openDatabase: { database }, transport: gate)
        await store.bootstrap()
        let settings = try #require(store.settings)

        let first = Task { await store.syncNow() }
        while await gate.waiting < 1 { await Task.yield() }
        let second = Task { await store.syncNow() }
        let sync = try #require(store.services?.sync)
        while await sync.callers < 2 { await Task.yield() }
        #expect(settings.syncStatus.syncing)

        await gate.releaseOldest()
        await first.value
        while await gate.waiting < 1 { await Task.yield() }
        #expect(settings.syncStatus.syncing)
        #expect(settings.syncLabel == "Syncing…")

        await gate.releaseOldest()
        await second.value
        #expect(!settings.syncStatus.syncing)
        #expect(settings.syncLabel == "Synced")
    }

    // MARK: Silent push

    @Test func aPushReportsNewDataOnlyWhenInboundChangesWereApplied() async throws {
        let h = try await make(seed: nil)
        try h.services.settings.setCloudSyncEnabled(true)
        #expect(await h.store.handlePush() == .noData)

        let due = macTask("from-mac", title: "From Mac", utc: "2026-11-10T00:00:00.000Z", dueDate: "2026-11-10")
        await h.server.put(due)
        await h.server.put(macReminder("from-mac-r", task: "from-mac", utc: "2026-11-10T00:00:00.000Z"))
        #expect(await h.store.handlePush() == .newData)
        // Screens, reminders and badge are already refreshed when iOS gets the result.
        #expect(h.tasks.all.map(\.title) == ["From Mac"])
        #expect(await h.center.badge == 1)
        #expect(await h.store.handlePush() == .noData)

        await h.server.remove(RecordRef(type: .task, name: "from-mac"))
        #expect(await h.store.handlePush() == .newData)
        #expect(h.tasks.all.isEmpty)
    }

    @Test func aPushReportsNoDataWhenSyncIsOff() async throws {
        let h = try await make()
        await h.server.put(macTask("from-mac", title: "From Mac", utc: "2026-11-10T00:00:00.000Z"))
        #expect(await h.store.handlePush() == .noData)
        #expect(h.tasks.all.isEmpty)
    }

    @Test func aPushReportsFailedWhenThePassThrows() async throws {
        let h = try await make()
        try h.services.settings.setCloudSyncEnabled(true)
        await h.transport.setStatus(.temporarilyUnavailable)
        #expect(await h.store.handlePush() == .failed)
    }

    @Test func aPushReportsFailedWhenTheStoreCannotOpen() async throws {
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")),
            openDatabase: { throw StoreError.cannotOpen(path: "badger.db", reason: "test") },
            transport: FakeCloudKitTransport())
        await store.bootstrap()
        #expect(await store.handlePush() == .failed)
    }

    @Test func aPushDuringAPassReportsTheFollowUpItJoins() async throws {
        let database = try BadgerDatabase.inMemory()
        try SettingsRepository(database: database).setCloudSyncEnabled(true)
        let server = FakeCloudKitServer()
        let gate = GatedTransport(inner: FakeCloudKitTransport(server: server))
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")), openDatabase: { database }, transport: gate)
        await store.bootstrap()
        let sync = try #require(store.services?.sync)

        let foreground = Task { await store.syncNow() }
        while await gate.waiting < 1 { await Task.yield() }
        let push = Task { await store.handlePush() }
        while await sync.callers < 2 { await Task.yield() }
        await gate.releaseOldest()
        await foreground.value
        // Arrives after the first pass fetched, so only the follow-up can bring it.
        while await gate.waiting < 1 { await Task.yield() }
        await server.put(macTask("from-mac", title: "From Mac", utc: "2026-11-10T00:00:00.000Z"))
        await gate.open()
        #expect(await push.value == .newData)
        #expect(await gate.calls == 2)
    }

    // MARK: Daily notifications

    @Test func turningOnADailyNotificationAsksForPermissionAndSchedulesIt() async throws {
        let h = try await make()
        for kind in DailyNotification.allCases {
            #expect(!h.settings.dailyNotification(kind).isOn)
        }
        #expect(h.settings.dailyNotification(.morningDigest).time.description == "08:30")
        #expect(h.settings.dailyNotification(.handoverReminder).time.description == "16:45")

        await h.center.setAllowed(false)
        await h.settings.setDailyNotification(.handoverReminder, on: true)
        #expect(await h.center.authorizationRequests == 1)
        #expect(!h.settings.dailyNotification(.handoverReminder).isOn)
        #expect(await h.center.pendingDaily.isEmpty)

        await h.center.setAllowed(true)
        await h.settings.setDailyNotification(.handoverReminder, on: true)
        #expect(h.settings.dailyNotification(.handoverReminder).isOn)
        #expect(!h.settings.dailyNotification(.morningDigest).isOn)
        #expect(await h.center.pendingDaily.values.map(\.fireAt).min() == local("2026-11-11T16:45"))

        await h.settings.setDailyNotificationTime(.handoverReminder, TimeOfDay(checkedHour: 15, minute: 0))
        #expect(await h.center.pendingDaily.values.map(\.fireAt).min() == local("2026-11-11T15:00"))

        await h.settings.setDailyNotification(.handoverReminder, on: false)
        #expect(await h.center.authorizationRequests == 2)
        #expect(await h.center.pendingDaily.isEmpty)
        #expect(h.settings.dailyNotification(.handoverReminder).time.description == "15:00")
    }

    @Test func dailyNotificationSettingsAreNeverSentToICloud() async throws {
        let h = try await make()
        for kind in DailyNotification.allCases {
            await h.settings.setDailyNotification(kind, on: true)
            await h.settings.setDailyNotificationTime(kind, TimeOfDay(checkedHour: 12, minute: 0))
        }
        let waiting = try await h.services.database.writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_outbox")
        }
        #expect(waiting == 0)
    }

    /// Editing in the app keeps the schedule current, through the same path as every other change.
    @Test func appChangesUpdateTheDailyNotifications() async throws {
        let h = try await make()
        await h.tasks.create(TaskInput(title: "Only one", dueDate: "2026-11-12"))
        for kind in DailyNotification.allCases { await h.settings.setDailyNotification(kind, on: true) }
        await h.store.settle()
        let digest = DailyNotification.morningDigest.identifier(on: LocalDate("2026-11-12")!)
        let reminder = DailyNotification.handoverReminder.identifier(on: LocalDate("2026-11-11")!)
        #expect(Set(await h.center.pendingDaily.keys).isSuperset(of: [digest, reminder]))

        await h.tasks.complete(h.tasks.all[0])
        await h.today.saveHandover("  \n")
        await h.store.settle()
        #expect(await h.center.pendingDaily[digest] == nil)
        #expect(await h.center.pendingDaily[reminder] != nil)

        await h.today.saveHandover("Ship it")
        await h.store.settle()
        #expect(await h.center.pendingDaily[reminder] == nil)
        // Tomorrow the handover is the waiting one, which brings the digest back.
        #expect(await h.center.pendingDaily[digest]?.body == "Handover waiting from Wed 11 Nov")
    }

    @Test func aTappedDailyNotificationIsConsumedOnce() async throws {
        let h = try await make()
        h.store.requestOpen(.handoverReminder)
        #expect(h.store.pendingDaily == .handoverReminder)
        #expect(h.store.consumePendingDaily() == .handoverReminder)
        #expect(h.store.consumePendingDaily() == nil)
    }

    // MARK: Sync triggers

    private func opened(_ gate: GatedTransport, clock: FixedClock) async throws -> AppStore {
        let database = try BadgerDatabase.inMemory()
        try SettingsRepository(database: database).setCloudSyncEnabled(true)
        let store = AppStore(
            clock: clock, openDatabase: { database }, notificationCenter: FakeNotificationCenter(),
            transport: gate)
        await gate.open()
        await store.bootstrap()
        return store
    }

    @Test func aTickWithoutASyncStillFiresADueReminder() async throws {
        let clock = FixedClock(instant("2026-11-11T10:00"))
        let gate = GatedTransport(inner: FakeCloudKitTransport())
        let store = try await opened(gate, clock: clock)
        let services = try #require(store.services)
        try services.settings.setCloudSyncEnabled(false)
        let task = try services.tasks.create(
            TaskInput(title: "Soon", dueDate: "2026-11-11", dueTime: "10:01"), reminders: [.offset(0)])

        clock.advance(by: 60)
        await store.tick()
        #expect(try services.tasks.task(id: task.id).reminders.map(\.state) == [.sent])
        #expect(await gate.calls == 0)
    }

    @Test func aTickCallsICloudOnlyEveryFiveMinutesWhenIdle() async throws {
        let clock = FixedClock(instant("2026-11-11T10:00"))
        let gate = GatedTransport(inner: FakeCloudKitTransport())
        let store = try await opened(gate, clock: clock)
        await store.tick()
        #expect(await gate.calls == 1)

        for _ in 0..<9 {
            clock.advance(by: 30)
            await store.tick()
        }
        #expect(await gate.calls == 1)
        clock.advance(by: 30)
        await store.tick()
        #expect(await gate.calls == 2)
    }

    @Test func aCompletionIsSentOnTheFirstTickAfterItsUndoWindow() async throws {
        let clock = FixedClock(instant("2026-11-11T10:00"))
        let server = FakeCloudKitServer()
        let gate = GatedTransport(inner: FakeCloudKitTransport(server: server))
        let store = try await opened(gate, clock: clock)
        let tasks = try #require(store.tasks)
        #expect(await tasks.create(TaskInput(title: "Ship")))
        await store.settle()
        let task = try #require(tasks.all.first)
        await tasks.complete(task)
        await store.settle()
        let done = { await server.allRecords.first { $0.name == task.syncId }?.fields["done"] }
        #expect(await done() == .int(0))

        clock.advance(by: 30)
        await store.tick()
        #expect(await done() == .int(1))
        let calls = await gate.calls
        clock.advance(by: 30)
        await store.tick()
        #expect(await gate.calls == calls)
    }

    @Test func explicitSyncsAndLocalWritesDoNotWaitForTheTick() async throws {
        let clock = FixedClock(instant("2026-11-11T10:00"))
        let gate = GatedTransport(inner: FakeCloudKitTransport())
        let store = try await opened(gate, clock: clock)
        await store.syncNow()
        // Launch, foreground and pull to refresh call the store; "Sync now" goes through Settings.
        await store.syncNow()
        #expect(await gate.calls == 2)
        await store.settings?.syncNow()
        #expect(await gate.calls == 3)
        #expect(await store.tasks?.create(TaskInput(title: "Local")) == true)
        await store.settle()
        // Fetch, then send.
        #expect(await gate.calls == 5)
    }

    @Test func cloudSyncSubscriptionRegistersOnceAndPersistsWhenDisabled() async throws {
        let h = try await make()
        await h.store.syncNow()
        #expect(await h.server.subscriptions.isEmpty)
        #expect(await h.server.subscriptionSaveCount == 0)

        await h.settings.setCloudSync(true)
        let id = BadgerCloudKit.databaseSubscriptionID
        let created = await h.server.subscriptions[id]
        #expect(created?.recordType == nil)
        #expect(created?.shouldSendContentAvailable == true)
        #expect(await h.server.subscriptionSaveCount == 1)
        #expect(await h.server.subscriptionFetchCount == 1)

        await h.store.syncNow()
        await h.store.syncNow()
        #expect(await h.server.subscriptionSaveCount == 1)
        #expect(await h.server.subscriptionFetchCount == 1)

        await h.settings.setCloudSync(false)
        #expect(await h.server.subscriptions[id] == created)
        await h.store.syncNow()
        #expect(await h.server.subscriptions[id] == created)
        #expect(await h.server.subscriptionSaveCount == 1)
    }

    @Test func notificationActionsGoThroughTheStore() async throws {
        let h = try await make()
        let task = try h.services.tasks.create(TaskInput(title: "x", dueDate: "2026-11-12"), reminders: [.offset(0)])
        await h.store.refresh()
        await h.store.handle(.done, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        #expect(h.tasks.task(id: task.id)?.done == true)
        await h.store.settle()
        #expect(await h.center.pending.isEmpty)
    }

    @Test func notificationActionsSyncImmediatelyIncludingDoneBypassingHoldback() async throws {
        let h = try await make(now: "2026-11-11T09:00")
        await h.settings.setCloudSync(true)
        let doneTask = try h.services.tasks.create(
            TaskInput(title: "Done", dueDate: "2026-11-11", dueTime: "10:00"), reminders: [.offset(0)])
        let snoozeTask = try h.services.tasks.create(
            TaskInput(title: "Snooze", dueDate: "2026-11-11", dueTime: "10:00"), reminders: [.offset(0)])
        let moveTask = try h.services.tasks.create(
            TaskInput(title: "Move", dueDate: "2026-11-11", dueTime: "10:00"), reminders: [.offset(0)])
        let dismissTask = try h.services.tasks.create(
            TaskInput(title: "Dismiss", dueDate: "2026-11-11", dueTime: "10:00"), reminders: [.offset(0)])
        h.clock.set(instant("2026-11-11T10:00"))
        await h.store.refresh()

        await h.store.handle(.done, taskSyncId: doneTask.syncId, reminderSyncId: doneTask.reminders[0].syncId)
        let remoteDone = try #require(
            await h.server.allRecords.first { $0.type == .task && $0.name == doneTask.syncId })
        #expect(remoteDone.int("done") == 1)

        await h.store.handle(.snooze20, taskSyncId: snoozeTask.syncId, reminderSyncId: snoozeTask.reminders[0].syncId)
        let remoteSnoozed = try #require(
            await h.server.allRecords.first {
                $0.type == .taskReminder && $0.name == snoozeTask.reminders[0].syncId
            })
        #expect(remoteSnoozed.string("snoozedUntil") == "2026-11-11T10:20:00.000")

        await h.store.handle(
            .moveTomorrow, taskSyncId: moveTask.syncId, reminderSyncId: moveTask.reminders[0].syncId)
        let remoteMoved = try #require(
            await h.server.allRecords.first { $0.type == .task && $0.name == moveTask.syncId })
        #expect(remoteMoved.string("dueDate") == "2026-11-12")

        await h.store.handle(
            .dismiss, taskSyncId: dismissTask.syncId, reminderSyncId: dismissTask.reminders[0].syncId)
        let remoteDismissed = try #require(
            await h.server.allRecords.first {
                $0.type == .taskReminder && $0.name == dismissTask.reminders[0].syncId
            })
        #expect(remoteDismissed.string("state") == "dismissed")
    }

    @Test func notificationActionSucceedsLocallyWhenSyncFails() async throws {
        let h = try await make(now: "2026-11-11T10:00")
        await h.settings.setCloudSync(true)
        await h.transport.setStatus(.temporarilyUnavailable)
        let task = try h.services.tasks.create(
            TaskInput(title: "OfflineDone", dueDate: "2026-11-11", dueTime: "10:00"), reminders: [.offset(0)])
        await h.store.refresh()

        await h.store.handle(.done, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        #expect(h.tasks.task(id: task.id)?.done == true)
        #expect(h.settings.syncStatus.error != nil)
        #expect(await h.center.badge == 0)
    }

    @Test func pendingTaskDeepLinkStateHandlesKnownMissingAndConsume() async throws {
        let h = try await make()
        let task = try h.services.tasks.create(TaskInput(title: "Open me", dueDate: "2026-11-12"))
        await h.store.refresh()

        h.store.requestOpenTask(syncId: "missing-sync-id")
        #expect(h.store.pendingTaskId == nil)

        h.store.requestOpenTask(syncId: task.syncId)
        #expect(h.store.pendingTaskId == task.id)
        #expect(h.store.consumePendingTaskId() == task.id)
        #expect(h.store.pendingTaskId == nil)

        h.store.requestOpenTask(title: "Missing")
        #expect(h.store.pendingTaskId == nil)

        h.store.requestOpenTask(title: "Open me")
        #expect(h.store.consumePendingTaskId() == task.id)
    }

    // MARK: Haptic feedback signals

    @Test func hapticSignalsFirePerScreenForSuccessfulCompleteAndRescheduleOnly() async throws {
        let h = try await make(seed: .sample)
        #expect(h.today.completionFeedback == 0 && h.today.rescheduleFeedback == 0)
        #expect(h.tasks.completionFeedback == 0 && h.tasks.rescheduleFeedback == 0)

        // Today complete increments only Today's completion signal.
        let invoice = try #require(h.today.tasks.first { $0.title == "Send the invoice" })
        await h.today.complete(invoice)
        #expect(h.today.completionFeedback == 1)
        #expect(h.today.rescheduleFeedback == 0)
        #expect(h.tasks.completionFeedback == 0 && h.tasks.rescheduleFeedback == 0)

        // Undo on Today fires no haptic.
        await h.today.undo()
        #expect(h.today.completionFeedback == 1 && h.today.rescheduleFeedback == 0)

        // Today reschedule increments only Today's reschedule signal.
        let restoredInvoice = try #require(h.today.tasks.first { $0.title == "Send the invoice" })
        await h.today.reschedule(restoredInvoice, .tomorrow)
        #expect(h.today.completionFeedback == 1 && h.today.rescheduleFeedback == 1)
        #expect(h.tasks.completionFeedback == 0 && h.tasks.rescheduleFeedback == 0)

        // Tasks complete (including repeating) and reschedule increment only Tasks' signals.
        let standup = try #require(h.tasks.all.first { $0.title == "Standup notes" })
        await h.tasks.complete(standup)
        #expect(h.tasks.completionFeedback == 1 && h.tasks.rescheduleFeedback == 0)
        #expect(h.today.completionFeedback == 1 && h.today.rescheduleFeedback == 1)

        let dentist = try #require(h.tasks.all.first { $0.title == "Book dentist" })
        await h.tasks.reschedule(dentist, .nextWeek)
        #expect(h.tasks.completionFeedback == 1 && h.tasks.rescheduleFeedback == 1)
        #expect(h.today.completionFeedback == 1 && h.today.rescheduleFeedback == 1)

        // Search shares TasksViewModel.complete with feedback: false and stays silent.
        let offsite = try #require(h.tasks.all.first { $0.title == "Plan the offsite" })
        await h.tasks.complete(offsite, feedback: false)
        #expect(h.tasks.task(id: offsite.id)?.done == true)
        #expect(h.tasks.completionFeedback == 1 && h.today.completionFeedback == 1)
    }

    @Test func hapticSignalsStaySilentOnFailuresAndNonTriggeringActions() async throws {
        let h = try await make(seed: .sample)
        let bank = try #require(h.today.tasks.first { $0.title == "Call the bank" })
        let bankReminder = try #require(bank.reminders.first)

        // Snooze, dismiss, refresh, sync, undo and reopen stay silent.
        await h.today.snooze(bankReminder, .oneHour)
        let review = try #require(h.tasks.all.first { $0.title == "Review pull request" })
        let sentReviewReminder = try #require(review.reminders.first { $0.state == .sent })
        await h.tasks.dismiss(sentReviewReminder)
        await h.store.refresh()
        await h.store.syncNow()

        let doneTask = try #require(h.tasks.completed.thisWeek.first { $0.title == "Renew passport" })
        // Completing or rescheduling an already-done task is a no-op and stays silent.
        await h.tasks.complete(doneTask)
        await h.tasks.reschedule(doneTask, .tomorrow)
        await h.tasks.reopen(doneTask)

        // Lock-screen notification actions go through AppStore and stay silent.
        await h.store.handle(.done, taskSyncId: review.syncId, reminderSyncId: sentReviewReminder.syncId)

        // Failed writes (deleted task) stay silent on both view models.
        let ghost = try #require(h.tasks.all.first { $0.title == "Book dentist" })
        await h.tasks.delete(ghost)
        await h.today.complete(ghost)
        await h.today.reschedule(ghost, .tomorrow)
        await h.tasks.complete(ghost)
        await h.tasks.reschedule(ghost, .tomorrow)
        #expect(h.today.errorMessage != nil && h.tasks.errorMessage != nil)

        #expect(h.today.completionFeedback == 0 && h.today.rescheduleFeedback == 0)
        #expect(h.tasks.completionFeedback == 0 && h.tasks.rescheduleFeedback == 0)
    }
}
