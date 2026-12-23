import Foundation

/// Pure task helpers ported from the Mac app (`src/lib/tasks.ts`): attention, groups, scopes,
/// labels and reminder presets. `now` is the local wall clock; dates compare as strings.
public enum TaskLists {
    // MARK: Attention

    /// Open and past due: an earlier day, or today with a time that has come.
    public static func isPastDue(_ task: TaskItem, now: LocalDateTime) -> Bool {
        guard !task.done, let due = task.dueDate else { return false }
        let today = now.date.description
        return due < today || (due == today && task.dueTime.map { $0 <= now.timeOfDay.description } == true)
    }

    /// Open with a reminder that was sent and not dismissed.
    public static func hasSentReminder(_ task: TaskItem) -> Bool {
        !task.done && task.reminders.contains { $0.state == .sent }
    }

    /// Open with a pending reminder whose snooze is still in the future.
    public static func hasActiveSnooze(_ task: TaskItem, now: LocalDateTime) -> Bool {
        !task.done
            && task.reminders.contains { reminder in
                guard reminder.state == .pending,
                    let until = reminder.snoozedUntil.flatMap(LocalDateTime.init)
                else { return false }
                return until > now
            }
    }

    /// Counts toward the badge: a sent reminder, or past due without an active future snooze.
    public static func needsAttention(_ task: TaskItem, now: LocalDateTime) -> Bool {
        !task.done && (hasSentReminder(task) || (isPastDue(task, now: now) && !hasActiveSnooze(task, now: now)))
    }

    /// Whether a reminder alert can offer Quick Reschedule: open, dated, and either past due or
    /// firing at due time (early and undated reminders stay snooze/dismiss only).
    public static func canRescheduleReminder(_ task: TaskItem, _ reminder: ReminderItem, now: LocalDateTime) -> Bool {
        !task.done && task.dueDate != nil && (isPastDue(task, now: now) || reminder.offsetMinutes == 0)
    }

    /// The app badge: open tasks that need attention.
    public static func attentionCount(_ tasks: [TaskItem], now: LocalDateTime) -> Int {
        tasks.filter { needsAttention($0, now: now) }.count
    }

    // MARK: Groups

    public enum Group: String, CaseIterable, Sendable {
        case overdue, today, tomorrow, week, later, none, done

        public var label: String {
            switch self {
            case .overdue: "Overdue"
            case .today: "Today"
            case .tomorrow: "Tomorrow"
            case .week: "This week"
            case .later: "Later"
            case .none: "No date"
            case .done: "Completed"
            }
        }
    }

    public struct GroupedTasks: Equatable, Sendable {
        public var group: Group
        public var items: [TaskItem]
    }

    /// Which list group a task sits in. This week runs from the day after tomorrow through Sunday,
    /// so it is empty on Saturdays and Sundays.
    public static func group(of task: TaskItem, now: LocalDateTime) -> Group {
        if task.done { return .done }
        guard let due = task.dueDate else { return .none }
        let today = now.date
        if due < today.description { return .overdue }
        if due == today.description { return .today }
        if due == today.adding(days: 1).description { return .tomorrow }
        return due <= weekEnd(today).description ? .week : .later
    }

