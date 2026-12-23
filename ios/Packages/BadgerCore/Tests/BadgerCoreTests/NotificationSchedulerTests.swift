import BadgerCloudKit
import Foundation
import Testing
import UserNotifications

@testable import BadgerCore

/// An in-memory notification center.
actor FakeNotificationCenter: NotificationCenterClient {
    private(set) var pending: [String: ReminderNotification] = [:]
    private(set) var pendingDaily: [String: DailyNotificationRequest] = [:]
    private(set) var delivered: Set<String> = []
    private(set) var badge: Int?
    private(set) var authorizationRequests = 0
    /// What the user answers when asked for permission.
    var allowed = true

    func setAllowed(_ allowed: Bool) { self.allowed = allowed }

    func requestAuthorization() async throws -> Bool {
        authorizationRequests += 1
        return allowed
    }

    func addForeign(_ identifier: String) {
        pending[identifier] = ReminderNotification(
            identifier: identifier, title: "", subtitle: "", body: "", fireAt: local("2030-01-01T00:00"),
            taskSyncId: "", reminderSyncId: "", category: .early, threadIdentifier: "", badge: 0)
    }

    func addDelivered(_ identifier: String) {
        delivered.insert(identifier)
    }

    func pendingIdentifiers() async -> [String] { Array(pending.keys) + Array(pendingDaily.keys) }

    func deliveredIdentifiers() async -> [String] { Array(delivered) }

    func add(_ notification: ReminderNotification) async throws {
        pending[notification.identifier] = notification
    }

    func add(_ notification: DailyNotificationRequest) async throws {
        pendingDaily[notification.identifier] = notification
    }

    func removePending(_ identifiers: [String]) async {
        for id in identifiers {
            pending[id] = nil
            pendingDaily[id] = nil
        }
    }

    func removeDelivered(_ identifiers: [String]) async {
        for id in identifiers { delivered.remove(id) }
    }

    func setBadgeCount(_ count: Int) async throws {
        badge = count
    }
}

struct NotificationSchedulerTests {
    private func make(now: String = "2026-11-09T10:00") throws -> (Env, FakeNotificationCenter, NotificationScheduler) {
        let env = try Env(now: now)
        let center = FakeNotificationCenter()
        let notes = NoteRepository(database: env.database, clock: env.clock)
        return (
            env, center,
            NotificationScheduler(
                tasks: env.tasks, notes: notes, handovers: env.handovers, settings: env.settings, center: center,
                clock: env.clock)
        )
    }

    private func id(_ reminder: ReminderItem) -> String {
        NotificationScheduler.identifier(reminderSyncId: reminder.syncId)
    }

    @Test func schedulesOnlyThe60SoonestOfMoreThan64() async throws {
        let (env, center, scheduler) = try make()
        var all: [ReminderItem] = []
        for t in 0..<7 {
            let reminders = (0..<10).map { r in
                ReminderInput.at(local("2026-11-10T00:00").adding(minutes: t * 10 + r).description)
            }
            all += try env.tasks.create(TaskInput(title: "t\(t)"), reminders: reminders).reminders
        }
        #expect(all.count == 70)
        let scheduled = try await scheduler.reschedule()
        #expect(scheduled.count == 60)
        let soonest = all.sorted { ($0.fireAt ?? "", $0.id) < ($1.fireAt ?? "", $1.id) }.prefix(60)
        #expect(Set(await center.pending.keys) == Set(soonest.map(id)))
        #expect(scheduled.first?.fireAt == local("2026-11-10T00:00"))
        #expect(scheduled.last?.fireAt == local("2026-11-10T00:59"))
    }

