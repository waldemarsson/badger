import Foundation
import UserNotifications

/// One local notification for a task reminder, at a wall-clock time (so 09:00 stays 09:00).
public struct ReminderNotification: Equatable, Sendable {
    public var identifier: String
    public var title: String
    public var subtitle: String
    public var body: String
    public var fireAt: LocalDateTime
    public var taskSyncId: String
    public var reminderSyncId: String
    public var category: NotificationCategory
    public var threadIdentifier: String
    public var badge: Int
}

/// Two notification action sets: early/custom/undated reminders offer Snooze Tomorrow 09:00, while
/// at-due/overdue reminders offer Move to tomorrow.
public enum NotificationCategory: String, CaseIterable, Sendable {
    case early = "badger.reminder.early"
    case due = "badger.reminder.due"

    public var actions: [NotificationAction] {
        switch self {
        case .early: [.done, .snooze20, .snooze60, .snoozeTomorrow]
        case .due: [.done, .snooze20, .snooze60, .moveTomorrow]
        }
    }
}

/// The actions on a reminder notification (including swipe-to-dismiss and legacy `badger.snooze15`).
public enum NotificationAction: String, CaseIterable, Sendable {
    case done = "badger.done"
    case snooze20 = "badger.snooze20"
    case snooze60 = "badger.snooze60"
    case snoozeTomorrow = "badger.snoozeTomorrow"
    case moveTomorrow = "badger.moveTomorrow"
    /// Kept to decode responses from pre-upgrade delivered notifications.
    case snooze15 = "badger.snooze15"
    /// Mapped from `UNNotificationDismissActionIdentifier` via `init?(actionIdentifier:)`.
    case dismiss = "badger.dismiss"

    public init?(actionIdentifier: String) {
        if actionIdentifier == UNNotificationDismissActionIdentifier {
            self = .dismiss
        } else {
            self.init(rawValue: actionIdentifier)
        }
    }

    public var title: String {
        switch self {
        case .done: "Done"
        case .snooze20: "Snooze 20 min"
        case .snooze60: "Snooze 1 hour"
        case .snoozeTomorrow: "Snooze Tomorrow 09:00"
        case .moveTomorrow: "Move to tomorrow"
        case .snooze15: "Snooze 15 min"
        case .dismiss: "Dismiss"
        }
    }

    public var systemImage: String {
        switch self {
        case .done: "checkmark.circle"
        case .snooze20, .snooze60, .snooze15: "clock"
        case .snoozeTomorrow, .moveTomorrow: "sunrise"
        case .dismiss: "xmark"
        }
    }

    var snoozeChoice: SnoozeChoice? {
        switch self {
        case .snooze20: .twentyMinutes
        case .snooze60: .oneHour
        case .snoozeTomorrow: .tomorrow
        case .done, .moveTomorrow, .snooze15, .dismiss: nil
        }
    }
}

/// What `NotificationScheduler` needs from `UNUserNotificationCenter`, so `swift test` covers
/// scheduling without iOS permission prompts.
public protocol NotificationCenterClient: Sendable {
    /// Asks for permission if iOS hasn't asked yet; whether notifications are allowed.
    func requestAuthorization() async throws -> Bool
    func pendingIdentifiers() async -> [String]
    func deliveredIdentifiers() async -> [String]
    func add(_ notification: ReminderNotification) async throws
    func add(_ notification: DailyNotificationRequest) async throws
    func removePending(_ identifiers: [String]) async
    func removeDelivered(_ identifiers: [String]) async
    func setBadgeCount(_ count: Int) async throws
}

/// Keeps iOS local notifications in step with the reminders: the 60 soonest upcoming pending
/// reminders on open tasks are scheduled (Apple keeps at most 64), stale pending and delivered
/// notifications are cleared (completed, dismissed, snoozed elsewhere, deleted, changed by sync),
/// and the app badge counts tasks that need attention (overdue without an active snooze, or with a
/// sent reminder). The optional daily notifications (`DailyNotification`) are kept the same way, a
/// week ahead; while either is on, only the 50 soonest reminders are scheduled.
public struct NotificationScheduler: Sendable {
    public static let maxScheduled = 60
    /// Leaves 14 of iOS's 64 for a week of both daily notifications.
    public static let maxScheduledWithDaily = 50
    static let identifierPrefix = "badger.reminder."
    public static let taskKey = "taskSyncId"
    public static let reminderKey = "reminderSyncId"
    public static let dailyKey = "daily"
    static let maxBodyNoteCharacters = 160

