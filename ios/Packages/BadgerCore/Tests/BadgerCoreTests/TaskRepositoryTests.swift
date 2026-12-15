import Foundation
import Testing

@testable import BadgerCore

/// Now is Monday 2026-11-09 10:00 unless a test moves it.
struct TaskRepositoryTests {
    @Test func titleValidation() throws {
        let env = try Env()
        expectError("Title is required") { try env.tasks.create(TaskInput(title: "   ")) }
        expectError("Title is too long (max 500 characters)") {
            try env.tasks.create(TaskInput(title: String(repeating: "a", count: 501)))
        }
        #expect(try env.tasks.create(TaskInput(title: "  Buy milk \n")).title == "Buy milk")
        #expect(try env.tasks.create(TaskInput(title: String(repeating: "é", count: 500))).title.count == 500)
    }

    @Test func dueAndRepeatValidation() throws {
        let env = try Env()
        expectError("A due time needs a due date") { try env.tasks.create(TaskInput(title: "x", dueTime: "09:00")) }
        expectError("Invalid due date") { try env.tasks.create(TaskInput(title: "x", dueDate: "2026-02-30")) }
        expectError("Invalid due time") {
            try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-10", dueTime: "25:00"))
        }
        expectError("A repeating task needs a due date") {
            try env.tasks.create(TaskInput(title: "x", repeatRule: "daily"))
        }
        let blank = try env.tasks.create(TaskInput(title: "x", dueDate: " ", dueTime: ""))
        #expect(blank.dueDate == nil && blank.dueTime == nil)
    }

    @Test func weeklyAndMonthlyDefaultFromTheDueDate() throws {
        let env = try Env()
        let weekly = try env.tasks.create(TaskInput(title: "w", dueDate: "2026-11-12", repeatRule: "weekly"))
        #expect(weekly.weekdays == [4])
        let monthly = try env.tasks.create(TaskInput(title: "m", dueDate: "2026-11-30", repeatRule: "monthly"))
        #expect(monthly.monthDay == 30)
        let sorted = try env.tasks.create(
            TaskInput(title: "s", dueDate: "2026-11-12", repeatRule: "weekly", weekdays: [5, 1, 5]))
        #expect(sorted.weekdays == [1, 5])
    }

