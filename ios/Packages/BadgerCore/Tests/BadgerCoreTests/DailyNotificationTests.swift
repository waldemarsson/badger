import Foundation
import Testing
import UserNotifications

@testable import BadgerCore

/// The scheduler's side of the morning digest and the handover reminder.
struct DailyNotificationTests {
    /// Now is Wednesday 2026-11-11 07:00, before both default times, unless a test says otherwise.
    private func make(
        now: String = "2026-11-11T07:00", on kinds: [DailyNotification] = DailyNotification.allCases
    ) throws -> (Env, FakeNotificationCenter, NotificationScheduler) {
        let env = try Env(now: now)
        for kind in kinds { try turn(kind, on: true, env) }
        let center = FakeNotificationCenter()
        return (env, center, scheduler(env, center))
    }

    private func scheduler(_ env: Env, _ center: any NotificationCenterClient) -> NotificationScheduler {
        NotificationScheduler(
            tasks: env.tasks, notes: env.notes, handovers: env.handovers, settings: env.settings, center: center,
            clock: env.clock)
    }

    private func turn(_ kind: DailyNotification, on: Bool, _ env: Env) throws {
        var setting = try env.settings.dailyNotification(kind)
        setting.isOn = on
        try env.settings.setDailyNotification(kind, setting)
    }

    private func id(_ kind: DailyNotification, _ day: String) throws -> String {
        kind.identifier(on: try #require(LocalDate(day)))
    }

    private func pending(_ kind: DailyNotification, _ center: FakeNotificationCenter) async
        -> [DailyNotificationRequest]
    {
        await center.pendingDaily.values.filter { $0.kind == kind }.sorted { $0.fireAt < $1.fireAt }
    }

    @Test func eachDaysDigestIsWorkedOutForThatDayWeekendIncluded() async throws {
        let (env, center, scheduler) = try make(on: [.morningDigest])
        try env.tasks.create(TaskInput(title: "Late", dueDate: "2026-11-10"))
        try env.tasks.create(TaskInput(title: "Timed", dueDate: "2026-11-11", dueTime: "08:00"))
        try env.tasks.create(TaskInput(title: "Today", dueDate: "2026-11-11"))
        try env.tasks.create(TaskInput(title: "Saturday", dueDate: "2026-11-14"))
        try env.tasks.create(TaskInput(title: "Beyond", dueDate: "2026-12-01"))
        try env.tasks.create(TaskInput(title: "Undated"))
        try env.handovers.save(date: "2026-11-10", body: "Call Ana")
        try await scheduler.reschedule()

        let digests = await pending(.morningDigest, center)
        #expect(digests.map(\.fireAt) == (11...17).map { local("2026-11-\($0)T08:30") })
        #expect(
            digests.map(\.subtitle) == [
                "1 overdue · 2 due today", "3 overdue", "3 overdue", "3 overdue · 1 due today", "4 overdue",
                "4 overdue", "4 overdue",
            ])
        #expect(digests[0].title == "Morning digest")
        #expect(digests[0].body == "Handover waiting from Tue 10 Nov\nLate · Timed · Today")
        #expect(digests[3].body == "Handover waiting from Tue 10 Nov\nLate · Timed · Today")
    }

    @Test func noDigestOnAnEmptyDay() async throws {
        let (env, center, scheduler) = try make(on: [.morningDigest])
        // Written on Friday, so it waits from Monday; the task is due Tuesday.
        env.setNow("2026-11-13T17:00")
        try env.handovers.save(date: "2026-11-13", body: "Deploy went out")
        try env.tasks.create(TaskInput(title: "Report", dueDate: "2026-11-17"))
        try await scheduler.reschedule()
        var digests = await pending(.morningDigest, center)
        #expect(digests.first?.fireAt == local("2026-11-16T08:30"))
        #expect(digests.first?.subtitle == "")
        #expect(digests.first?.body == "Handover waiting from Fri 13 Nov")
        #expect(digests[1].subtitle == "1 due today")

        // Once dismissed on Monday, only the task is left to tell about.
        env.setNow("2026-11-16T07:00")
        try env.handovers.dismiss(date: "2026-11-13")
        try await scheduler.reschedule()
        digests = await pending(.morningDigest, center)
        #expect(digests.first?.fireAt == local("2026-11-17T08:30"))
        #expect(digests.first?.body == "Report")
    }

