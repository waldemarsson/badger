import Foundation
import GRDB

/// Tasks and their reminders, ported from the Mac app (`src-tauri/src/commands/tasks.rs`).
///
/// A reminder is relative to the due (`OffsetMinutes` before it; a date-only due counts from 09:00)
/// or at a custom time (`At`). Its fire time is derived, never stored, except as `FiredFor`: the time
/// its `State` (pending → sent → dismissed) applies to. Whenever an edit moves a reminder's time,
/// `reconcile` re-arms it (future) or dismisses it silently (past), so editing a due never notifies.
public struct TaskRepository: Sendable {
    public static let maxTitleCharacters = 500
    public static let maxReminders = 10
    /// Longest relative reminder: four weeks before the due.
    public static let maxOffsetMinutes = 4 * 7 * 24 * 60
    /// Where relative reminders count from on a date-only due.
    public static let dateOnlyAnchor = TimeOfDay(checkedHour: 9, minute: 0)
    public static let changedMeanwhile = "The task changed meanwhile, so it can't be undone"

    let database: BadgerDatabase
    let clock: any BadgerClock
    let holdback: CompletionHoldback?

    public init(database: BadgerDatabase, clock: any BadgerClock, holdback: CompletionHoldback? = nil) {
        self.database = database
        self.clock = clock
        self.holdback = holdback
    }

    private var writer: any DatabaseWriter { database.writer }

    // MARK: Reading

    /// Open tasks by due date, due time (untimed last), created; then done tasks, most recently
    /// completed first.
    public func list() throws -> [TaskItem] {
        try writer.read { db in
            var rows = try Row.fetchAll(
                db,
                sql: """
                    \(selectTasks) WHERE Done = 0
                    ORDER BY DueDate IS NULL, DueDate, DueTime IS NULL, DueTime, CreatedAt, id
                    """)
            rows += try Row.fetchAll(db, sql: "\(selectTasks) WHERE Done = 1 ORDER BY CompletedAt DESC, id DESC")
            var byTask: [Int64: [Row]] = [:]
            for row in try Row.fetchAll(db, sql: "\(selectReminders) ORDER BY TaskId, id") {
                byTask[row["TaskId"], default: []].append(row)
            }
            return rows.map { row in makeTask(row, reminders: byTask[row["id"]] ?? []) }
        }
    }

    public func task(id: Int64) throws -> TaskItem {
        try writer.read { db in try load(id, db) }
    }

    /// The task with this `SyncId` (notifications carry it), `nil` when gone.
    public func task(syncId: String) throws -> TaskItem? {
        try writer.read { db in
            guard let id = try Int64.fetchOne(db, sql: "SELECT id FROM tasks WHERE SyncId = ?", arguments: [syncId])
            else { return nil }
            return try load(id, db)
        }
    }

