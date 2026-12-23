import Foundation
import os

public enum ReminderState: String, Sendable, Codable {
    case pending, sent, dismissed
}

/// A task with its reminders. Dates are the stored strings: `dueDate` `YYYY-MM-DD`, `dueTime`
/// `HH:MM`, timestamps naive local `YYYY-MM-DDTHH:MM:SS.mmm` (the Mac app's formats).
public struct TaskItem: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var syncId: String
    public var title: String
    public var notes: String?
    public var done: Bool
    public var completedAt: String?
    public var dueDate: String?
    public var dueTime: String?
    /// `none|daily|weekdays|weekly|monthly`
    public var repeatRule: String
    /// ISO weekdays (1 = Monday … 7 = Sunday); only set for weekly rules.
    public var weekdays: [Int]
    public var monthDay: Int?
    /// The linked note's `SyncId`; that note may not have synced here yet.
    public var noteSyncId: String?
    public var createdAt: String
    public var updatedAt: String
    /// By fire time (reminders without one last), then id.
    public var reminders: [ReminderItem]

    public init(
        id: Int64, syncId: String = "", title: String, notes: String? = nil, done: Bool = false,
        completedAt: String? = nil, dueDate: String? = nil, dueTime: String? = nil, repeatRule: String = "none",
        weekdays: [Int] = [], monthDay: Int? = nil, noteSyncId: String? = nil, createdAt: String = "",
        updatedAt: String = "", reminders: [ReminderItem] = []
    ) {
        self.id = id
        self.syncId = syncId
        self.title = title
        self.notes = notes
        self.done = done
        self.completedAt = completedAt
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.repeatRule = repeatRule
        self.weekdays = weekdays
        self.monthDay = monthDay
        self.noteSyncId = noteSyncId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.reminders = reminders
    }
}

public struct ReminderItem: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var taskId: Int64
    public var syncId: String
    /// Relative: minutes before the due (0 = at due time).
    public var offsetMinutes: Int?
    /// Custom: a local timestamp.
    public var at: String?
    public var state: ReminderState
    public var snoozedUntil: String?
    /// When it fires (or fired): the snooze, else its due-relative or custom time. `nil` for a
    /// relative reminder on a task without a due date ("Needs a due date").
    public var fireAt: String?
    public var createdAt: String

    public init(
        id: Int64, taskId: Int64, syncId: String = "", offsetMinutes: Int? = nil, at: String? = nil,
        state: ReminderState = .pending, snoozedUntil: String? = nil, fireAt: String? = nil, createdAt: String = ""
    ) {
        self.id = id
        self.taskId = taskId
        self.syncId = syncId
        self.offsetMinutes = offsetMinutes
        self.at = at
        self.state = state
        self.snoozedUntil = snoozedUntil
        self.fireAt = fireAt
        self.createdAt = createdAt
    }
}

/// What the create and edit forms send. Update replaces every field here. The linked note isn't one
/// of them, so an edit always keeps it: only `TaskRepository.create`, `link` and `unlink` set it.
public struct TaskInput: Equatable, Sendable {
    public var title: String
    public var notes: String?
    public var dueDate: String?
    public var dueTime: String?
    public var repeatRule: String
    /// Weekly: ISO weekdays; empty means the due date's weekday.
    public var weekdays: [Int]
    /// Monthly: 1–31; `nil` means the due date's day.
    public var monthDay: Int?

    public init(
        title: String, notes: String? = nil, dueDate: String? = nil, dueTime: String? = nil,
        repeatRule: String = "none", weekdays: [Int] = [], monthDay: Int? = nil
    ) {
        self.title = title
        self.notes = notes
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.repeatRule = repeatRule
        self.weekdays = weekdays
        self.monthDay = monthDay
    }

    /// The input that leaves `task` as it is.
    public init(_ task: TaskItem) {
        self.init(
            title: task.title, notes: task.notes, dueDate: task.dueDate, dueTime: task.dueTime,
            repeatRule: task.repeatRule, weekdays: task.weekdays, monthDay: task.monthDay)
    }
}

/// One reminder from the forms: exactly one of `offsetMinutes` (relative) or `at` (custom).
public struct ReminderInput: Equatable, Sendable {
    public var offsetMinutes: Int?
    public var at: String?

    public init(offsetMinutes: Int? = nil, at: String? = nil) {
        self.offsetMinutes = offsetMinutes
        self.at = at
    }

    public static func offset(_ minutes: Int) -> ReminderInput { ReminderInput(offsetMinutes: minutes) }
    public static func at(_ time: String) -> ReminderInput { ReminderInput(at: time) }
}

/// `complete`'s answer: the task as it is now, and what undo needs to put it back (`nil` when the
/// task was already done).
public struct TaskCompletion: Equatable, Sendable {
    public var task: TaskItem
    public var undo: TaskUndo?
}

/// The pre-completion state of a task and its reminders.
public struct TaskUndo: Equatable, Sendable {
    public var taskId: Int64
    /// `UpdatedAt` written by the completion: undo applies only while it's unchanged.
    public var completedUpdatedAt: String
    /// `UpdatedAtUtc` after the completion: iCloud Sync may change the task without touching
    /// `UpdatedAt`'s text, so undo checks this too.
    public var completedUpdatedAtUtc: String?
    /// What the completion left: undo also requires the task to still look like that.
    public var completedDone: Bool
    public var completedDueDate: String?
    public var done: Bool
    public var completedAt: String?
    public var dueDate: String?
    public var dueTime: String?
    public var reminders: [ReminderUndo]
}

public struct ReminderUndo: Equatable, Sendable {
    public var id: Int64
    public var state: ReminderState
    public var snoozedUntil: String?
    public var firedFor: String?
}

/// A reminder the "fire due" step just marked sent.
public struct FiredReminder: Equatable, Sendable {
    public var reminderId: Int64
    public var taskId: Int64
    public var taskTitle: String
    public var fireAt: LocalDateTime
}

/// What one "fire due" step did: reminders sent, and tasks whose stale reminders were reconciled.
public struct DueRun: Equatable, Sendable {
    public var fired: [FiredReminder] = []
    public var reconciled: [Int64] = []
}

/// Tasks completed within the Undo window, by `SyncId`: sync holds them (and their reminders)
/// back until it closes, so an undone completion never reaches the Mac.
public final class CompletionHoldback: Sendable {
    public static let window: TimeInterval = 5
    private let clock: any BadgerClock
    private let held = OSAllocatedUnfairLock<[String: Date]>(initialState: [:])

    public init(clock: any BadgerClock) {
        self.clock = clock
    }

    public func hold(_ syncId: String) {
        let now = clock.now()
        held.withLock { $0[syncId] = now }
    }

    /// The `SyncId`s still inside the window.
    public func current() -> Set<String> {
        let now = clock.now()
        return held.withLock { held in
            held = held.filter { now.timeIntervalSince($0.value) < Self.window }
            return Set(held.keys)
        }
    }
}
