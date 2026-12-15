import Foundation

/// R1 · Todoist Split row metadata and the sent reminders strip
/// (`docs/ios-design/DESIGN-CONTRACT.md` §3): one metadata line that omits what the section header
/// already says, and at most two strip rows before `+N more`.
extension TaskLists {
    public enum DueTone: Sendable {
        case danger, warning, muted
    }

    public enum ReminderGlyph: Equatable, Sendable {
        /// A sent, not dismissed reminder (`bell.badge`).
        case sent
        /// Pending reminders; `time` only when the next one fires on the due day at another time.
        case pending(time: String?)
    }

    public struct RowMeta: Equatable, Sendable {
        public var due: String?
        public var dueTone: DueTone
        public var repeats: Bool
        public var reminder: ReminderGlyph?
        /// The Mac task links a note (shown as a pill; opens it once notes arrive in Stage 3).
        public var linkedNote: Bool

        public var isEmpty: Bool { due == nil && !repeats && reminder == nil && !linkedNote }
    }

    /// The row's metadata under `section`; `nil` is a mixed list (Today's Needs attention).
    /// Today and Tomorrow show only a time, This week a weekday, other dated sections a short date,
    /// No date nothing.
    public static func rowMeta(_ task: TaskItem, in section: Group?, now: LocalDateTime) -> RowMeta {
        let tone: DueTone =
            task.done
            ? .muted
            : isPastDue(task, now: now) ? .danger : group(of: task, now: now) == .today ? .warning : .muted
        return RowMeta(
            due: dueText(task, in: section, now: now), dueTone: tone, repeats: task.repeatRule != "none",
            reminder: reminderGlyph(task), linkedNote: task.noteSyncId != nil)
    }

    static func dueText(_ task: TaskItem, in section: Group?, now: LocalDateTime) -> String? {
        guard let due = task.dueDate, let day = LocalDate(due) else { return nil }
        let time = task.dueTime
        func with(_ text: String) -> String { time.map { "\(text) \($0)" } ?? text }
        switch section ?? group(of: task, now: now) {
        case .none: return nil
        case .today: return section == nil ? time ?? "Today" : time
        case .tomorrow: return section == nil ? with("Tomorrow") : time
        case .week: return with(dayNames[day.isoWeekday - 1])
        case .overdue, .later, .done: return with(shortDate(day, now: now))
        }
    }

    /// `10 Nov`, with the year when it isn't `now`'s.
    static func shortDate(_ day: LocalDate, now: LocalDateTime) -> String {
        "\(day.day) \(monthNames[day.month - 1])\(day.year == now.date.year ? "" : " \(day.year)")"
    }

    static func reminderGlyph(_ task: TaskItem) -> ReminderGlyph? {
        if hasSentReminder(task) { return .sent }
        guard let next = task.reminders.first(where: { $0.state == .pending }) else { return nil }
        guard let fire = next.fireAt.flatMap(LocalDateTime.init),
            let anchor = TaskRepository.dueAnchor(dueDate: task.dueDate, dueTime: task.dueTime, exists: { _ in true }),
            fire.date == anchor.date, fire.minuteFloor != anchor.minuteFloor
        else { return .pending(time: nil) }
        return .pending(time: fire.timeOfDay.description)
    }

    // MARK: Sent reminders strip

    public struct SentReminder: Identifiable, Equatable, Sendable {
        public var task: TaskItem
        public var reminder: ReminderItem
        public var id: Int64 { reminder.id }
    }

    /// Rows shown before `+N more`.
    public static let reminderStripLimit = 2

    /// Open tasks' sent reminders, most recently sent first.
    public static func sentReminders(_ tasks: [TaskItem]) -> [SentReminder] {
        tasks.filter { !$0.done }.flatMap { task in
            task.reminders.filter { $0.state == .sent }.map { SentReminder(task: task, reminder: $0) }
        }.sorted { ($0.reminder.fireAt ?? "", $0.id) > ($1.reminder.fireAt ?? "", $1.id) }
    }

    /// The rows to draw and how many the `+N more` row hides (0 when expanded or within the limit).
    public static func reminderStrip(_ sent: [SentReminder], expanded: Bool) -> (
        visible: [SentReminder], hidden: Int
    ) {
        if expanded || sent.count <= reminderStripLimit { return (sent, 0) }
        return (Array(sent.prefix(reminderStripLimit)), sent.count - reminderStripLimit)
    }

    /// `+1 more reminder`, `+3 more reminders`.
    public static func moreRemindersLabel(_ hidden: Int) -> String {
        "+\(hidden) more reminder\(hidden == 1 ? "" : "s")"
    }

    /// `Sent 09:30`, `Sent Yesterday 17:00`; `· overdue` when the task is past due.
    public static func sentLabel(_ sent: SentReminder, now: LocalDateTime) -> String {
        let when = sent.reminder.fireAt.map { stamp in
            stamp.hasPrefix(now.date.description)
                ? " " + String(stamp.dropFirst(11).prefix(5)) : " " + formatWhen(stamp, now: now)
        }
        return "Sent\(when ?? "")\(isPastDue(sent.task, now: now) ? " · overdue" : "")"
    }
}
