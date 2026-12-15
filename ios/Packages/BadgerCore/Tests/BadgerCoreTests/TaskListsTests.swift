import Foundation
import Testing

@testable import BadgerCore

/// Ported from `src/lib/tasks.ts`. Now is Wednesday 2026-11-11 10:00.
struct TaskListsTests {
    private let now = local("2026-11-11T10:00")

    private func task(
        _ id: Int64, due: String? = nil, time: String? = nil, done: Bool = false, completedAt: String? = nil,
        sent: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: "t\(id)", done: done, completedAt: completedAt, dueDate: due, dueTime: time,
            createdAt: "2026-11-01T00:00:00.000",
            reminders: sent ? [ReminderItem(id: id, taskId: id, offsetMinutes: 0, state: .sent)] : [])
    }

    @Test func groups() {
        #expect(TaskLists.group(of: task(1, due: "2026-11-10"), now: now) == .overdue)
        #expect(TaskLists.group(of: task(1, due: "2026-11-11"), now: now) == .today)
        #expect(TaskLists.group(of: task(1, due: "2026-11-12"), now: now) == .tomorrow)
        #expect(TaskLists.group(of: task(1, due: "2026-11-15"), now: now) == .week)
        #expect(TaskLists.group(of: task(1, due: "2026-11-16"), now: now) == .later)
        #expect(TaskLists.group(of: task(1), now: now) == .none)
        #expect(TaskLists.group(of: task(1, due: "2026-11-10", done: true), now: now) == .done)
        // On a Saturday, Sunday is tomorrow and "This week" is empty.
        #expect(TaskLists.group(of: task(1, due: "2026-11-16"), now: local("2026-11-14T10:00")) == .later)
    }

    @Test func groupedKeepsListOrderAndDropsEmptyGroups() {
        let tasks = [
            task(1, due: "2026-11-11"), task(2, due: "2026-11-11", time: "09:00"), task(3), task(4, due: "2026-11-01"),
        ]
        let grouped = TaskLists.grouped(tasks, now: now)
        #expect(grouped.map(\.group) == [.overdue, .today, .none])
        #expect(grouped[1].items.map(\.id) == [2, 1])
    }

    @Test func pastDueAndAttention() {
        #expect(TaskLists.isPastDue(task(1, due: "2026-11-11", time: "10:00"), now: now))
        #expect(!TaskLists.isPastDue(task(1, due: "2026-11-11", time: "10:01"), now: now))
        #expect(!TaskLists.isPastDue(task(1, due: "2026-11-11"), now: now))
        #expect(TaskLists.isPastDue(task(1, due: "2026-11-10"), now: now))
        #expect(TaskLists.needsAttention(task(1, due: "2026-11-20", sent: true), now: now))
        #expect(!TaskLists.needsAttention(task(1, due: "2026-11-10", done: true), now: now))
        let tasks = [task(1, due: "2026-11-10"), task(2, sent: true), task(3, due: "2026-11-11"), task(4)]
        #expect(TaskLists.attentionCount(tasks, now: now) == 2)
    }

    @Test func todayIncludesOverdueTodayAndSentReminders() {
        let tasks = [
            task(1, due: "2026-11-12"), task(2, due: "2026-11-20", sent: true), task(3, due: "2026-11-11"),
            task(4, due: "2026-11-09"), task(5, due: "2026-11-09", done: true),
        ]
        #expect(TaskLists.today(tasks, now: now).map(\.id) == [4, 3, 2])
    }

    @Test func scopesAndCounts() {
        let tasks = [
            task(1, due: "2026-11-10"), task(2, due: "2026-11-11", sent: true), task(3, due: "2026-11-12"),
            task(4, due: "2026-11-15"), task(5, due: "2026-11-16"), task(6), task(7, due: "2026-11-11", done: true),
        ]
        #expect(TaskLists.scoped(tasks, .all, now: now).count == 7)
        #expect(TaskLists.scoped(tasks, .today, now: now).map(\.id) == [1, 2])
        #expect(TaskLists.scoped(tasks, .tomorrow, now: now).map(\.id) == [3])
        #expect(TaskLists.scoped(tasks, .week, now: now).map(\.id) == [1, 2, 3, 4])
        let counts = TaskLists.scopeCounts(tasks, now: now)
        #expect(counts == TaskLists.ScopeCounts(all: 6, today: 2, tomorrow: 1, week: 4, attention: 2))
        #expect(counts[.week] == 4)
    }

    @Test func completedSplitsAtThisWeeksMonday() {
        let tasks = [
            task(1, done: true, completedAt: "2026-11-09T08:00:00.000"),
            task(2, done: true, completedAt: "2026-11-08T23:00:00.000"),
            task(3, done: true, completedAt: "2026-11-10T08:00:00.000"), task(4),
        ]
        let completed = TaskLists.completed(tasks, now: now)
        #expect(completed.thisWeek.map(\.id) == [3, 1])
        #expect(completed.older.map(\.id) == [2])
    }

    @Test func labels() {
        #expect(TaskLists.offsetLabel(0) == "At due time")
        #expect(TaskLists.offsetLabel(15) == "15 min before")
        #expect(TaskLists.offsetLabel(60) == "1 hour before")
        #expect(TaskLists.offsetLabel(2880) == "2 days before")
        #expect(TaskLists.offsetLabel(10080) == "1 week before")
        var t = task(1, due: "2026-11-11")
        t.repeatRule = "weekly"
        t.weekdays = [4, 1]
        #expect(TaskLists.repeatLabel(t) == "Weekly · Mon, Thu")
        t.repeatRule = "monthly"
        t.monthDay = 22
        #expect(TaskLists.repeatLabel(t) == "Monthly on the 22nd")
        t.monthDay = 11
        #expect(TaskLists.repeatLabel(t) == "Monthly on the 11th")
        #expect(TaskLists.formatDay("2026-11-25", now: now) == "Wed 25 Nov")
        #expect(TaskLists.formatDay("2027-01-01", now: now) == "Fri 1 Jan 2027")
        #expect(TaskLists.formatWhen("2026-11-12T09:00:00.000", now: now) == "Tomorrow 09:00")
        let next = task(1, due: "2026-11-12", time: "09:15")
        #expect(
            TaskLists.completionMessage(title: "Standup", after: next, now: now)
                == "“Standup” is next due Thu 12 Nov 09:15")
        #expect(TaskLists.completionMessage(title: "x", after: task(1, done: true), now: now) == "Completed “x”")
    }

    @Test func reminderPresets() {
        var t = task(1, due: "2026-11-12", time: "14:00")
        t.reminders = [ReminderItem(id: 1, taskId: 1, offsetMinutes: 15)]
        let presets = TaskLists.reminderPresets(t, now: now)
        #expect(presets.map(\.offset) == [0, 15, 60, 1440, 10080])
        #expect(presets[0].hint == "Tomorrow 14:00")
        #expect(presets[1].hint == "Added" && presets[1].disabled)
        #expect(presets[3].hint == "Today 14:00")
        let undated = TaskLists.reminderPresets(task(2), now: now)
        #expect(undated.allSatisfy { $0.disabled && $0.hint == "Needs a due date" })
    }

    @Test func snoozeChoices() {
        let at = instant("2026-11-11T10:00")
        #expect(SnoozeChoice.allCases.map(\.label) == ["20 min", "1 hour", "3 hours", "Tomorrow 09:00"])
        #expect(SnoozeChoice.twentyMinutes.until(from: at) == local("2026-11-11T10:20"))
        #expect(SnoozeChoice.threeHours.until(from: at) == local("2026-11-11T13:00"))
        #expect(SnoozeChoice.tomorrow.until(from: at) == local("2026-11-12T09:00"))
    }
}