    let tasks: TaskRepository
    let notes: NoteRepository?
    let handovers: HandoverRepository
    let settings: SettingsRepository
    let center: any NotificationCenterClient
    let clock: any BadgerClock
    private let passes = SerialPasses()

    public init(
        tasks: TaskRepository, notes: NoteRepository? = nil, handovers: HandoverRepository,
        settings: SettingsRepository, center: any NotificationCenterClient, clock: any BadgerClock
    ) {
        self.tasks = tasks
        self.notes = notes
        self.handovers = handovers
        self.settings = settings
        self.center = center
        self.clock = clock
    }

    public static func identifier(reminderSyncId: String) -> String { identifierPrefix + reminderSyncId }

    /// The reminder notifications that should be pending now, soonest first.
    private func desired(
        _ list: [TaskItem], noteTitles: [String: String], limit: Int, now: LocalDateTime
    ) -> [ReminderNotification] {
        var upcoming: [(LocalDateTime, Int64, ReminderNotification)] = []
        for task in list where !task.done {
            let linkedTitle = task.noteSyncId.flatMap { noteTitles[$0] }
            for reminder in task.reminders where reminder.state == .pending {
                guard let fireAt = reminder.fireAt.flatMap(LocalDateTime.init), fireAt > now else { continue }
                let category: NotificationCategory =
                    TaskLists.canRescheduleReminder(task, reminder, now: fireAt) ? .due : .early
                let notification = ReminderNotification(
                    identifier: Self.identifier(reminderSyncId: reminder.syncId),
                    title: task.title,
                    subtitle: Self.formatSubtitle(task, reminder: reminder, fireAt: fireAt),
                    body: Self.formatBody(notes: task.notes, noteTitle: linkedTitle),
                    fireAt: fireAt,
                    taskSyncId: task.syncId,
                    reminderSyncId: reminder.syncId,
                    category: category,
                    threadIdentifier: task.syncId,
                    badge: Self.projectedBadgeCount(list, at: fireAt))
                upcoming.append((fireAt, reminder.id, notification))
            }
        }
        return upcoming.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(limit).map(\.2)
    }

    /// The daily notifications that should be pending now: the next seven days of each one that is
    /// on, each worked out for its own day.
    private func desiredDaily(
        _ on: [(kind: DailyNotification, time: TimeOfDay)], tasks: [TaskItem], handovers: [Handover],
        now: LocalDateTime
    ) -> [DailyNotificationRequest] {
        on.flatMap { kind, time in
            // Today counts only until its time has come.
            let first = LocalDateTime(date: now.date, time: time) > now ? 0 : 1
            return (first..<first + DailyNotification.daysAhead).compactMap { offset in
                kind.request(on: now.date.adding(days: offset), at: time, tasks: tasks, handovers: handovers)
            }
        }
    }

    /// Brings the pending notifications, delivered notifications and badge in line with the store.
    /// Returns the scheduled reminders. Passes run one at a time, so one that read the store before
    /// a change can't put back what a later one removed.
    @discardableResult
    public func reschedule() async throws -> [ReminderNotification] {
        try await passes.run { try await runPass() }
    }

    private func runPass() async throws -> [ReminderNotification] {
        let now = clock.localNow()
        let list = try tasks.list()
        let noteTitles = (try? notes?.titlesBySyncId()) ?? [:]
        let allHandovers = try handovers.list()
        let daily = try DailyNotification.allCases.compactMap { kind in
            let setting = try settings.dailyNotification(kind)
            return setting.isOn ? (kind: kind, time: setting.time) : nil
        }
        let wanted = desired(
            list, noteTitles: noteTitles, limit: daily.isEmpty ? Self.maxScheduled : Self.maxScheduledWithDaily,
            now: now)
        let wantedDaily = desiredDaily(daily, tasks: list, handovers: allHandovers, now: now)
        let ownPrefixes = [Self.identifierPrefix] + DailyNotification.allCases.map(\.identifierPrefix)
        let isOwn = { (identifier: String) in ownPrefixes.contains { identifier.hasPrefix($0) } }
        let keepPending = Set(wanted.map(\.identifier) + wantedDaily.map(\.identifier))
        let stalePending = await center.pendingIdentifiers().filter { isOwn($0) && !keepPending.contains($0) }
        if !stalePending.isEmpty { await center.removePending(stalePending) }

        var validDelivered = Set<String>()
        for task in list where !task.done {
            for reminder in task.reminders {
                let isValid =
                    reminder.state == .sent
                    || (reminder.state == .pending
                        && reminder.fireAt.flatMap(LocalDateTime.init).map { $0 <= now } == true)
                if isValid {
                    validDelivered.insert(Self.identifier(reminderSyncId: reminder.syncId))
                }
            }
        }
        // A delivered daily notification stays for its own day, while it still has something to say.
        for (kind, time) in daily {
            if let today = kind.request(on: now.date, at: time, tasks: list, handovers: allHandovers) {
                validDelivered.insert(today.identifier)
            }
        }
        let staleDelivered = await center.deliveredIdentifiers().filter { isOwn($0) && !validDelivered.contains($0) }
        if !staleDelivered.isEmpty { await center.removeDelivered(staleDelivered) }

        for notification in wanted {
            try await center.add(notification)
        }
        try await center.setBadgeCount(TaskLists.attentionCount(list, now: now))
        for notification in wantedDaily {
            try await center.add(notification)
        }
        return wanted
    }