    @Test func requestCarriesRichContextCategoryThreadAndContentPayload() async throws {
        let (env, center, scheduler) = try make()
        let notes = NoteRepository(database: env.database, clock: env.clock)
        let linked = try notes.createTitled("Checkout redesign notes", body: "Details")
        let task = try env.tasks.create(
            TaskInput(
                title: "Call Ana", notes: "\n  Ask about launch date  \n\n  Share timeline  \n  Extra line",
                dueDate: "2026-11-10", dueTime: "14:00"),
            reminders: [.offset(15)])
        try await env.database.writer.write { db in
            try db.execute(sql: "UPDATE tasks SET NoteSyncId = ? WHERE id = ?", arguments: [linked.syncId, task.id])
        }
        try await scheduler.reschedule()
        let request = try #require(await center.pending[id(task.reminders[0])])
        #expect(request.title == "Call Ana")
        #expect(request.subtitle == "15 min before · Due Today 14:00")
        #expect(request.body == "Ask about launch date\nShare timeline…\nNote: Checkout redesign notes")
        #expect(request.fireAt == local("2026-11-10T13:45"))
        #expect(request.taskSyncId == task.syncId)
        #expect(request.category == .early)
        #expect(request.threadIdentifier == task.syncId)
        #expect(request.badge == 1)

        let content = UserNotificationCenterClient.makeContent(for: request)
        #expect(content.title == "Call Ana")
        #expect(content.subtitle == "15 min before · Due Today 14:00")
        #expect(content.body == request.body)
        #expect(content.categoryIdentifier == NotificationCategory.early.rawValue)
        #expect(content.threadIdentifier == task.syncId)
        #expect(content.badge == NSNumber(value: 1))
        #expect(content.interruptionLevel == .active)
        #expect(content.userInfo[NotificationScheduler.taskKey] as? String == task.syncId)
        #expect(content.userInfo[NotificationScheduler.reminderKey] as? String == task.reminders[0].syncId)
    }