    /// The reminder id with this `SyncId`, `nil` when gone.
    public func reminderId(syncId: String) throws -> Int64? {
        try writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT id FROM task_reminders WHERE SyncId = ?", arguments: [syncId])
        }
    }

    // MARK: Writing tasks

    /// Creates an open task with its first reminders (at most ten), linked to the note with
    /// `noteSyncId` unless that note has been deleted meanwhile.
    @discardableResult
    public func create(_ input: TaskInput, reminders: [ReminderInput] = [], noteSyncId: String? = nil) throws
        -> TaskItem
    {
        let now = clock.localNow()
        let title = try Self.cleanTitle(input.title)
        let (dueDate, dueTime) = try Self.cleanDue(input.dueDate, input.dueTime)
        let rule = try Self.cleanRule(input, dueDate: dueDate)
        if reminders.count > Self.maxReminders { throw BadgerError("A task can have at most 10 reminders") }
        let cleaned = try reminders.map { try Self.cleanReminder($0, now: now) }
        let stamp = now.description
        return try writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO tasks (Title, Notes, Done, DueDate, DueTime, Repeat, Weekdays, MonthDay, NoteSyncId,
                        CreatedAt, UpdatedAt)
                    VALUES (?, ?, 0, ?, ?, ?, ?, ?, (SELECT SyncId FROM notes WHERE SyncId = ?), ?, ?)
                    """,
                arguments: [
                    title, Self.cleanNotes(input.notes), dueDate, dueTime, RepeatRule.name(rule),
                    RepeatRule.weekdaysColumn(rule), RepeatRule.monthDayColumn(rule), noteSyncId, stamp, stamp,
                ])
            let id = db.lastInsertedRowID
            for reminder in cleaned {
                try insertReminder(id, reminder, stamp: stamp, db)
            }
            try reconcile(id, now: now, db)
            return try load(id, db)
        }
    }

    /// Replaces title, notes, due and repeat. Reminders whose time moved re-arm or are dismissed
    /// silently. `NoteSyncId` is left as it is.
    @discardableResult
    public func update(id: Int64, _ input: TaskInput) throws -> TaskItem {
        let now = clock.localNow()
        let title = try Self.cleanTitle(input.title)
        let (dueDate, dueTime) = try Self.cleanDue(input.dueDate, input.dueTime)
        let rule = try Self.cleanRule(input, dueDate: dueDate)
        return try writer.write { db in
            try db.execute(
                sql: """
                    UPDATE tasks SET Title = ?, Notes = ?, DueDate = ?, DueTime = ?, Repeat = ?, Weekdays = ?,
                        MonthDay = ?, UpdatedAt = ?
                    WHERE id = ?
                    """,
                arguments: [
                    title, Self.cleanNotes(input.notes), dueDate, dueTime, RepeatRule.name(rule),
                    RepeatRule.weekdaysColumn(rule), RepeatRule.monthDayColumn(rule), now.description, id,
                ])
            if db.changesCount == 0 { throw Self.notFound }
            try reconcile(id, now: now, db)
            return try load(id, db)
        }
    }

    /// Links a task to the note with `noteSyncId`, replacing any other link: a task has one note.
    /// Nothing else about the task or its reminders changes.
    @discardableResult
    public func link(id: Int64, toNote noteSyncId: String) throws -> TaskItem {
        try writer.write { db in
            let task = try load(id, db)
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM notes WHERE SyncId = ?", arguments: [noteSyncId]) != nil
            else { throw Self.noteDeleted }
            if task.noteSyncId == noteSyncId { return task }
            try db.execute(sql: "UPDATE tasks SET NoteSyncId = ? WHERE id = ?", arguments: [noteSyncId, id])
            try touch(id, db)
            return try load(id, db)
        }
    }

    /// Removes a task's link to the note with `noteSyncId`. A link moved to another note meanwhile
    /// (by iCloud Sync) stays.
    @discardableResult
    public func unlink(id: Int64, fromNote noteSyncId: String) throws -> TaskItem {
        try writer.write { db in
            try db.execute(
                sql: "UPDATE tasks SET NoteSyncId = NULL WHERE id = ? AND NoteSyncId = ?", arguments: [id, noteSyncId])
            if db.changesCount > 0 { try touch(id, db) }
            return try load(id, db)
        }
    }

    /// Atomically moves an open task's due date/time, clears repeat fields when the date is cleared,
    /// reconciles relative reminders (re-arming future ones, clearing `SnoozedUntil`, dismissing past
    /// ones), and dismisses sent custom reminders while leaving pending future custom reminders intact.
    /// Already-done tasks are returned unchanged.
    @discardableResult
    public func reschedule(id: Int64, dueDate: String?, dueTime: String?) throws -> TaskItem {
        let now = clock.localNow()
        let (cleanedDate, cleanedTime) = try Self.cleanDue(dueDate, dueTime)
        return try writer.write { db in
            let current = try load(id, db)
            if current.done { return current }
            return try applyReschedule(
                id: id, currentUpdatedAt: current.updatedAt, dueDate: cleanedDate, dueTime: cleanedTime, now: now, db)
        }
    }

    /// Reschedules an open task using a quick-reschedule preset against the current clock.
    @discardableResult
    public func reschedule(id: Int64, _ choice: RescheduleChoice) throws -> TaskItem {
        let instant = clock.now()
        let now = LocalDateTime(instant)
        return try writer.write { db in
            let current = try load(id, db)
            if current.done { return current }
            let target = choice.targetDue(for: current, now: now, instant: instant)
            let (cleanedDate, cleanedTime) = try Self.cleanDue(target.dueDate, target.dueTime)
            return try applyReschedule(
                id: id, currentUpdatedAt: current.updatedAt, dueDate: cleanedDate, dueTime: cleanedTime, now: now, db)
        }
    }

    /// Done: a one-off task becomes done (its reminders are kept but suppressed); a repeating one
    /// moves its due to the next occurrence after max(due, now) and stays open, relative reminders
    /// re-arming; a sent custom reminder is dismissed. Returns the snapshot Undo restores; an
    /// already done task comes back unchanged with no undo. Sync holds the task back for the Undo
    /// window when `holdBack` is true (pass `false` for lock-screen actions that have no Undo toast).
    public func complete(id: Int64, holdBack: Bool = true) throws -> TaskCompletion {
        let now = clock.localNow()
        let completion = try writer.write { db -> TaskCompletion in
            guard let row = try Row.fetchOne(db, sql: "\(selectTasks) WHERE id = ?", arguments: [id]) else {
                throw Self.notFound
            }
            if row["Done"] as Bool { return TaskCompletion(task: try load(id, db), undo: nil) }
            let before = try Row.fetchAll(db, sql: "\(selectReminders) WHERE TaskId = ? ORDER BY id", arguments: [id])
            let stamp = stampAfter(row["UpdatedAt"])
            let dueDate: String? = row["DueDate"]
            let dueTime: String? = row["DueTime"]
            let rule = try RepeatRule.from(columns: row["Repeat"], weekdays: row["Weekdays"], monthDay: row["MonthDay"])
            if let rule {
                guard let next = Self.nextDue(dueDate: dueDate, dueTime: dueTime, rule: rule, now: now) else {
                    throw BadgerError("Couldn't find the next occurrence")
                }
                try db.execute(
                    sql: "UPDATE tasks SET DueDate = ?, UpdatedAt = ? WHERE id = ?",
                    arguments: [next.description, stamp, id])
                try reconcile(id, now: now, db)
                try db.execute(
                    sql: """
                        UPDATE task_reminders SET State = 'dismissed', SnoozedUntil = NULL
                        WHERE TaskId = ? AND At IS NOT NULL AND State = 'sent'
                        """, arguments: [id])
            } else {
                try db.execute(
                    sql: "UPDATE tasks SET Done = 1, CompletedAt = ?, UpdatedAt = ? WHERE id = ? AND Done = 0",
                    arguments: [now.description, stamp, id])
            }
            let task = try load(id, db)
            let utc = try String.fetchOne(db, sql: "SELECT UpdatedAtUtc FROM tasks WHERE id = ?", arguments: [id])
            let undo = TaskUndo(
                taskId: id, completedUpdatedAt: stamp, completedUpdatedAtUtc: utc, completedDone: task.done,
                completedDueDate: task.dueDate, done: false, completedAt: row["CompletedAt"], dueDate: dueDate,
                dueTime: dueTime,
                reminders: before.map {
                    ReminderUndo(
                        id: $0["id"], state: ReminderState(rawValue: $0["State"]) ?? .pending,
                        snoozedUntil: $0["SnoozedUntil"], firedFor: $0["FiredFor"])
                })
            return TaskCompletion(task: task, undo: undo)
        }
        if holdBack, completion.undo != nil { holdback?.hold(completion.task.syncId) }
        return completion
    }

    /// The date a repeating task moves to when completed at `now`: the first occurrence strictly
    /// after max(its due, now), at its due time (09:00 for a date-only due).
    static func nextDue(dueDate: String?, dueTime: String?, rule: RepeatRule, now: LocalDateTime) -> LocalDate? {
        guard let anchor = dueAnchor(dueDate: dueDate, dueTime: dueTime, exists: { _ in true }) else { return nil }
        return rule.nextOccurrence(after: max(anchor, now), at: anchor.timeOfDay)?.date
    }

    /// Puts a task back exactly as `undo` recorded it, as long as nothing changed it since the
    /// completion: `UpdatedAt`, `UpdatedAtUtc`, and the done flag and due it left must all still match.
    @discardableResult
    public func undoComplete(_ undo: TaskUndo) throws -> TaskItem {
        try writer.write { db in
            try db.execute(
                sql: """
                    UPDATE tasks SET Done = ?, CompletedAt = ?, DueDate = ?, DueTime = ?, UpdatedAt = ?
                    WHERE id = ? AND UpdatedAt = ? AND Done = ? AND DueDate IS ?
                        AND (? IS NULL OR UpdatedAtUtc IS ?)
                    """,
                arguments: [
                    undo.done, undo.completedAt, undo.dueDate, undo.dueTime, stampAfter(undo.completedUpdatedAt),
                    undo.taskId, undo.completedUpdatedAt, undo.completedDone, undo.completedDueDate,
                    undo.completedUpdatedAtUtc, undo.completedUpdatedAtUtc,
                ])
            if db.changesCount == 0 {
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE id = ?", arguments: [undo.taskId]) != nil
                else { throw Self.notFound }
                throw BadgerError(Self.changedMeanwhile)
            }
            for reminder in undo.reminders {
                try db.execute(
                    sql: """
                        UPDATE task_reminders SET State = ?, SnoozedUntil = ?, FiredFor = ?
                        WHERE id = ? AND TaskId = ?
                        """,
                    arguments: [
                        reminder.state.rawValue, reminder.snoozedUntil, reminder.firedFor, reminder.id, undo.taskId,
                    ])
            }
            return try load(undo.taskId, db)
        }
    }

    /// Reopens a done task. Reminders whose time has passed are dismissed silently, so nothing
    /// already in the past is sent again.
    @discardableResult
    public func reopen(id: Int64) throws -> TaskItem {
        let now = clock.localNow()
        return try writer.write { db in
            guard let row = try Row.fetchOne(db, sql: "\(selectTasks) WHERE id = ?", arguments: [id]) else {
                throw Self.notFound
            }
            if row["Done"] as Bool {
                try db.execute(
                    sql: "UPDATE tasks SET Done = 0, CompletedAt = NULL, UpdatedAt = ? WHERE id = ?",
                    arguments: [now.description, id])
                let anchor = Self.dueAnchor(dueDate: row["DueDate"], dueTime: row["DueTime"])
                for reminder in try Row.fetchAll(
                    db, sql: "\(selectReminders) WHERE TaskId = ? ORDER BY id", arguments: [id])
                where reminder["State"] as String != ReminderState.dismissed.rawValue {
                    let base = Self.baseFireTime(anchor: anchor, offset: reminder["OffsetMinutes"], at: reminder["At"])
                    if let fire = Self.effectiveFireTime(base: base, snoozedUntil: reminder["SnoozedUntil"]),
                        fire <= now
                    {
                        try db.execute(
                            sql: "UPDATE task_reminders SET State = 'dismissed', SnoozedUntil = NULL WHERE id = ?",
                            arguments: [reminder["id"] as Int64])
                    }
                }
            }
            return try load(id, db)
        }
    }

    /// Deletes a task and (by cascade) its reminders; the triggers tombstone both for sync.
    public func delete(id: Int64) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM tasks WHERE id = ?", arguments: [id])
            if db.changesCount == 0 { throw Self.notFound }
        }
    }

    // MARK: Writing reminders

    /// Adds a reminder (at most ten per task). A custom time must be in the future; a relative one
    /// whose time has already passed is stored dismissed (no notification).
    @discardableResult
    public func addReminder(taskId: Int64, _ input: ReminderInput) throws -> TaskItem {
        let now = clock.localNow()
        let cleaned = try Self.cleanReminder(input, now: now)
        return try writer.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE id = ?", arguments: [taskId]) != nil else {
                throw Self.notFound
            }
            let count =
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM task_reminders WHERE TaskId = ?", arguments: [taskId])
                ?? 0
            if count >= Self.maxReminders { throw BadgerError("A task can have at most 10 reminders") }
            try insertReminder(taskId, cleaned, stamp: now.description, db)
            try reconcile(taskId, now: now, db)
            try touch(taskId, db)
            return try load(taskId, db)
        }
    }

    /// Changes a reminder's offset or custom time. A moved time re-arms it or dismisses it silently.
    @discardableResult
    public func updateReminder(id: Int64, _ input: ReminderInput) throws -> TaskItem {
        let now = clock.localNow()
        let (offset, at) = try Self.cleanReminder(input, now: now)
        return try writer.write { db in
            let taskId = try taskOfReminder(id, db)
            try db.execute(
                sql: "UPDATE task_reminders SET OffsetMinutes = ?, At = ? WHERE id = ?", arguments: [offset, at, id])
            try reconcile(taskId, now: now, db)
            try touch(taskId, db)
            return try load(taskId, db)
        }
    }

    @discardableResult
    public func deleteReminder(id: Int64) throws -> TaskItem {
        try writer.write { db in
            let taskId = try taskOfReminder(id, db)
            try db.execute(sql: "DELETE FROM task_reminders WHERE id = ?", arguments: [id])
            try touch(taskId, db)
            return try load(taskId, db)
        }
    }

    /// Moves only this reminder to `until` (back to pending; the due stays). A done task's reminder
    /// is returned unchanged.
    @discardableResult
    public func snoozeReminder(id: Int64, until: LocalDateTime) throws -> TaskItem {
        let now = clock.localNow()
        let until = resolveGap(until)
        if until <= now { throw BadgerError("Time is in the past") }
        return try writer.write { db in
            let taskId = try taskOfReminder(id, db)
            try db.execute(
                sql: """
                    UPDATE task_reminders SET State = 'pending', SnoozedUntil = ?
                    WHERE id = ? AND TaskId IN (SELECT id FROM tasks WHERE Done = 0)
                    """, arguments: [until.description, id])
            if db.changesCount > 0 { try touch(taskId, db) }
            return try load(taskId, db)
        }
    }

    /// Snoozes by one of the in-app presets (`20 min`, `1 hour`, `3 hours`, `Tomorrow 09:00`).
    @discardableResult
    public func snoozeReminder(id: Int64, _ choice: SnoozeChoice) throws -> TaskItem {
        try snoozeReminder(id: id, until: choice.until(from: clock.now()))
    }

    /// Dismissed: it stops counting as needing attention.
    @discardableResult
    public func dismissReminder(id: Int64) throws -> TaskItem {
        try writer.write { db in
            let taskId = try taskOfReminder(id, db)
            try db.execute(
                sql: """
                    UPDATE task_reminders SET State = 'dismissed', SnoozedUntil = NULL
                    WHERE id = ? AND NOT (State = 'dismissed' AND SnoozedUntil IS NULL)
                    """, arguments: [id])
            if db.changesCount > 0 { try touch(taskId, db) }
            return try load(taskId, db)
        }
    }

    // MARK: Firing

    /// Every pending reminder of an open task whose time has come becomes `sent` (the in-app
    /// banner, the badge and the Mac then agree), through a conditional update matching the fire
    /// time and task version it was computed from, so a concurrent edit wins. A reminder whose
    /// `FiredFor` no longer matches its time is reconciled instead (silently).
    @discardableResult
    public func fireDueReminders() throws -> DueRun {
        let now = clock.localNow()
        return try writer.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT r.id, r.TaskId, r.OffsetMinutes, r.At, r.SnoozedUntil, r.FiredFor, t.Title, t.DueDate,
                        t.DueTime, t.UpdatedAt
                    FROM task_reminders r JOIN tasks t ON t.id = r.TaskId
                    WHERE r.State = 'pending' AND t.Done = 0 ORDER BY r.id
                    """)
            var run = DueRun()
            var stale = Set<Int64>()
            for row in rows {
                let taskId: Int64 = row["TaskId"]
                let anchor = Self.dueAnchor(dueDate: row["DueDate"], dueTime: row["DueTime"])
                let base = Self.baseFireTime(anchor: anchor, offset: row["OffsetMinutes"], at: row["At"])
                if base?.description != row["FiredFor"] {
                    stale.insert(taskId)
                    continue
                }
                guard let fireAt = Self.effectiveFireTime(base: base, snoozedUntil: row["SnoozedUntil"]),
                    fireAt <= now
                else { continue }
                try db.execute(
                    sql: """
                        UPDATE task_reminders SET State = 'sent'
                        WHERE id = ? AND State = 'pending' AND FiredFor IS ? AND SnoozedUntil IS ?
                          AND TaskId IN (SELECT id FROM tasks WHERE id = ? AND Done = 0 AND UpdatedAt = ?)
                        """,
                    arguments: [
                        row["id"] as Int64, row["FiredFor"] as String?, row["SnoozedUntil"] as String?, taskId,
                        row["UpdatedAt"] as String,
                    ])
                if db.changesCount > 0 {
                    run.fired.append(
                        FiredReminder(reminderId: row["id"], taskId: taskId, taskTitle: row["Title"], fireAt: fireAt))
                }
            }
            for taskId in stale.sorted() {
                try reconcile(taskId, now: now, db)
            }
            run.reconciled = stale.sorted()
            run.fired.sort { ($0.fireAt, $0.reminderId) < ($1.fireAt, $1.reminderId) }
            return run
        }
    }

    // MARK: Fire time math

    /// The time relative reminders count back from: the due date at its time, or at 09:00 for a
    /// date-only due; moved out of a DST gap. `nil` without a (valid) due date.
    public static func dueAnchor(
        dueDate: String?, dueTime: String?, exists: (LocalDateTime) -> Bool = LocalDateTime.existsLocally
    ) -> LocalDateTime? {
        guard let dueDate, let date = LocalDate(dueDate) else { return nil }
        let time: TimeOfDay
        if let dueTime {
            guard let parsed = TimeOfDay(dueTime) else { return nil }
            time = parsed
        } else {
            time = dateOnlyAnchor
        }
        return resolveGap(LocalDateTime(date: date, time: time), exists: exists)
    }

    /// A reminder's own fire time (snooze aside): `anchor` − offset, or its custom time.
    public static func baseFireTime(
        anchor: LocalDateTime?, offset: Int?, at: String?,
        exists: (LocalDateTime) -> Bool = LocalDateTime.existsLocally
    ) -> LocalDateTime? {
        if let offset {
            guard let anchor else { return nil }
            return resolveGap(anchor.adding(minutes: -offset), exists: exists)
        }
        return at.flatMap { LocalDateTime($0) }
    }

    /// When a reminder fires next (or fired): its snooze, else its base time.
    public static func effectiveFireTime(base: LocalDateTime?, snoozedUntil: String?) -> LocalDateTime? {
        snoozedUntil.flatMap { LocalDateTime($0) } ?? base
    }

    // MARK: Validation

    static let notFound = BadgerError("Task not found")
    static let noteDeleted = BadgerError("This note was deleted, so tasks can't be linked to it")

    /// Trimmed title, 1–500 characters.
    static func cleanTitle(_ title: String) throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw BadgerError("Title is required") }
        if trimmed.unicodeScalars.count > maxTitleCharacters {
            throw BadgerError("Title is too long (max 500 characters)")
        }
        return trimmed
    }

    static func cleanNotes(_ notes: String?) -> String? {
        guard let trimmed = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// A due date (`YYYY-MM-DD`) and time (`HH:MM`, seconds dropped); blanks are `nil`. A time
    /// needs a date.
    static func cleanDue(_ dueDate: String?, _ dueTime: String?) throws -> (String?, String?) {
        let rawDate = dueDate?.trimmingCharacters(in: .whitespaces)
        let rawTime = dueTime?.trimmingCharacters(in: .whitespaces)
        var date: String?
        if let rawDate, !rawDate.isEmpty {
            guard let parsed = LocalDate(rawDate) else { throw BadgerError("Invalid due date") }
            date = parsed.description
        }
        var time: String?
        if let rawTime, !rawTime.isEmpty {
            guard let parsed = TimeOfDay(rawTime) else { throw BadgerError("Invalid due time") }
            time = parsed.description
        }
        if time != nil && date == nil { throw BadgerError("A due time needs a due date") }
        return (date, time)
    }

    /// The repeat rule; weekly without days repeats on the due date's weekday, monthly without a
    /// day on the due date's day. A rule needs a due date.
    static func cleanRule(_ input: TaskInput, dueDate: String?) throws -> RepeatRule? {
        if input.repeatRule == "none" { return nil }
        guard let due = dueDate.flatMap(LocalDate.init) else {
            throw BadgerError("A repeating task needs a due date")
        }
        let weekdays =
            input.repeatRule == "weekly" && input.weekdays.isEmpty ? [due.isoWeekday] : input.weekdays
        let monthDay = input.repeatRule == "monthly" && input.monthDay == nil ? due.day : input.monthDay
        return try RepeatRule.from(repeat: input.repeatRule, weekdays: weekdays, monthDay: monthDay)
    }

    /// An offset in 0…40320, or a custom time (moved out of a DST gap) strictly in the future.
    static func cleanReminder(_ input: ReminderInput, now: LocalDateTime) throws -> (Int?, String?) {
        let at = input.at?.trimmingCharacters(in: .whitespaces)
        switch (input.offsetMinutes, at.flatMap { $0.isEmpty ? nil : $0 }) {
        case (let offset?, nil):
            guard (0...maxOffsetMinutes).contains(offset) else { throw BadgerError("Invalid reminder") }
            return (offset, nil)
        case (nil, let at?):
            guard let parsed = LocalDateTime(at) else { throw BadgerError("Invalid time") }
            let time = resolveGap(parsed)
            if time <= now { throw BadgerError("Time is in the past") }
            return (nil, time.description)
        default:
            throw BadgerError("Pick when to remind")
        }
    }

    // MARK: Helpers

    /// A local stamp strictly after `previous` (ms precision): now, or `previous` + 1 ms when the
    /// clock hasn't moved past it. The undo compare-and-set relies on it.
    func stampAfter(_ previous: String) -> String {
        let now = clock.localNow()
        if let previous = LocalDateTime(previous), previous >= now {
            return previous.adding(milliseconds: 1).description
        }
        return now.description
    }

    /// Brings every reminder of `taskId` in line with its current fire time: one whose base time
    /// differs from `FiredFor` is re-armed (pending, snooze dropped) when the time is in the future
    /// or missing, and dismissed silently when it has passed.
    func reconcile(_ taskId: Int64, now: LocalDateTime, _ db: Database) throws {
        guard
            let task = try Row.fetchOne(db, sql: "SELECT DueDate, DueTime FROM tasks WHERE id = ?", arguments: [taskId])
        else { return }
        let anchor = Self.dueAnchor(dueDate: task["DueDate"], dueTime: task["DueTime"])
        for reminder in try Row.fetchAll(
            db, sql: "\(selectReminders) WHERE TaskId = ? ORDER BY id", arguments: [taskId])
        {
            let base = Self.baseFireTime(anchor: anchor, offset: reminder["OffsetMinutes"], at: reminder["At"])
            let key = base?.description
            if key == reminder["FiredFor"] { continue }
            let state: ReminderState = base.map { $0 <= now } == true ? .dismissed : .pending
            try db.execute(
                sql: "UPDATE task_reminders SET State = ?, SnoozedUntil = NULL, FiredFor = ? WHERE id = ?",
                arguments: [state.rawValue, key, reminder["id"] as Int64])
        }
    }

    private func applyReschedule(
        id: Int64, currentUpdatedAt: String, dueDate: String?, dueTime: String?, now: LocalDateTime, _ db: Database
    ) throws -> TaskItem {
        let stamp = stampAfter(currentUpdatedAt)
        if dueDate == nil {
            try db.execute(
                sql: """
                    UPDATE tasks SET DueDate = NULL, DueTime = NULL, Repeat = ?, Weekdays = ?,
                        MonthDay = ?, UpdatedAt = ?
                    WHERE id = ?
                    """,
                arguments: [
                    RepeatRule.name(nil), RepeatRule.weekdaysColumn(nil), RepeatRule.monthDayColumn(nil), stamp, id,
                ])
        } else {
            try db.execute(
                sql: "UPDATE tasks SET DueDate = ?, DueTime = ?, UpdatedAt = ? WHERE id = ?",
                arguments: [dueDate, dueTime, stamp, id])
        }
        try reconcile(id, now: now, db)
        try db.execute(
            sql: """
                UPDATE task_reminders SET State = 'dismissed', SnoozedUntil = NULL
                WHERE TaskId = ? AND At IS NOT NULL AND State = 'sent'
                """, arguments: [id])
        return try load(id, db)
    }

    private func insertReminder(_ taskId: Int64, _ reminder: (Int?, String?), stamp: String, _ db: Database) throws {
        // FiredFor stays NULL: reconcile arms it for the task's current due.
        try db.execute(
            sql: """
                INSERT INTO task_reminders (TaskId, OffsetMinutes, At, State, CreatedAt)
                VALUES (?, ?, ?, 'pending', ?)
                """, arguments: [taskId, reminder.0, reminder.1, stamp])
    }

    /// Moves a task's `UpdatedAt` forward for a user's reminder or link write, so an undo snapshot taken
    /// before it is refused rather than overwriting the edit.
    private func touch(_ taskId: Int64, _ db: Database) throws {
        guard
            let previous = try String.fetchOne(db, sql: "SELECT UpdatedAt FROM tasks WHERE id = ?", arguments: [taskId])
        else { throw Self.notFound }
        try db.execute(sql: "UPDATE tasks SET UpdatedAt = ? WHERE id = ?", arguments: [stampAfter(previous), taskId])
    }

    private func taskOfReminder(_ id: Int64, _ db: Database) throws -> Int64 {
        guard
            let taskId = try Int64.fetchOne(db, sql: "SELECT TaskId FROM task_reminders WHERE id = ?", arguments: [id])
        else { throw BadgerError("Reminder not found") }
        return taskId
    }

    private func load(_ id: Int64, _ db: Database) throws -> TaskItem {
        guard let row = try Row.fetchOne(db, sql: "\(selectTasks) WHERE id = ?", arguments: [id]) else {
            throw Self.notFound
        }
        let reminders = try Row.fetchAll(db, sql: "\(selectReminders) WHERE TaskId = ? ORDER BY id", arguments: [id])
        return makeTask(row, reminders: reminders)
    }

    private func makeTask(_ row: Row, reminders: [Row]) -> TaskItem {
        let dueDate: String? = row["DueDate"]
        let dueTime: String? = row["DueTime"]
        let anchor = Self.dueAnchor(dueDate: dueDate, dueTime: dueTime)
        var list = reminders.map { r -> ReminderItem in
            let base = Self.baseFireTime(anchor: anchor, offset: r["OffsetMinutes"], at: r["At"])
            return ReminderItem(
                id: r["id"], taskId: r["TaskId"], syncId: r["SyncId"] ?? "", offsetMinutes: r["OffsetMinutes"],
                at: r["At"], state: ReminderState(rawValue: r["State"]) ?? .pending, snoozedUntil: r["SnoozedUntil"],
                fireAt: Self.effectiveFireTime(base: base, snoozedUntil: r["SnoozedUntil"])?.description,
                createdAt: r["CreatedAt"])
        }
        list.sort { a, b in
            (a.fireAt == nil ? 1 : 0, a.fireAt ?? "", a.id) < (b.fireAt == nil ? 1 : 0, b.fireAt ?? "", b.id)
        }
        return TaskItem(
            id: row["id"], syncId: row["SyncId"] ?? "", title: row["Title"], notes: row["Notes"], done: row["Done"],
            completedAt: row["CompletedAt"], dueDate: dueDate, dueTime: dueTime, repeatRule: row["Repeat"],
            weekdays: RepeatRule.parseWeekdays(row["Weekdays"]), monthDay: row["MonthDay"],
            noteSyncId: row["NoteSyncId"], createdAt: row["CreatedAt"], updatedAt: row["UpdatedAt"], reminders: list)
    }
}

private let selectTasks = """
    SELECT id, Title, Notes, Done, CompletedAt, DueDate, DueTime, Repeat, Weekdays, MonthDay, NoteSyncId, CreatedAt,
        UpdatedAt, SyncId, UpdatedAtUtc
    FROM tasks
    """

private let selectReminders = """
    SELECT id, TaskId, OffsetMinutes, At, State, SnoozedUntil, FiredFor, CreatedAt, SyncId FROM task_reminders
    """