    /// Open order: due date, due time (untimed last), created, id.
    public static func openOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        (a.dueDate ?? "9999", a.dueTime ?? "99", a.createdAt, a.id)
            < (b.dueDate ?? "9999", b.dueTime ?? "99", b.createdAt, b.id)
    }

    /// Newest completion first.
    public static func doneOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        (a.completedAt ?? "", a.id) > (b.completedAt ?? "", b.id)
    }

    /// The non-empty open groups in list order.
    public static func grouped(_ tasks: [TaskItem], now: LocalDateTime) -> [GroupedTasks] {
        Group.allCases.filter { $0 != .done }.compactMap { group in
            let items = tasks.filter { self.group(of: $0, now: now) == group }.sorted(by: openOrder)
            return items.isEmpty ? nil : GroupedTasks(group: group, items: items)
        }
    }

    /// Done tasks, newest first, split at this week's Monday.
    public static func completed(_ tasks: [TaskItem], now: LocalDateTime) -> (thisWeek: [TaskItem], older: [TaskItem]) {
        let monday = now.date.weekStart.description
        let done = tasks.filter(\.done).sorted(by: doneOrder)
        let thisWeek = done.filter { String(($0.completedAt ?? "").prefix(10)) >= monday }
        let older = done.filter { String(($0.completedAt ?? "").prefix(10)) < monday }
        return (thisWeek, older)
    }

    /// Today: overdue, due today, or open with a sent reminder, in list order.
    public static func today(_ tasks: [TaskItem], now: LocalDateTime) -> [TaskItem] {
        tasks.filter {
            let group = group(of: $0, now: now)
            return group == .overdue || group == .today || (group != .done && hasSentReminder($0))
        }.sorted(by: openOrder)
    }

    private static func weekEnd(_ day: LocalDate) -> LocalDate { day.weekStart.adding(days: 6) }

    // MARK: Scopes

    public enum Scope: String, CaseIterable, Sendable {
        case all, today, tomorrow, week

        public var label: String {
            switch self {
            case .all: "All"
            case .today: "Today"
            case .tomorrow: "Tomorrow"
            case .week: "This week"
            }
        }

        public var emptyText: String {
            switch self {
            case .all: "Nothing open. Nice."
            case .today: "Nothing due today"
            case .tomorrow: "Nothing due tomorrow"
            case .week: "Nothing due this week"
            }
        }
    }

    public struct ScopeCounts: Equatable, Sendable {
        public var all = 0
        public var today = 0
        public var tomorrow = 0
        public var week = 0
        /// Open tasks in Today that need attention (its red dot).
        public var attention = 0

        public subscript(scope: Scope) -> Int {
            switch scope {
            case .all: all
            case .today: today
            case .tomorrow: tomorrow
            case .week: week
            }
        }
    }

    /// All: everything, completed included. The others are open tasks only and cumulative:
    /// Today = overdue and today, Tomorrow = tomorrow only, This week = overdue through Sunday.
    public static func inScope(_ task: TaskItem, _ scope: Scope, now: LocalDateTime) -> Bool {
        if scope == .all { return true }
        guard !task.done, let due = task.dueDate else { return false }
        let today = now.date
        switch scope {
        case .all: return true
        case .today: return due <= today.description
        case .tomorrow: return due == today.adding(days: 1).description
        case .week: return due <= weekEnd(today).description
        }
    }

    public static func scoped(_ tasks: [TaskItem], _ scope: Scope, now: LocalDateTime) -> [TaskItem] {
        tasks.filter { inScope($0, scope, now: now) }
    }

    public static func scopeCounts(_ tasks: [TaskItem], now: LocalDateTime) -> ScopeCounts {
        let open = tasks.filter { !$0.done }
        let count = { (scope: Scope) in open.filter { inScope($0, scope, now: now) }.count }
        return ScopeCounts(
            all: open.count, today: count(.today), tomorrow: count(.tomorrow), week: count(.week),
            attention: open.filter { inScope($0, .today, now: now) && needsAttention($0, now: now) }.count)
    }

    // MARK: Labels

    /// The relative presets of the Add reminder menu.
    public static let presetOffsets = [0, 15, 60, 1440, 10080]

    /// `At due time`, `15 min before`, `1 hour before`, `2 days before`, `1 week before`.
    public static func offsetLabel(_ minutes: Int) -> String {
        if minutes == 0 { return "At due time" }
        func unit(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s") before" }
        if minutes % 10080 == 0 { return unit(minutes / 10080, "week") }
        if minutes % 1440 == 0 { return unit(minutes / 1440, "day") }
        if minutes % 60 == 0 { return unit(minutes / 60, "hour") }
        return "\(minutes) min before"
    }

    public static func reminderLabel(_ reminder: ReminderItem) -> String {
        reminder.offsetMinutes.map(offsetLabel) ?? "Custom"
    }

    /// `Daily`, `Weekdays`, `Weekly · Mon, Thu`, `Monthly on the 15th`; empty for one-offs.
    public static func repeatLabel(_ task: TaskItem) -> String {
        switch task.repeatRule {
        case "daily": return "Daily"
        case "weekdays": return "Weekdays"
        case "weekly":
            let days = Set(task.weekdays).filter { (1...7).contains($0) }.sorted()
            let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            return days.isEmpty ? "Weekly" : "Weekly · " + days.map { names[$0 - 1] }.joined(separator: ", ")
        case "monthly":
            return task.monthDay.map { "Monthly on the \(ordinal($0))" } ?? "Monthly"
        default: return ""
        }
    }

    private static func ordinal(_ n: Int) -> String {
        let teen = (11...13).contains(n % 100)
        let suffix = teen ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let monthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    /// `Wed 25 Nov` (with the year when it isn't `now`'s).
    public static func formatDay(_ day: String, now: LocalDateTime) -> String {
        guard let date = LocalDate(day) else { return day }
        let year = date.year == now.date.year ? "" : " \(date.year)"
        return "\(dayNames[date.isoWeekday - 1]) \(date.day) \(monthNames[date.month - 1])\(year)"
    }

    /// The due date in quick add's preview: `Today`, `Tomorrow · 09:00` or `Fri 13 Nov · 10:15`.
    /// `fallback` replaces the day when it wasn't typed or picked.
    public static func previewDue(_ day: String, time: String?, fallback: String?, now: LocalDateTime) -> String {
        let tomorrow = now.date.adding(days: 1).description
        let dated = day == now.date.description ? "Today" : day == tomorrow ? "Tomorrow" : formatDay(day, now: now)
        let label = fallback ?? dated
        return time.map { "\(label) · \($0)" } ?? label
    }

    /// `Today 09:00`, `Tomorrow 09:00`, `Yesterday 09:00` or `Fri 27 Nov 10:00`.
    public static func formatWhen(_ stamp: String, now: LocalDateTime) -> String {
        let day = String(stamp.prefix(10))
        let time = String(stamp.dropFirst(11).prefix(5))
        let today = now.date
        if day == today.description { return "Today \(time)" }
        if day == today.adding(days: 1).description { return "Tomorrow \(time)" }
        if day == today.adding(days: -1).description { return "Yesterday \(time)" }
        return "\(formatDay(day, now: now)) \(time)"
    }

    /// What a completion says: `Completed “X”`, or for a repeating task its next due.
    public static func completionMessage(title: String, after: TaskItem, now: LocalDateTime) -> String {
        guard !after.done, let due = after.dueDate else { return "Completed “\(title)”" }
        return "“\(title)” is next due \(formatDay(due, now: now))\(after.dueTime.map { " \($0)" } ?? "")"
    }

    // MARK: Reminder presets

    public struct ReminderPreset: Equatable, Sendable {
        public var offset: Int
        public var label: String
        /// When it would fire, `Added`, or `Needs a due date`.
        public var hint: String
        public var disabled: Bool
    }

    public static func reminderPresets(_ task: TaskItem, now: LocalDateTime) -> [ReminderPreset] {
        let full = task.reminders.count >= TaskRepository.maxReminders
        let anchor = TaskRepository.dueAnchor(dueDate: task.dueDate, dueTime: task.dueTime, exists: { _ in true })
        return presetOffsets.map { offset in
            let taken = task.reminders.contains { $0.offsetMinutes == offset }
            let at = anchor?.adding(minutes: -offset)
            return ReminderPreset(
                offset: offset, label: offsetLabel(offset),
                hint: taken ? "Added" : at.map { formatWhen($0.description, now: now) } ?? "Needs a due date",
                disabled: taken || at == nil || full)
        }
    }
}