    /// Handles a notification action or swipe-to-dismiss. A task or reminder deleted meanwhile is
    /// ignored. Lock-screen Done bypasses `CompletionHoldback` so background sync pushes at once.
    public func handle(_ action: NotificationAction, taskSyncId: String, reminderSyncId: String) async throws {
        switch action {
        case .done:
            if let task = try tasks.task(syncId: taskSyncId) {
                _ = try tasks.complete(id: task.id, holdBack: false)
            }
        case .moveTomorrow:
            if let task = try tasks.task(syncId: taskSyncId), !task.done {
                _ = try tasks.reschedule(id: task.id, .tomorrow)
            }
        case .snooze20, .snooze60, .snoozeTomorrow:
            if let choice = action.snoozeChoice, let id = try tasks.reminderId(syncId: reminderSyncId) {
                _ = try tasks.snoozeReminder(id: id, choice)
            }
        case .snooze15:
            if let id = try tasks.reminderId(syncId: reminderSyncId) {
                _ = try tasks.snoozeReminder(id: id, until: snoozeTarget(minutes: 15, from: clock.now()))
            }
        case .dismiss:
            let now = clock.localNow()
            if let task = try tasks.task(syncId: taskSyncId), !task.done,
                let reminder = task.reminders.first(where: { $0.syncId == reminderSyncId })
            {
                let isDuePending =
                    reminder.state == .pending
                    && reminder.fireAt.flatMap(LocalDateTime.init).map { $0 <= now } == true
                if reminder.state == .sent || isDuePending {
                    _ = try tasks.dismissReminder(id: reminder.id)
                }
            }
        }
        try await reschedule()
    }

    // MARK: Formatting & projection

    static func formatSubtitle(_ task: TaskItem, reminder: ReminderItem, fireAt: LocalDateTime) -> String {
        let dueText = formatDue(task, now: fireAt)
        var text: String
        if reminder.snoozedUntil != nil {
            text = dueText.map { "Snoozed · Due \($0)" } ?? "Snoozed"
        } else if let offset = reminder.offsetMinutes, offset > 0 {
            text = dueText.map { "\(TaskLists.offsetLabel(offset)) · Due \($0)" } ?? TaskLists.offsetLabel(offset)
        } else {
            text = dueText.map { "Due \($0)" } ?? "Reminder"
        }
        if let repeatName = shortRepeatLabel(task) {
            text += " · \(repeatName)"
        }
        return text
    }

    private static func formatDue(_ task: TaskItem, now: LocalDateTime) -> String? {
        guard let due = TaskRepository.dueAnchor(dueDate: task.dueDate, dueTime: task.dueTime) else { return nil }
        if task.dueTime != nil {
            return TaskLists.formatWhen(due.description, now: now)
        }
        let today = now.date
        if due.date == today { return "Today" }
        if due.date == today.adding(days: 1) { return "Tomorrow" }
        if due.date == today.adding(days: -1) { return "Yesterday" }
        return TaskLists.formatDay(due.date.description, now: now)
    }

    private static func shortRepeatLabel(_ task: TaskItem) -> String? {
        switch task.repeatRule {
        case "daily": "Daily"
        case "weekdays": "Weekdays"
        case "weekly": "Weekly"
        case "monthly": "Monthly"
        default: nil
        }
    }