    @Test func handoverReminderComesMondayToFridayWhileThatDaysHandoverIsEmpty() async throws {
        let (env, center, scheduler) = try make(on: [.handoverReminder])
        try await scheduler.reschedule()
        #expect(
            await pending(.handoverReminder, center).map(\.fireAt)
                == [11, 12, 13, 16, 17].map { local("2026-11-\($0)T16:45") })

        try env.handovers.save(date: "2026-11-11", body: "Done")
        try await scheduler.reschedule()
        #expect(await pending(.handoverReminder, center).first?.fireAt == local("2026-11-12T16:45"))

        // Clearing it deletes it: the reminder is back.
        try env.handovers.save(date: "2026-11-11", body: "")
        try await scheduler.reschedule()
        #expect(await pending(.handoverReminder, center).first?.fireAt == local("2026-11-11T16:45"))
    }

    @Test func sevenDaysAreScheduledAfterTodaysTimeHasPassed() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-11T08:30")
        try env.tasks.create(TaskInput(title: "Late", dueDate: "2026-11-10"))
        try await scheduler.reschedule()
        #expect(
            await pending(.morningDigest, center).map(\.fireAt) == (12...18).map { local("2026-11-\($0)T08:30") })
    }

    @Test func finishingTheLastTaskAndWritingTheHandoverClearDeliveredOnes() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-11T17:00")
        let first = try env.tasks.create(TaskInput(title: "a", dueDate: "2026-11-11"))
        let last = try env.tasks.create(TaskInput(title: "b", dueDate: "2026-11-11"))
        let digest = try id(.morningDigest, "2026-11-11")
        let reminder = try id(.handoverReminder, "2026-11-11")
        let yesterdays = try id(.morningDigest, "2026-11-10")
        for identifier in [digest, reminder, yesterdays, "someone-else"] { await center.addDelivered(identifier) }

        _ = try env.tasks.complete(id: first.id)
        try await scheduler.reschedule()
        #expect(await center.delivered == [digest, reminder, "someone-else"])
        #expect(await pending(.morningDigest, center).count == 7)

        _ = try env.tasks.complete(id: last.id)
        try await scheduler.reschedule()
        #expect(await center.delivered == [reminder, "someone-else"])
        #expect(await pending(.morningDigest, center).isEmpty)

        try env.handovers.save(date: "2026-11-11", body: "Done")
        try await scheduler.reschedule()
        #expect(await center.delivered == ["someone-else"])
    }

    @Test func aHandoverArrivingBySyncUpdatesBoth() async throws {
        let h = try SyncHarness(now: "2026-11-11T07:00")
        for kind in DailyNotification.allCases { try turn(kind, on: true, h.env) }
        let center = FakeNotificationCenter()
        let scheduler = scheduler(h.env, center)
        try await h.sync.syncOnce()
        try await scheduler.reschedule()
        let reminder = try id(.handoverReminder, "2026-11-11")
        #expect(await center.pendingDaily[reminder] != nil)
        #expect(await pending(.morningDigest, center).isEmpty)

        await h.server.put(handover("2026-11-11"))
        try await h.sync.syncOnce()
        try await scheduler.reschedule()
        #expect(await center.pendingDaily[reminder] == nil)
        #expect(await pending(.handoverReminder, center).count == 4)
        let digest = await center.pendingDaily[try id(.morningDigest, "2026-11-12")]
        #expect(digest?.body == "Handover waiting from Wed 11 Nov")
    }

    @Test func remindersMakeRoomOnlyWhileADailyNotificationIsOn() async throws {
        let (env, center, scheduler) = try make(on: [])
        try env.tasks.create(TaskInput(title: "Late", dueDate: "2026-11-10"))
        for t in 0..<7 {
            let reminders = (0..<10).map { r in
                ReminderInput.at(local("2026-11-12T00:00").adding(minutes: t * 10 + r).description)
            }
            try env.tasks.create(TaskInput(title: "t\(t)"), reminders: reminders)
        }
        try await scheduler.reschedule()
        #expect(await center.pending.count == 60)
        #expect(await center.pendingDaily.isEmpty)

        for kind in DailyNotification.allCases {
            try turn(kind, on: true, env)
            try await scheduler.reschedule()
            #expect(await center.pending.count == 50)
            #expect(await center.pending.values.map(\.fireAt).max() == local("2026-11-12T00:49"))
        }
        #expect(await center.pendingDaily.count == 12)
        #expect(await center.pendingIdentifiers().count <= 64)

        // Off again: its scheduled and delivered notifications go, and the reminders get their room back.
        let digest = try id(.morningDigest, "2026-11-11")
        let reminder = try id(.handoverReminder, "2026-11-11")
        await center.addDelivered(digest)
        await center.addDelivered(reminder)
        try turn(.morningDigest, on: false, env)
        try await scheduler.reschedule()
        #expect(await pending(.morningDigest, center).isEmpty)
        #expect(await pending(.handoverReminder, center).count == 5)
        #expect(await center.delivered == [reminder])
        try turn(.handoverReminder, on: false, env)
        try await scheduler.reschedule()
        #expect(await center.pending.count == 60)
        #expect(await center.pendingDaily.isEmpty)
        #expect(await center.delivered.isEmpty)
        #expect(await center.badge == 1)
    }

    @Test func theTimeIsWallClockTimeInAnyTimeZoneAndAcrossAClockChange() async throws {
        // New Zealand's clocks go forward on Sunday 2026-09-27.
        let (env, center, scheduler) = try make(now: "2026-09-25T07:00", on: [.morningDigest])
        try env.tasks.create(TaskInput(title: "Late", dueDate: "2026-09-24"))
        try await scheduler.reschedule()
        let digests = await pending(.morningDigest, center)
        #expect(digests.count == 7)
        for digest in digests {
            let trigger = UserNotificationCenterClient.makeTrigger(at: digest.fireAt)
            #expect(trigger.dateComponents.hour == 8 && trigger.dateComponents.minute == 30)
            #expect(trigger.dateComponents.day == digest.fireAt.date.day)
            // Without a zone iOS reads them on the clock the iPhone has when the time comes.
            #expect(trigger.dateComponents.timeZone == nil && trigger.dateComponents.calendar == nil)
            #expect(!trigger.repeats)
        }
    }

    @Test func contentLeavesTheBadgeAloneAndHasNoButtons() async throws {
        let (_, center, scheduler) = try make(on: [.handoverReminder])
        try await scheduler.reschedule()
        let request = try #require(await pending(.handoverReminder, center).first)
        let content = UserNotificationCenterClient.makeContent(for: request)
        #expect(content.title == "Write today's handover")
        #expect(content.body == "What should tomorrow know?")
        #expect(content.badge == nil)
        #expect(content.categoryIdentifier == "")
        #expect(content.userInfo[NotificationScheduler.dailyKey] as? String == "handoverReminder")
        #expect(content.userInfo[NotificationScheduler.taskKey] == nil)
    }

    /// A pass that read the store before a change must not put back what the change removed.
    @Test func overlappingPassesEndWithTheLatestState() async throws {
        let (env, _, _) = try make(on: [.handoverReminder])
        let center = PausingNotificationCenter()
        let scheduler = scheduler(env, center)
        let stale = Task { try await scheduler.reschedule() }
        while await !center.isPaused { await Task.yield() }
        try env.handovers.save(date: "2026-11-11", body: "Done")
        let current = Task { try await scheduler.reschedule() }
        // Time for the second pass to overtake, if it could.
        try await Task.sleep(for: .milliseconds(50))
        await center.resume()
        _ = try await (stale.value, current.value)
        #expect(await center.inner.pendingDaily[try id(.handoverReminder, "2026-11-11")] == nil)
        #expect(await center.inner.pendingDaily.count == 4)
    }
}

/// Holds the first daily notification added until `resume()`.
private actor PausingNotificationCenter: NotificationCenterClient {
    let inner = FakeNotificationCenter()
    private var gate: CheckedContinuation<Void, Never>?
    private var hasPaused = false

    var isPaused: Bool { gate != nil }

    func resume() {
        gate?.resume()
        gate = nil
    }

    func add(_ notification: DailyNotificationRequest) async throws {
        if !hasPaused {
            hasPaused = true
            await withCheckedContinuation { gate = $0 }
        }
        try await inner.add(notification)
    }

    func requestAuthorization() async throws -> Bool { true }
    func pendingIdentifiers() async -> [String] { await inner.pendingIdentifiers() }
    func deliveredIdentifiers() async -> [String] { await inner.deliveredIdentifiers() }
    func add(_ notification: ReminderNotification) async throws { try await inner.add(notification) }
    func removePending(_ identifiers: [String]) async { await inner.removePending(identifiers) }
    func removeDelivered(_ identifiers: [String]) async { await inner.removeDelivered(identifiers) }
    func setBadgeCount(_ count: Int) async throws { try await inner.setBadgeCount(count) }
}