/// The in-app snooze menu, matching the Mac (`src/lib/time-phrases.ts`).
public enum SnoozeChoice: String, CaseIterable, Sendable {
    case twentyMinutes, oneHour, threeHours, tomorrow

    public var label: String {
        switch self {
        case .twentyMinutes: "20 min"
        case .oneHour: "1 hour"
        case .threeHours: "3 hours"
        case .tomorrow: "Tomorrow 09:00"
        }
    }

    /// The local time it snoozes to from `instant`: tomorrow 09:00, or n minutes on (to the minute).
    public func until(from instant: Date) -> LocalDateTime {
        let minutes: Int
        switch self {
        case .tomorrow:
            return LocalDateTime(date: LocalDateTime(instant).date.adding(days: 1), hour: 9)
        case .twentyMinutes: minutes = 20
        case .oneHour: minutes = 60
        case .threeHours: minutes = 180
        }
        return snoozeTarget(minutes: minutes, from: instant)
    }
}

/// Quick reschedule options for reminder alerts and task rows, matching Desktop
/// (`src/lib/tasks.ts`).
public enum RescheduleChoice: String, CaseIterable, Sendable {
    case inOneHour, today, tomorrow, weekend, nextWeek, none

    public var label: String {
        switch self {
        case .inOneHour: "+1 hour"
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .weekend: "This weekend"
        case .nextWeek: "Next week"
        case .none: "No date"
        }
    }

