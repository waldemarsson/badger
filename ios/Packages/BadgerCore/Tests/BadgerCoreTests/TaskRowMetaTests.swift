import Testing

@testable import BadgerCore

/// R1 row metadata and the sent reminders strip. Now is Wednesday 2026-11-11 10:00.
struct TaskRowMetaTests {
    private let now = local("2026-11-11T10:00")

    private func task(
        _ id: Int64 = 1, due: String? = nil, time: String? = nil, done: Bool = false, repeatRule: String = "none",
        note: String? = nil, reminders: [ReminderItem] = []
    ) -> TaskItem {
        TaskItem(
            id: id, title: "t\(id)", done: done, dueDate: due, dueTime: time, repeatRule: repeatRule,
            noteSyncId: note, reminders: reminders)
    }

    private func reminder(_ id: Int64, _ state: ReminderState, fireAt: String?) -> ReminderItem {
        ReminderItem(id: id, taskId: 1, state: state, fireAt: fireAt)
    }

    @Test func dueTextOmitsWhatTheSectionSays() {
        let untimedToday = task(due: "2026-11-11")
        let timedToday = task(due: "2026-11-11", time: "16:00")
        #expect(TaskLists.rowMeta(untimedToday, in: .today, now: now).due == nil)
        #expect(TaskLists.rowMeta(timedToday, in: .today, now: now).due == "16:00")
        #expect(TaskLists.rowMeta(task(due: "2026-11-12"), in: .tomorrow, now: now).due == nil)
        #expect(TaskLists.rowMeta(task(due: "2026-11-12", time: "10:30"), in: .tomorrow, now: now).due == "10:30")
        #expect(TaskLists.rowMeta(task(due: "2026-11-13"), in: .week, now: now).due == "Fri")
        #expect(TaskLists.rowMeta(task(due: "2026-11-10"), in: .overdue, now: now).due == "10 Nov")
        #expect(TaskLists.rowMeta(task(due: "2026-12-21", time: "09:00"), in: .later, now: now).due == "21 Dec 09:00")
        #expect(TaskLists.rowMeta(task(due: "2027-01-04"), in: .later, now: now).due == "4 Jan 2027")
        #expect(TaskLists.rowMeta(task(), in: .none, now: now).due == nil)
        #expect(TaskLists.rowMeta(task(due: "2026-11-09", done: true), in: .done, now: now).due == "9 Nov")
    }

    /// Today's Needs attention mixes groups, so it says "Today" for untimed tasks due today.
    @Test func mixedListNamesTheDay() {
        #expect(TaskLists.rowMeta(task(due: "2026-11-11"), in: nil, now: now).due == "Today")
        #expect(TaskLists.rowMeta(task(due: "2026-11-11", time: "16:00"), in: nil, now: now).due == "16:00")
        #expect(TaskLists.rowMeta(task(due: "2026-11-10"), in: nil, now: now).due == "10 Nov")
        #expect(TaskLists.rowMeta(task(due: "2026-11-12", time: "08:00"), in: nil, now: now).due == "Tomorrow 08:00")
    }

    @Test func dueToneIsDangerWhenPastDueAndWarningForToday() {
        #expect(TaskLists.rowMeta(task(due: "2026-11-10"), in: .overdue, now: now).dueTone == .danger)
        #expect(TaskLists.rowMeta(task(due: "2026-11-11", time: "09:00"), in: .today, now: now).dueTone == .danger)
        #expect(TaskLists.rowMeta(task(due: "2026-11-11", time: "16:00"), in: .today, now: now).dueTone == .warning)
        #expect(TaskLists.rowMeta(task(due: "2026-11-12"), in: .tomorrow, now: now).dueTone == .muted)
        #expect(TaskLists.rowMeta(task(due: "2026-11-09", done: true), in: .done, now: now).dueTone == .muted)
    }

    @Test func glyphsAndLinkedNote() {
        let meta = TaskLists.rowMeta(task(repeatRule: "daily", note: "n1"), in: .none, now: now)
        #expect(meta.repeats && meta.linkedNote && meta.reminder == nil && meta.due == nil)
        #expect(!meta.isEmpty)
        #expect(TaskLists.rowMeta(task(), in: .none, now: now).isEmpty)
    }

    @Test func reminderTimeOnlyWhenItDiffersFromTheDueOnTheDueDay() {
        let due = (date: "2026-11-11", time: "16:00")
        let early = task(due: due.date, time: due.time, reminders: [reminder(1, .pending, fireAt: "2026-11-11T15:45")])
        #expect(TaskLists.rowMeta(early, in: .today, now: now).reminder == .pending(time: "15:45"))
        let atDue = task(due: due.date, time: due.time, reminders: [reminder(1, .pending, fireAt: "2026-11-11T16:00")])
        #expect(TaskLists.rowMeta(atDue, in: .today, now: now).reminder == .pending(time: nil))
        let dayBefore = task(
            due: "2026-11-20", time: "09:00", reminders: [reminder(1, .pending, fireAt: "2026-11-19T09:00")])
        #expect(TaskLists.rowMeta(dayBefore, in: .later, now: now).reminder == .pending(time: nil))
        let sent = task(
            due: due.date,
            reminders: [reminder(1, .sent, fireAt: "2026-11-11T09:30"), reminder(2, .pending, fireAt: nil)])
        #expect(TaskLists.rowMeta(sent, in: .today, now: now).reminder == .sent)
        let dismissed = task(due: due.date, reminders: [reminder(1, .dismissed, fireAt: "2026-11-11T09:00")])
        #expect(TaskLists.rowMeta(dismissed, in: .today, now: now).reminder == nil)
    }

    @Test func stripShowsTwoNewestRowsThenMore() {
        let tasks =
            (1...4).map { id in
                TaskItem(
                    id: id, title: "t\(id)", dueDate: "2026-11-11",
                    reminders: [ReminderItem(id: id, taskId: id, state: .sent, fireAt: "2026-11-11T0\(id):00")])
            } + [TaskItem(id: 9, title: "done", done: true, reminders: [ReminderItem(id: 9, taskId: 9, state: .sent)])]
        let sent = TaskLists.sentReminders(tasks)
        #expect(sent.map(\.id) == [4, 3, 2, 1])
        let folded = TaskLists.reminderStrip(sent, expanded: false)
        #expect(folded.visible.map(\.id) == [4, 3])
        #expect(folded.hidden == 2)
        #expect(TaskLists.moreRemindersLabel(folded.hidden) == "+2 more reminders")
        #expect(TaskLists.moreRemindersLabel(1) == "+1 more reminder")
        let expanded = TaskLists.reminderStrip(sent, expanded: true)
        #expect(expanded.visible.count == 4 && expanded.hidden == 0)
        let two = TaskLists.reminderStrip(Array(sent.prefix(2)), expanded: false)
        #expect(two.visible.count == 2 && two.hidden == 0)
    }

    @Test func sentLabel() {
        let today = TaskLists.SentReminder(
            task: task(due: "2026-11-11"), reminder: reminder(1, .sent, fireAt: "2026-11-11T09:30:00.000"))
        #expect(TaskLists.sentLabel(today, now: now) == "Sent 09:30")
        let overdue = TaskLists.SentReminder(
            task: task(due: "2026-11-10"), reminder: reminder(1, .sent, fireAt: "2026-11-10T17:00"))
        #expect(TaskLists.sentLabel(overdue, now: now) == "Sent Yesterday 17:00 · overdue")
    }
}