    @Test func registersTwoCategoriesWithIconsAndCustomDismiss() {
        let categories = UserNotificationCenterClient.categories()
        #expect(categories.count == 2)
        let byId = Dictionary(uniqueKeysWithValues: categories.map { ($0.identifier, $0) })

        let early = byId[NotificationCategory.early.rawValue]
        #expect(early?.options.contains(.customDismissAction) == true)
        #expect(
            early?.actions.map(\.identifier) == [
                NotificationAction.done.rawValue, NotificationAction.snooze20.rawValue,
                NotificationAction.snooze60.rawValue, NotificationAction.snoozeTomorrow.rawValue,
            ])
        #expect(
            early?.actions.map(\.title) == [
                "Done", "Snooze 20 min", "Snooze 1 hour", "Snooze Tomorrow 09:00",
            ])

        let due = byId[NotificationCategory.due.rawValue]
        #expect(due?.options.contains(.customDismissAction) == true)
        #expect(
            due?.actions.map(\.identifier) == [
                NotificationAction.done.rawValue, NotificationAction.snooze20.rawValue,
                NotificationAction.snooze60.rawValue, NotificationAction.moveTomorrow.rawValue,
            ])
        #expect(
            due?.actions.map(\.title) == [
                "Done", "Snooze 20 min", "Snooze 1 hour", "Move to tomorrow",
            ])
        #expect(NotificationAction.done.systemImage == "checkmark.circle")
        #expect(NotificationAction.snooze20.systemImage == "clock")
        #expect(NotificationAction.snooze60.systemImage == "clock")
        #expect(NotificationAction.snoozeTomorrow.systemImage == "sunrise")
        #expect(NotificationAction.moveTomorrow.systemImage == "sunrise")
        #expect(NotificationAction(actionIdentifier: UNNotificationDismissActionIdentifier) == .dismiss)
        #expect(NotificationAction(actionIdentifier: "badger.snooze15") == .snooze15)
    }

    @Test func categorySelectionMatchesCanRescheduleReminder() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T10:00")
        let earlyTask = try env.tasks.create(
            TaskInput(title: "Early", dueDate: "2026-11-10", dueTime: "14:00"), reminders: [.offset(60)])
        let atDueTask = try env.tasks.create(
            TaskInput(title: "AtDue", dueDate: "2026-11-10", dueTime: "14:00"), reminders: [.offset(0)])
        let customFuture = try env.tasks.create(
            TaskInput(title: "CustomFuture", dueDate: "2026-11-10", dueTime: "14:00"),
            reminders: [.at("2026-11-09T12:00")])
        let customOverdue = try env.tasks.create(
            TaskInput(title: "CustomOverdue", dueDate: "2026-11-09", dueTime: "12:00"),
            reminders: [.at("2026-11-09T13:00")])
        let undated = try env.tasks.create(
            TaskInput(title: "Undated"), reminders: [.at("2026-11-09T12:00")])
        try await scheduler.reschedule()

        #expect(await center.pending[id(earlyTask.reminders[0])]?.category == .early)
        #expect(await center.pending[id(atDueTask.reminders[0])]?.category == .due)
        #expect(await center.pending[id(customFuture.reminders[0])]?.category == .early)
        #expect(await center.pending[id(customOverdue.reminders[0])]?.category == .due)
        #expect(await center.pending[id(undated.reminders[0])]?.category == .early)
    }

    @Test func subtitleAndBodyCoverScheduleSnoozeRepeatAndUnicodeTruncation() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T10:00")
        let dateOnlyDaily = try env.tasks.create(
            TaskInput(title: "Standup", dueDate: "2026-11-10", repeatRule: "daily"), reminders: [.offset(0)])
        let dateOnlyWeekdays = try env.tasks.create(
            TaskInput(title: "Review", dueDate: "2026-11-10", repeatRule: "weekdays"), reminders: [.offset(60)])
        let weekly = try env.tasks.create(
            TaskInput(title: "Sync", dueDate: "2026-11-16", repeatRule: "weekly", weekdays: [1, 4]),
            reminders: [.at("2026-11-10T10:00")])
        let monthly = try env.tasks.create(
            TaskInput(title: "Rent", dueDate: "2026-11-10", dueTime: "14:00", repeatRule: "monthly", monthDay: 10),
            reminders: [.offset(0)])
        let undated = try env.tasks.create(
            TaskInput(title: "Undated", notes: "   \n  "), reminders: [.at("2026-11-09T12:00")])
        let overdueTimed = try env.tasks.create(
            TaskInput(title: "Late", dueDate: "2026-11-08", dueTime: "14:00"), reminders: [.offset(0)])
        try env.tasks.snoozeReminder(id: overdueTimed.reminders[0].id, until: local("2026-11-09T12:00"))
        try env.tasks.snoozeReminder(id: undated.reminders[0].id, until: local("2026-11-09T13:00"))

        try await scheduler.reschedule()
        #expect(await center.pending[id(dateOnlyDaily.reminders[0])]?.subtitle == "Due Today · Daily")
        #expect(
            await center.pending[id(dateOnlyWeekdays.reminders[0])]?.subtitle == "1 hour before · Due Today · Weekdays")
        #expect(await center.pending[id(weekly.reminders[0])]?.subtitle == "Due Mon 16 Nov · Weekly")
        #expect(await center.pending[id(monthly.reminders[0])]?.subtitle == "Due Today 14:00 · Monthly")
        #expect(await center.pending[id(undated.reminders[0])]?.subtitle == "Snoozed")
        #expect(await center.pending[id(undated.reminders[0])]?.body == "")
        #expect(await center.pending[id(overdueTimed.reminders[0])]?.subtitle == "Snoozed · Due Yesterday 14:00")

        // Unlinked/deleted noteSyncId omits the Note line; undated non-snoozed custom says "Reminder".
        let dangling = try env.tasks.create(
            TaskInput(title: "Dangling"), reminders: [.at("2026-11-09T14:00")])
        try await env.database.writer.write { db in
            try db.execute(sql: "UPDATE tasks SET NoteSyncId = 'missing-note' WHERE id = ?", arguments: [dangling.id])
        }
        try await scheduler.reschedule()
        #expect(await center.pending[id(dangling.reminders[0])]?.subtitle == "Reminder")
        #expect(await center.pending[id(dangling.reminders[0])]?.body == "")

        // Multi-byte emoji/CJK truncation respects Character count (<= 160 including ellipsis).
        let emojiLine = String(repeating: "🚀", count: 170)
        let truncated = NotificationScheduler.formatBody(notes: "\n \(emojiLine) \n", noteTitle: "日本語メモ")
        let lines = truncated.components(separatedBy: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].count == 160)
        #expect(lines[0].hasSuffix("…"))
        #expect(lines[1] == "Note: 日本語メモ")

        // Exactly 160 chars across the first 2 lines with a 3rd line still caps at 160 including ellipsis.
        let exact160WithMore =
            String(repeating: "a", count: 80) + "\n" + String(repeating: "b", count: 79) + "\nthird"
        let exactTruncated = NotificationScheduler.formatBody(notes: exact160WithMore, noteTitle: nil)
        #expect(exactTruncated.count == 160)
        #expect(exactTruncated.hasSuffix("…"))
    }

    @Test func projectedBadgeAccountsForSnoozeExpiryAndGroupsMultipleRemindersOnce() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T09:00")
        let overdueSnoozed = try env.tasks.create(
            TaskInput(title: "Snoozed", dueDate: "2026-11-08", dueTime: "09:00"),
            reminders: [.offset(0)])
        try env.tasks.snoozeReminder(id: overdueSnoozed.reminders[0].id, until: local("2026-11-09T12:00"))
        let doubleReminder = try env.tasks.create(
            TaskInput(title: "Double", dueDate: "2026-11-10", dueTime: "10:00"),
            reminders: [.at("2026-11-09T09:30"), .at("2026-11-09T10:00")])
        try await scheduler.reschedule()

        let first = try #require(await center.pending[id(doubleReminder.reminders[0])])
        let second = try #require(await center.pending[id(doubleReminder.reminders[1])])
        let snoozedNotif = try #require(await center.pending[id(overdueSnoozed.reminders[0])])
        #expect(first.threadIdentifier == doubleReminder.syncId)
        #expect(second.threadIdentifier == doubleReminder.syncId)
        #expect(first.badge == 1)
        #expect(second.badge == 1)
        #expect(snoozedNotif.badge == 2)
    }

    @Test func rescheduleClearsStaleDeliveredNotificationsAndKeepsValidAndForeign() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T09:00")
        let sentTask = try env.tasks.create(
            TaskInput(title: "Sent", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T09:30")])
        let duePendingTask = try env.tasks.create(
            TaskInput(title: "DuePending", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T10:00")])
        let completedTask = try env.tasks.create(
            TaskInput(title: "Completed", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T09:30")])
        let dismissedTask = try env.tasks.create(
            TaskInput(title: "Dismissed", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T09:30")])
        let snoozedTask = try env.tasks.create(
            TaskInput(title: "Snoozed", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T09:30")])
        let deletedTask = try env.tasks.create(
            TaskInput(title: "Deleted", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T09:30")])
        let deletedReminderId = id(deletedTask.reminders[0])

        env.setNow("2026-11-09T09:30")
        try env.tasks.fireDueReminders()
        _ = try env.tasks.complete(id: completedTask.id)
        try env.tasks.dismissReminder(id: dismissedTask.reminders[0].id)
        try env.tasks.snoozeReminder(id: snoozedTask.reminders[0].id, until: local("2026-11-09T15:00"))
        try env.tasks.delete(id: deletedTask.id)

        // Advance to 10:00 WITHOUT firing due reminders, so duePendingTask is still pending with fireAt <= now.
        env.setNow("2026-11-09T10:00")
        let keepSent = id(sentTask.reminders[0])
        let keepDuePending = id(duePendingTask.reminders[0])
        let foreign = "com.example.other"
        for identifier in [
            keepSent, keepDuePending, id(completedTask.reminders[0]), id(dismissedTask.reminders[0]),
            id(snoozedTask.reminders[0]), deletedReminderId, foreign,
        ] {
            await center.addDelivered(identifier)
        }

        try await scheduler.reschedule()
        #expect(await center.delivered == Set([keepSent, keepDuePending, foreign]))
    }

    @Test func cancelsOnCompleteDismissDeleteAndPastTimes() async throws {
        let (env, center, scheduler) = try make()
        let a = try env.tasks.create(TaskInput(title: "a", dueDate: "2026-11-10"), reminders: [.offset(0)])
        let b = try env.tasks.create(TaskInput(title: "b", dueDate: "2026-11-10"), reminders: [.offset(0)])
        let c = try env.tasks.create(TaskInput(title: "c", dueDate: "2026-11-10"), reminders: [.offset(0)])
        let d = try env.tasks.create(TaskInput(title: "d"), reminders: [.at("2026-11-09T11:00")])
        await center.addForeign("someone-else")
        try await scheduler.reschedule()
        #expect(await center.pending.count == 5)

        _ = try env.tasks.complete(id: a.id)
        try env.tasks.dismissReminder(id: b.reminders[0].id)
        try env.tasks.delete(id: c.id)
        env.setNow("2026-11-09T11:00")
        try await scheduler.reschedule()
        #expect(Set(await center.pending.keys) == ["someone-else"])
        _ = d
    }

    @Test func snoozeMovesTheRequest() async throws {
        let (env, center, scheduler) = try make()
        let task = try env.tasks.create(TaskInput(title: "x"), reminders: [.at("2026-11-09T12:00")])
        try await scheduler.reschedule()
        try env.tasks.snoozeReminder(id: task.reminders[0].id, until: local("2026-11-09T15:30"))
        try await scheduler.reschedule()
        #expect(await center.pending[id(task.reminders[0])]?.fireAt == local("2026-11-09T15:30"))
        #expect(await center.pending.count == 1)
    }

    @Test func inboundSyncChangesAreRescheduled() async throws {
        let h = try SyncHarness()
        let center = FakeNotificationCenter()
        let scheduler = NotificationScheduler(
            tasks: h.env.tasks, handovers: h.env.handovers, settings: h.env.settings, center: center,
            clock: h.env.clock)
        await h.server.put(macTask("t1", title: "Mac", utc: "2026-11-01T00:00:00.000Z", dueDate: "2026-11-12"))
        await h.server.put(macReminder("r1", task: "t1", utc: "2026-11-01T00:00:00.000Z"))
        try await h.sync.syncOnce()
        try h.env.tasks.fireDueReminders()
        try await scheduler.reschedule()
        #expect(await center.pending[NotificationScheduler.identifier(reminderSyncId: "r1")] != nil)

        await h.server.remove(RecordRef(type: .task, name: "t1"))
        try await h.sync.syncOnce()
        try await scheduler.reschedule()
        #expect(await center.pending.isEmpty)
    }

    @Test func badgeCountsOverdueAndSentReminders() async throws {
        let (env, center, scheduler) = try make()
        _ = try env.tasks.create(TaskInput(title: "overdue", dueDate: "2026-11-08"))
        let sent = try env.tasks.create(
            TaskInput(title: "sent", dueDate: "2026-11-20"), reminders: [.at("2026-11-09T10:30")])
        _ = try env.tasks.create(TaskInput(title: "later", dueDate: "2026-11-20"))
        try await scheduler.reschedule()
        #expect(await center.badge == 1)
        env.setNow("2026-11-09T10:30")
        try env.tasks.fireDueReminders()
        try await scheduler.reschedule()
        #expect(await center.badge == 2)
        try env.tasks.dismissReminder(id: sent.reminders[0].id)
        try await scheduler.reschedule()
        #expect(await center.badge == 1)
    }

    @Test func badgePausesWhileOverdueTaskIsSnoozedAndRestoresOnExpiryOrDismiss() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T09:00")
        let overdue = try env.tasks.create(
            TaskInput(title: "Late invoice", dueDate: "2026-11-08", dueTime: "09:00"),
            reminders: [.offset(0), .at("2026-11-09T11:00")])
        let atDue = try #require(overdue.reminders.first { $0.offsetMinutes == 0 })
        let extra = try #require(overdue.reminders.first { $0.at != nil })
        try await scheduler.reschedule()
        #expect(await center.badge == 1)

        // Snoozing drops the badge while the task stays overdue.
        try await scheduler.handle(.snooze60, taskSyncId: overdue.syncId, reminderSyncId: atDue.syncId)
        #expect(await center.badge == 0)
        #expect(try env.tasks.task(id: overdue.id).dueDate == "2026-11-08")

        // When the snooze expires (<= now), the badge returns immediately.
        env.setNow("2026-11-09T10:00")
        try await scheduler.reschedule()
        #expect(await center.badge == 1)

        // Snoozing again clears it until the second reminder fires.
        try env.tasks.snoozeReminder(id: atDue.id, until: local("2026-11-09T12:00"))
        try await scheduler.reschedule()
        #expect(await center.badge == 0)

        env.setNow("2026-11-09T11:00")
        try env.tasks.fireDueReminders()
        try await scheduler.reschedule()
        #expect(await center.badge == 1)

        // Dismissing the second reminder pauses the badge again while the first snooze is still future.
        try env.tasks.dismissReminder(id: extra.id)
        try await scheduler.reschedule()
        #expect(await center.badge == 0)

        // Dismissing the snoozed reminder restores the overdue badge.
        try env.tasks.dismissReminder(id: atDue.id)
        try await scheduler.reschedule()
        #expect(await center.badge == 1)
    }

    @Test func doneActionCompletesTheTaskAndClearsDelivered() async throws {
        let (env, center, scheduler) = try make()
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-10"), reminders: [.offset(0)])
        let repeating = try env.tasks.create(
            TaskInput(title: "daily", dueDate: "2026-11-09", dueTime: "10:00", repeatRule: "daily"),
            reminders: [.offset(0)])
        await center.addDelivered(id(repeating.reminders[0]))
        try await scheduler.reschedule()
        try await scheduler.handle(.done, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        try await scheduler.handle(.done, taskSyncId: repeating.syncId, reminderSyncId: repeating.reminders[0].syncId)
        #expect(try env.tasks.task(id: task.id).done)
        #expect(try env.tasks.task(id: repeating.id).dueDate == "2026-11-10")
        #expect(await !center.delivered.contains(id(repeating.reminders[0])))
    }

    @Test func moveTomorrowReschedulesTaskAndClearsDelivered() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T10:00")
        let task = try env.tasks.create(
            TaskInput(title: "Ship", dueDate: "2026-11-09", dueTime: "10:00"), reminders: [.offset(0)])
        try env.tasks.fireDueReminders()
        await center.addDelivered(id(task.reminders[0]))
        try await scheduler.handle(.moveTomorrow, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        let updated = try env.tasks.task(id: task.id)
        #expect(updated.dueDate == "2026-11-10")
        #expect(updated.dueTime == "10:00")
        #expect(updated.reminders[0].state == .pending)
        #expect(await !center.delivered.contains(id(task.reminders[0])))
        #expect(await center.pending[id(task.reminders[0])]?.fireAt == local("2026-11-10T10:00"))
    }

    @Test(arguments: [
        (NotificationAction.snooze15, "2026-11-09T10:15"),
        (.snooze20, "2026-11-09T10:20"),
        (.snooze60, "2026-11-09T11:00"),
        (.snoozeTomorrow, "2026-11-10T09:00"),
    ])
    func snoozeActionsMoveTheReminder(action: NotificationAction, expected: String) async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T09:00")
        let task = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T10:00")])
        env.setNow("2026-11-09T10:00")
        try env.tasks.fireDueReminders()
        await center.addDelivered(id(task.reminders[0]))
        try await scheduler.reschedule()
        #expect(await center.badge == 1)
        try await scheduler.handle(action, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        let reminder = try #require(try env.tasks.task(id: task.id).reminders.first)
        #expect(reminder.state == .pending)
        #expect(reminder.fireAt == local(expected).description)
        #expect(await center.pending[id(reminder)]?.fireAt == local(expected))
        #expect(await !center.delivered.contains(id(reminder)))
        #expect(await center.badge == 0)
    }

    @Test func dismissMarksSentOrDuePendingAndPreservesFutureSnooze() async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T09:00")
        let sentTask = try env.tasks.create(
            TaskInput(title: "Sent", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T10:00")])
        let duePendingTask = try env.tasks.create(
            TaskInput(title: "DuePending", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T10:00")])
        let snoozedFutureTask = try env.tasks.create(
            TaskInput(title: "Future", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T10:00")])

        env.setNow("2026-11-09T10:00")
        // Only mark sentTask as sent by dismissing it after fireDueReminders vs leaving duePending pending.
        try env.tasks.snoozeReminder(id: snoozedFutureTask.reminders[0].id, until: local("2026-11-09T12:00"))
        await center.addDelivered(id(sentTask.reminders[0]))
        await center.addDelivered(id(duePendingTask.reminders[0]))

        // Dismiss duePendingTask while still pending with fireAt <= now.
        try await scheduler.handle(
            .dismiss, taskSyncId: duePendingTask.syncId, reminderSyncId: duePendingTask.reminders[0].syncId)
        #expect(try env.tasks.task(id: duePendingTask.id).reminders[0].state == .dismissed)
        #expect(await !center.delivered.contains(id(duePendingTask.reminders[0])))

        // Fire sentTask then dismiss it.
        try env.tasks.fireDueReminders()
        try await scheduler.handle(.dismiss, taskSyncId: sentTask.syncId, reminderSyncId: sentTask.reminders[0].syncId)
        #expect(try env.tasks.task(id: sentTask.id).reminders[0].state == .dismissed)
        #expect(await !center.delivered.contains(id(sentTask.reminders[0])))

        // Swiping away an old delivered banner for a reminder already snoozed to the future is a no-op.
        try await scheduler.handle(
            .dismiss, taskSyncId: snoozedFutureTask.syncId, reminderSyncId: snoozedFutureTask.reminders[0].syncId)
        let kept = try #require(try env.tasks.task(id: snoozedFutureTask.id).reminders.first)
        #expect(kept.state == .pending)
        #expect(kept.fireAt == local("2026-11-09T12:00").description)
    }

    @Test func actionsOnDeletedItemsAreIgnored() async throws {
        let (_, center, scheduler) = try make()
        for action in NotificationAction.allCases {
            try await scheduler.handle(action, taskSyncId: "gone", reminderSyncId: "gone")
        }
        #expect(await center.pending.isEmpty)
    }
}