    static func formatBody(notes: String?, noteTitle: String?) -> String {
        var parts: [String] = []
        if let notes {
            let lines =
                notes
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !lines.isEmpty {
                let truncatedLines = lines.count > 2
                var snippet = lines.prefix(2).joined(separator: "\n")
                if snippet.count > maxBodyNoteCharacters
                    || (truncatedLines && snippet.count == maxBodyNoteCharacters)
                {
                    snippet = String(snippet.prefix(maxBodyNoteCharacters - 1))
                    while snippet.last?.isWhitespace == true { snippet.removeLast() }
                    snippet += "…"
                } else if truncatedLines {
                    snippet += "…"
                }
                parts.append(snippet)
            }
        }
        if let noteTitle = noteTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !noteTitle.isEmpty {
            parts.append("Note: \(noteTitle)")
        }
        return parts.joined(separator: "\n")
    }

    /// Best-effort attention count when `targetFireAt` arrives while Badger is closed.
    static func projectedBadgeCount(_ tasks: [TaskItem], at targetFireAt: LocalDateTime) -> Int {
        tasks.filter { task in
            guard !task.done else { return false }
            if TaskLists.hasSentReminder(task) { return true }
            let hasDuePendingReminder = task.reminders.contains { reminder in
                guard reminder.state == .pending,
                    let fire = reminder.fireAt.flatMap(LocalDateTime.init)
                else { return false }
                return fire <= targetFireAt
            }
            if hasDuePendingReminder { return true }
            return TaskLists.isPastDue(task, now: targetFireAt)
                && !TaskLists.hasActiveSnooze(task, now: targetFireAt)
        }.count
    }
}

/// Runs async passes one after another, in the order they were asked for.
private actor SerialPasses {
    private var last: Task<Void, Never>?

    func run<T: Sendable>(_ pass: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let task = Task {
            await previous?.value
            return try await pass()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }
}

/// The live `UNUserNotificationCenter`.
public struct UserNotificationCenterClient: NotificationCenterClient {
    public init() {}

    /// Pure builder for the two notification categories so unit tests can inspect exact payloads.
    public static func categories() -> Set<UNNotificationCategory> {
        Set(
            NotificationCategory.allCases.map { category in
                let actions = category.actions.map { action in
                    UNNotificationAction(
                        identifier: action.rawValue,
                        title: action.title,
                        options: [],
                        icon: UNNotificationActionIcon(systemImageName: action.systemImage))
                }
                return UNNotificationCategory(
                    identifier: category.rawValue,
                    actions: actions,
                    intentIdentifiers: [],
                    options: [.customDismissAction])
            })
    }

    /// Pure builder for `UNMutableNotificationContent` so unit tests can inspect exact payloads.
    public static func makeContent(for notification: ReminderNotification) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.subtitle
        content.body = notification.body
        content.sound = .default
        content.categoryIdentifier = notification.category.rawValue
        content.threadIdentifier = notification.threadIdentifier
        content.badge = NSNumber(value: notification.badge)
        content.interruptionLevel = .active
        content.userInfo = [
            NotificationScheduler.taskKey: notification.taskSyncId,
            NotificationScheduler.reminderKey: notification.reminderSyncId,
        ]
        return content
    }

    /// A daily notification's content: no action buttons and no badge.
    public static func makeContent(for notification: DailyNotificationRequest) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.subtitle
        content.body = notification.body
        content.sound = .default
        content.threadIdentifier = notification.kind.rawValue
        content.interruptionLevel = .active
        content.userInfo = [NotificationScheduler.dailyKey: notification.kind.rawValue]
        return content
    }

    /// Fires at `time` on the wall clock: no time zone, so 08:30 stays 08:30 wherever the iPhone is.
    static func makeTrigger(at time: LocalDateTime) -> UNCalendarNotificationTrigger {
        let components = DateComponents(
            year: time.date.year, month: time.date.month, day: time.date.day, hour: time.hour, minute: time.minute)
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    /// Registers the two reminder categories; call once at launch.
    public static func registerCategories() {
        UNUserNotificationCenter.current().setNotificationCategories(categories())
    }

    public func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    public func pendingIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier)
    }

    public func deliveredIdentifiers() async -> [String] {
        await UNUserNotificationCenter.current().deliveredNotifications().map(\.request.identifier)
    }

    public func add(_ notification: ReminderNotification) async throws {
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: notification.identifier, content: Self.makeContent(for: notification),
                trigger: Self.makeTrigger(at: notification.fireAt)))
    }

    public func add(_ notification: DailyNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: notification.identifier, content: Self.makeContent(for: notification),
                trigger: Self.makeTrigger(at: notification.fireAt)))
    }

    public func removePending(_ identifiers: [String]) async {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func removeDelivered(_ identifiers: [String]) async {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    public func setBadgeCount(_ count: Int) async throws {
        try await UNUserNotificationCenter.current().setBadgeCount(count)
    }
}
