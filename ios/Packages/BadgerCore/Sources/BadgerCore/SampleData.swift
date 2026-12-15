import Foundation

/// Deterministic starting data for `-badger-seed-sample`, relative to the launch clock so UI tests
/// and screenshots always show every Today and Tasks state.
public enum SampleData {
    public static func seed(_ database: BadgerDatabase, clock: any BadgerClock) throws {
        let tasks = TaskRepository(database: database, clock: clock)
        let handovers = HandoverRepository(database: database, clock: clock)
        let now = clock.localNow()
        let today = now.date
        func day(_ offset: Int) -> String { today.adding(days: offset).description }

        try tasks.create(TaskInput(title: "Send the invoice", dueDate: day(-1)))
        try tasks.create(
            TaskInput(title: "Review pull request", dueDate: day(0), dueTime: "16:00"), reminders: [.offset(15)])
        try tasks.create(
            TaskInput(title: "Standup notes", dueDate: day(0), repeatRule: "weekdays"), reminders: [.offset(0)])
        try tasks.create(TaskInput(title: "Book dentist", dueDate: day(1), dueTime: "10:30"))
        try tasks.create(
            TaskInput(
                title: "Water the plants", dueDate: day(3), repeatRule: "weekly",
                weekdays: [today.adding(days: 3).isoWeekday]))
        try tasks.create(TaskInput(title: "Plan the offsite", notes: "Venue, agenda, budget"))
        let done = try tasks.create(TaskInput(title: "Renew passport", dueDate: day(-2)))
        _ = try tasks.complete(id: done.id)
        // Written an hour ago with a reminder half an hour ago, so it is sent (not dismissed) once
        // the store fires due reminders: the Snooze / Dismiss state.
        let anHourAgo = FixedClock(clock.now().addingTimeInterval(-3600))
        try TaskRepository(database: database, clock: anHourAgo).create(
            TaskInput(title: "Call the bank", dueDate: day(0)), reminders: [.at(now.adding(minutes: -30).description)])

        let previous = previousWorkingDay(before: today)
        try handovers.save(
            date: previousWorkingDay(before: previous).description, body: "Quiet day.\n- [x] Inbox zero")
        try handovers.save(
            date: previous.description,
            body:
                "Deploy went out at 17:00.\n- [x] Tag the release\n- [ ] Check the error dashboard\n- [ ] Reply to Sam")
    }

    /// The last Monday–Friday before `date`, so the sample handover is the incoming one.
    static func previousWorkingDay(before date: LocalDate) -> LocalDate {
        var day = date.adding(days: -1)
        while day.isWeekend { day = day.adding(days: -1) }
        return day
    }
}