    @Test func reminderValidation() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-12"))
        expectError("Invalid reminder") { try env.tasks.addReminder(taskId: task.id, .offset(40_321)) }
        expectError("Invalid reminder") { try env.tasks.addReminder(taskId: task.id, .offset(-1)) }
        expectError("Time is in the past") { try env.tasks.addReminder(taskId: task.id, .at("2026-11-09T10:00")) }
        expectError("Pick when to remind") { try env.tasks.addReminder(taskId: task.id, ReminderInput()) }
        expectError("Pick when to remind") {
            try env.tasks.addReminder(taskId: task.id, ReminderInput(offsetMinutes: 5, at: "2026-11-12T10:00"))
        }
        #expect(try env.tasks.addReminder(taskId: task.id, .offset(40_320)).reminders.count == 1)
        for _ in 0..<9 { try env.tasks.addReminder(taskId: task.id, .offset(5)) }
        expectError("A task can have at most 10 reminders") { try env.tasks.addReminder(taskId: task.id, .offset(5)) }
        expectError("A task can have at most 10 reminders") {
            try env.tasks.create(TaskInput(title: "y"), reminders: Array(repeating: .offset(0), count: 11))
        }
    }

    @Test func fireTimesUseTheDueOr0900AndSortByTime() throws {
        let env = try Env()
        let dated = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-12"), reminders: [.offset(60), .at("2026-11-10T07:30")])
        #expect(dated.reminders.map(\.fireAt) == ["2026-11-10T07:30:00.000", "2026-11-12T08:00:00.000"])
        let timed = try env.tasks.create(
            TaskInput(title: "y", dueDate: "2026-11-12", dueTime: "14:30"), reminders: [.offset(15)])
        #expect(timed.reminders.first?.fireAt == "2026-11-12T14:15:00.000")
        let dormant = try env.tasks.create(TaskInput(title: "z"), reminders: [.offset(0)])
        #expect(dormant.reminders.first?.fireAt == nil)
        #expect(dormant.reminders.first?.state == .pending)
    }

    @Test func reconcileReArmsFutureAndSilentlyDismissesPast() throws {
        let env = try Env()
        let task = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-09", dueTime: "11:00"), reminders: [.offset(0)])
        env.setNow("2026-11-09T11:05")
        try env.tasks.fireDueReminders()
        #expect(try env.tasks.task(id: task.id).reminders.first?.state == .sent)

        // Moving the due into the future re-arms it.
        let moved = try env.tasks.update(id: task.id, TaskInput(title: "x", dueDate: "2026-11-10", dueTime: "11:00"))
        #expect(moved.reminders.first?.state == .pending)
        // Moving it into the past dismisses it without notifying.
        let past = try env.tasks.update(id: task.id, TaskInput(title: "x", dueDate: "2026-11-08", dueTime: "11:00"))
        #expect(past.reminders.first?.state == .dismissed)
        #expect(try env.tasks.fireDueReminders().fired.isEmpty)
        // An edit that doesn't move the time keeps the state.
        let same = try env.tasks.update(
            id: task.id, TaskInput(title: "renamed", dueDate: "2026-11-08", dueTime: "11:00"))
        #expect(same.reminders.first?.state == .dismissed)
        // A relative reminder added for a past time is stored dismissed.
        let added = try env.tasks.addReminder(taskId: task.id, .offset(60))
        #expect(added.reminders.allSatisfy { $0.state == .dismissed })
    }

    @Test func fireDueMarksDueRemindersOnOpenTasksSent() throws {
        let env = try Env()
        let open = try env.tasks.create(
            TaskInput(title: "open", dueDate: "2026-11-09", dueTime: "12:00"), reminders: [.offset(0), .offset(60)])
        let doneTask = try env.tasks.create(
            TaskInput(title: "done", dueDate: "2026-11-09", dueTime: "12:00"), reminders: [.offset(0)])
        _ = try env.tasks.complete(id: doneTask.id)
        env.setNow("2026-11-09T11:30")
        let first = try env.tasks.fireDueReminders()
        #expect(first.fired.map(\.taskTitle) == ["open"])
        #expect(first.fired.first?.fireAt == local("2026-11-09T11:00"))
        env.setNow("2026-11-09T12:00")
        #expect(try env.tasks.fireDueReminders().fired.count == 1)
        #expect(try env.tasks.task(id: open.id).reminders.map(\.state) == [.sent, .sent])
        #expect(try env.tasks.task(id: doneTask.id).reminders.map(\.state) == [.pending])
        #expect(try env.tasks.fireDueReminders().fired.isEmpty)
    }

    @Test func fireDueReconcilesARowWhoseTimeMovedUnderIt() throws {
        let env = try Env()
        let task = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-09", dueTime: "12:00"), reminders: [.offset(0)])
        // Sync moved the due to the past without reconciling.
        try env.execute("UPDATE tasks SET DueTime = '09:00'")
        let run = try env.tasks.fireDueReminders()
        #expect(run.fired.isEmpty)
        #expect(run.reconciled == [task.id])
        #expect(try env.tasks.task(id: task.id).reminders.first?.state == .dismissed)
    }

    @Test func snoozeAndDismiss() throws {
        let env = try Env()
        let task = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-09", dueTime: "10:00"), reminders: [.offset(0)])
        env.setNow("2026-11-09T10:01")
        try env.tasks.fireDueReminders()
        let reminder = try #require(try env.tasks.task(id: task.id).reminders.first)
        let snoozed = try env.tasks.snoozeReminder(id: reminder.id, .twentyMinutes)
        #expect(snoozed.reminders.first?.state == .pending)
        #expect(snoozed.reminders.first?.snoozedUntil == "2026-11-09T10:21:00.000")
        #expect(snoozed.reminders.first?.fireAt == "2026-11-09T10:21:00.000")
        let tomorrow = try env.tasks.snoozeReminder(id: reminder.id, .tomorrow)
        #expect(tomorrow.reminders.first?.snoozedUntil == "2026-11-10T09:00:00.000")
        expectError("Time is in the past") {
            try env.tasks.snoozeReminder(id: reminder.id, until: local("2026-11-09T09:00"))
        }
        let dismissed = try env.tasks.dismissReminder(id: reminder.id)
        #expect(dismissed.reminders.first?.state == .dismissed)
        #expect(dismissed.reminders.first?.snoozedUntil == nil)
        expectError("Reminder not found") { try env.tasks.dismissReminder(id: 999) }
    }

    @Test func completingAOneOffTaskAndUndoingIt() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-09"), reminders: [.offset(0)])
        let completion = try env.tasks.complete(id: task.id)
        #expect(completion.task.done)
        #expect(completion.task.completedAt == "2026-11-09T10:00:00.000")
        let undo = try #require(completion.undo)
        #expect(env.holdback.current() == [task.syncId])
        #expect(try env.tasks.complete(id: task.id).undo == nil)

        let restored = try env.tasks.undoComplete(undo)
        #expect(!restored.done && restored.completedAt == nil)
        #expect(restored.reminders.map(\.state) == task.reminders.map(\.state))
        expectError(TaskRepository.changedMeanwhile) { try env.tasks.undoComplete(undo) }
    }

    @Test func completingARepeatingTaskAdvancesReArmsAndDismissesSentCustomReminders() throws {
        let env = try Env(now: "2026-11-09T09:00")
        let task = try env.tasks.create(
            TaskInput(title: "Standup", dueDate: "2026-11-09", dueTime: "09:15", repeatRule: "weekdays"),
            reminders: [.offset(0), .at("2026-11-09T09:20")])
        env.setNow("2026-11-09T09:25")
        #expect(try env.tasks.fireDueReminders().fired.count == 2)

        let completion = try env.tasks.complete(id: task.id)
        #expect(!completion.task.done)
        #expect(completion.task.dueDate == "2026-11-10")
        let relative = try #require(completion.task.reminders.first { $0.offsetMinutes != nil })
        let custom = try #require(completion.task.reminders.first { $0.at != nil })
        #expect(relative.state == .pending && relative.fireAt == "2026-11-10T09:15:00.000")
        #expect(custom.state == .dismissed)
        #expect(env.holdback.current() == [task.syncId])

        let restored = try env.tasks.undoComplete(try #require(completion.undo))
        #expect(restored.dueDate == "2026-11-09")
        #expect(restored.reminders.map(\.state) == [.sent, .sent])
    }

    @Test func repeatingCompletionAdvancesStrictlyAfterMaxOfDueAndNow() throws {
        // An overdue daily task completed days later moves to the next occurrence after now.
        let env = try Env(now: "2026-11-01T08:00")
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-02", repeatRule: "daily"))
        env.setNow("2026-11-09T10:00")
        #expect(try env.tasks.complete(id: task.id).task.dueDate == "2026-11-10")
        env.setNow("2026-11-09T10:01")
        // Completed before its due: the next one after the due.
        #expect(try env.tasks.complete(id: task.id).task.dueDate == "2026-11-11")
        let monthly = try env.tasks.create(TaskInput(title: "m", dueDate: "2027-01-31", repeatRule: "monthly"))
        #expect(try env.tasks.complete(id: monthly.id).task.dueDate == "2027-02-28")
        #expect(try env.tasks.complete(id: monthly.id).task.dueDate == "2027-03-31")
    }

    @Test func undoIsRejectedWhenSyncChangedUpdatedAtUtc() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "x"))
        let undo = try #require(try env.tasks.complete(id: task.id).undo)
        // An inbound record rewrote the row without changing `UpdatedAt`'s text.
        try env.execute(
            """
            INSERT INTO sync_meta (Key, Value) VALUES ('applying_remote', '1');
            UPDATE tasks SET UpdatedAtUtc = '2099-01-01T00:00:00.000Z';
            DELETE FROM sync_meta WHERE Key = 'applying_remote';
            """)
        expectError(TaskRepository.changedMeanwhile) { try env.tasks.undoComplete(undo) }
        #expect(try env.tasks.task(id: task.id).done)
    }

    @Test func undoIsRejectedAfterAReminderEdit() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-10"))
        let undo = try #require(try env.tasks.complete(id: task.id).undo)
        try env.tasks.addReminder(taskId: task.id, .offset(0))
        expectError(TaskRepository.changedMeanwhile) { try env.tasks.undoComplete(undo) }
    }

    @Test func reopenDismissesRemindersWhoseTimeHasPassed() throws {
        let env = try Env()
        let task = try env.tasks.create(
            TaskInput(title: "x", dueDate: "2026-11-09", dueTime: "12:00"),
            reminders: [.offset(0), .at("2026-11-10T09:00")])
        _ = try env.tasks.complete(id: task.id)
        env.setNow("2026-11-09T13:00")
        let reopened = try env.tasks.reopen(id: task.id)
        #expect(!reopened.done)
        #expect(reopened.reminders.map(\.state) == [.dismissed, .pending])
        #expect(try env.tasks.fireDueReminders().fired.isEmpty)
    }

    @Test func deleteAndLookups() throws {
        let env = try Env()
        let task = try env.tasks.create(TaskInput(title: "x", dueDate: "2026-11-10"), reminders: [.offset(0)])
        #expect(try env.tasks.task(syncId: task.syncId)?.id == task.id)
        #expect(try env.tasks.reminderId(syncId: task.reminders[0].syncId) == task.reminders[0].id)
        try env.tasks.delete(id: task.id)
        #expect(try env.tasks.task(syncId: task.syncId) == nil)
        expectError("Task not found") { try env.tasks.delete(id: task.id) }
    }

    @Test func listOrdersOpenByDueThenDoneByCompletion() throws {
        let env = try Env()
        let none = try env.tasks.create(TaskInput(title: "none"))
        _ = try env.tasks.create(TaskInput(title: "untimed", dueDate: "2026-11-10"))
        _ = try env.tasks.create(TaskInput(title: "timed", dueDate: "2026-11-10", dueTime: "08:00"))
        _ = try env.tasks.create(TaskInput(title: "early", dueDate: "2026-11-09"))
        _ = try env.tasks.complete(id: none.id)
        #expect(try env.tasks.list().map(\.title) == ["early", "timed", "untimed", "none"])
    }
}
