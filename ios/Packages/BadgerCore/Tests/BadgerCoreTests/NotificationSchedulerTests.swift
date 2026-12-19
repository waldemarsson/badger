import BadgerCloudKit
import Foundation
import Testing

@testable import BadgerCore

/// An in-memory notification center.
actor FakeNotificationCenter: NotificationCenterClient {
    private(set) var pending: [String: ReminderNotification] = [:]
    private(set) var badge: Int?

    func addForeign(_ identifier: String) {
        pending[identifier] = ReminderNotification(
            identifier: identifier, title: "", body: "", fireAt: local("2030-01-01T00:00"), taskSyncId: "",
            reminderSyncId: "")
    }

    func pendingIdentifiers() async -> [String] { Array(pending.keys) }

    func add(_ notification: ReminderNotification) async throws {
        pending[notification.identifier] = notification
    }

    func removePending(_ identifiers: [String]) async {
        for id in identifiers { pending[id] = nil }
    }

    func setBadgeCount(_ count: Int) async throws {
        badge = count
    }
}

struct NotificationSchedulerTests {
    private func make(now: String = "2026-11-09T10:00") throws -> (Env, FakeNotificationCenter, NotificationScheduler) {
        let env = try Env(now: now)
        let center = FakeNotificationCenter()
        return (env, center, NotificationScheduler(tasks: env.tasks, center: center, clock: env.clock))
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

    @Test func requestCarriesTaskAndTime() async throws {
        let (env, center, scheduler) = try make()
        let task = try env.tasks.create(
            TaskInput(title: "Call Ana", dueDate: "2026-11-10", dueTime: "14:00"), reminders: [.offset(15)])
        try await scheduler.reschedule()
        let request = try #require(await center.pending[id(task.reminders[0])])
        #expect(request.title == "Call Ana")
        #expect(request.body == "Due Today 14:00")
        #expect(request.fireAt == local("2026-11-10T13:45"))
        #expect(request.taskSyncId == task.syncId)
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
        let scheduler = NotificationScheduler(tasks: h.env.tasks, center: center, clock: h.env.clock)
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

    @Test func doneActionCompletesTheTask() async throws {
        let (env, center, scheduler) = try make()
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-10"), reminders: [.offset(0)])
        try await scheduler.reschedule()
        try await scheduler.handle(.done, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        #expect(try env.tasks.task(id: task.id).done)
        #expect(await center.pending.isEmpty)
    }

    @Test(arguments: [(NotificationAction.snooze15, "2026-11-09T10:15"), (.snooze60, "2026-11-09T11:00")])
    func snoozeActionsMoveTheReminder(action: NotificationAction, expected: String) async throws {
        let (env, center, scheduler) = try make(now: "2026-11-09T09:00")
        let task = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-12"), reminders: [.at("2026-11-09T10:00")])
        env.setNow("2026-11-09T10:00")
        try env.tasks.fireDueReminders()
        try await scheduler.reschedule()
        #expect(await center.badge == 1)
        try await scheduler.handle(action, taskSyncId: task.syncId, reminderSyncId: task.reminders[0].syncId)
        let reminder = try #require(try env.tasks.task(id: task.id).reminders.first)
        #expect(reminder.state == .pending)
        #expect(reminder.fireAt == local(expected).description)
        #expect(await center.pending[id(reminder)]?.fireAt == local(expected))
        #expect(await center.badge == 0)
    }

    @Test func actionsOnDeletedItemsAreIgnored() async throws {
        let (_, center, scheduler) = try make()
        try await scheduler.handle(.done, taskSyncId: "gone", reminderSyncId: "gone")
        try await scheduler.handle(.snooze15, taskSyncId: "gone", reminderSyncId: "gone")
        #expect(await center.pending.isEmpty)
    }
}