    /// Options shown on the sent-reminders strip: `+1 hour`, `Tomorrow`, `This weekend` (Mon–Fri
    /// only, so every choice moves strictly into the future), and `Next week`.
    public static func stripChoices(now: LocalDateTime) -> [RescheduleChoice] {
        now.date.isWeekend ? [.inOneHour, .tomorrow, .nextWeek] : [.inOneHour, .tomorrow, .weekend, .nextWeek]
    }

    /// Options shown on task row menus: `+1 hour`, `Today` when due before today, `Tomorrow`,
    /// `This weekend` (Mon–Fri), `Next week`, and `No date`.
    public static func rowChoices(for task: TaskItem, now: LocalDateTime) -> [RescheduleChoice] {
        var choices: [RescheduleChoice] = [.inOneHour]
        if let due = task.dueDate, due < now.date.description { choices.append(.today) }
        choices.append(.tomorrow)
        if !now.date.isWeekend { choices.append(.weekend) }
        choices.append(.nextWeek)
        choices.append(.none)
        return choices
    }

    /// Short preview of the destination date or time (`11:00`, `Wed`, `Thu 12 Nov`), empty for
    /// `No date`.
    public func hint(now: LocalDateTime) -> String {
        let today = now.date
        switch self {
        case .inOneHour:
            let target =
                now.instant().map { snoozeTarget(minutes: 60, from: $0) }
                ?? now.adding(minutes: 60).minuteFloor
            return target.date == today
                ? target.timeOfDay.description : TaskLists.formatWhen(target.description, now: now)
        case .today:
            return TaskLists.dayNames[today.isoWeekday - 1]
        case .tomorrow:
            return TaskLists.formatDay(today.adding(days: 1).description, now: now)
        case .weekend:
            let day = today.isWeekend ? today : today.adding(days: 6 - today.isoWeekday)
            return day == today
                ? TaskLists.dayNames[day.isoWeekday - 1] : TaskLists.formatDay(day.description, now: now)
        case .nextWeek:
            return TaskLists.formatDay(today.weekStart.adding(days: 7).description, now: now)
        case .none:
            return ""
        }
    }

    /// The `(dueDate, dueTime)` this choice moves `task` to. `+1 hour` advances by 60 real minutes
    /// from `instant` so midnight rollovers and DST gaps never produce a nonexistent minute.
    public func targetDue(for task: TaskItem, now: LocalDateTime, instant: Date) -> (dueDate: String?, dueTime: String?)
    {
        let today = now.date
        switch self {
        case .inOneHour:
            let target = snoozeTarget(minutes: 60, from: instant)
            return (target.date.description, target.timeOfDay.description)
        case .today:
            return (today.description, task.dueTime)
        case .tomorrow:
            return (today.adding(days: 1).description, task.dueTime)
        case .weekend:
            let day = today.isWeekend ? today : today.adding(days: 6 - today.isoWeekday)
            return (day.description, task.dueTime)
        case .nextWeek:
            return (today.weekStart.adding(days: 7).description, task.dueTime)
        case .none:
            return (nil, nil)
        }
    }
}

/// `minutes` of real time after `instant`, on the local clock, to the minute.
public func snoozeTarget(minutes: Int, from instant: Date) -> LocalDateTime {
    LocalDateTime(instant.addingTimeInterval(TimeInterval(minutes * 60))).minuteFloor
}
