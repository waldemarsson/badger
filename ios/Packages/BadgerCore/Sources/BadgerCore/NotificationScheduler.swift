import Foundation
import UserNotifications

/// One local notification for a task reminder, at a wall-clock time (so 09:00 stays 09:00).
public struct ReminderNotification: Equatable, Sendable {
    public var identifier: String
    public var title: String
    public var body: String
    public var fireAt: LocalDateTime
    public var taskSyncId: String
    public var reminderSyncId: String
}

/// The buttons on a reminder notification.
public enum NotificationAction: String, CaseIterable, Sendable {
    case done = "badger.done"
    case snooze15 = "badger.snooze15"
    case snooze60 = "badger.snooze60"

    public var title: String {
        switch self {
        case .done: "Done"
        case .snooze15: "Snooze 15 min"
        case .snooze60: "Snooze 1 hour"
        }
    }

    var snoozeMinutes: Int? {
        switch self {
        case .done: nil
        case .snooze15: 15
        case .snooze60: 60
        }
    }
}

/// What `NotificationScheduler` needs from `UNUserNotificationCenter`, so `swift test` covers
/// scheduling without iOS permission prompts.
public protocol NotificationCenterClient: Sendable {
    func pendingIdentifiers() async -> [String]
    func add(_ notification: ReminderNotification) async throws
    func removePending(_ identifiers: [String]) async
    func setBadgeCount(_ count: Int) async throws
}

/// Keeps iOS local notifications in step with the reminders: the 60 soonest upcoming pending
/// reminders on open tasks are scheduled (Apple keeps at most 64), everything else is cancelled
/// (completed, dismissed, snoozed elsewhere, deleted, changed by sync), and the app badge counts
/// tasks that need attention (overdue or with a sent reminder).
public struct NotificationScheduler: Sendable {
    public static let maxScheduled = 60
    public static let categoryIdentifier = "badger.reminder"
    static let identifierPrefix = "badger.reminder."
    public static let taskKey = "taskSyncId"
    public static let reminderKey = "reminderSyncId"

    let tasks: TaskRepository
    let center: any NotificationCenterClient
    let clock: any BadgerClock

    public init(tasks: TaskRepository, center: any NotificationCenterClient, clock: any BadgerClock) {
        self.tasks = tasks
        self.center = center
        self.clock = clock
    }

    public static func identifier(reminderSyncId: String) -> String { identifierPrefix + reminderSyncId }

    /// The notifications that should be pending now, soonest first.
    public func desired(_ list: [TaskItem]) -> [ReminderNotification] {
        let now = clock.localNow()
        var upcoming: [(LocalDateTime, Int64, ReminderNotification)] = []
        for task in list where !task.done {
            for reminder in task.reminders where reminder.state == .pending {
                guard let fireAt = reminder.fireAt.flatMap(LocalDateTime.init), fireAt > now else { continue }
                let due = TaskRepository.dueAnchor(dueDate: task.dueDate, dueTime: task.dueTime)
                let body =
                    due.map { "Due \(TaskLists.formatWhen($0.description, now: fireAt))" } ?? "Reminder"
                let notification = ReminderNotification(
                    identifier: Self.identifier(reminderSyncId: reminder.syncId), title: task.title, body: body,
                    fireAt: fireAt, taskSyncId: task.syncId, reminderSyncId: reminder.syncId)
                upcoming.append((fireAt, reminder.id, notification))
            }
        }
        return upcoming.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(Self.maxScheduled).map(\.2)
    }

    /// Brings the pending notifications and the badge in line with the store. Returns what is
    /// scheduled.
    @discardableResult
    public func reschedule() async throws -> [ReminderNotification] {
        let list = try tasks.list()
        let wanted = desired(list)
        let keep = Set(wanted.map(\.identifier))
        let stale = await center.pendingIdentifiers().filter {
            $0.hasPrefix(Self.identifierPrefix) && !keep.contains($0)
        }
        if !stale.isEmpty { await center.removePending(stale) }
        for notification in wanted {
            try await center.add(notification)
        }
        try await center.setBadgeCount(TaskLists.attentionCount(list, now: clock.localNow()))
        return wanted
    }

    /// A button tapped on a reminder notification: Done completes the task (a repeating one moves
    /// on), Snooze moves only that reminder. A task or reminder deleted meanwhile is ignored.
    public func handle(_ action: NotificationAction, taskSyncId: String, reminderSyncId: String) async throws {
        if let minutes = action.snoozeMinutes {
            if let id = try tasks.reminderId(syncId: reminderSyncId) {
                try tasks.snoozeReminder(id: id, until: snoozeTarget(minutes: minutes, from: clock.now()))
            }
        } else if let task = try tasks.task(syncId: taskSyncId) {
            _ = try tasks.complete(id: task.id)
        }
        try await reschedule()
    }
}

/// The live `UNUserNotificationCenter`.
public struct UserNotificationCenterClient: NotificationCenterClient {
    public init() {}

    /// Registers the Done / Snooze buttons; call once at launch.
    public static func registerCategories() {
        let actions = NotificationAction.allCases.map {
            UNNotificationAction(identifier: $0.rawValue, title: $0.title, options: [])
        }
        let category = UNNotificationCategory(
            identifier: NotificationScheduler.categoryIdentifier, actions: actions, intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    public func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    public func pendingIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
    }

    public func add(_ notification: ReminderNotification) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.categoryIdentifier = NotificationScheduler.categoryIdentifier
        content.userInfo = [
            NotificationScheduler.taskKey: notification.taskSyncId,
            NotificationScheduler.reminderKey: notification.reminderSyncId,
        ]
        let at = notification.fireAt
        let components = DateComponents(
            year: at.date.year, month: at.date.month, day: at.date.day, hour: at.hour, minute: at.minute)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: notification.identifier, content: content, trigger: trigger))
    }

    public func removePending(_ identifiers: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func setBadgeCount(_ count: Int) async throws {
        try await UNUserNotificationCenter.current().setBadgeCount(count)
    }
}
