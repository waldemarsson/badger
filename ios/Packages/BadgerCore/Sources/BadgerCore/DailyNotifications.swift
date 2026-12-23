import Foundation

/// The two optional daily notifications. Both are off until turned on in Settings.
public enum DailyNotification: String, CaseIterable, Sendable {
    /// Every day: overdue and due-today tasks and a waiting handover; skipped when there is nothing.
    case morningDigest
    /// Monday to Friday, while that day's handover is empty.
    case handoverReminder

    /// How many days ahead both are scheduled, for when the app isn't opened.
    static let daysAhead = 7
    static let maxTitles = 3

    public var title: String {
        switch self {
        case .morningDigest: "Morning digest"
        case .handoverReminder: "Handover reminder"
        }
    }

    public var defaultTime: TimeOfDay {
        switch self {
        case .morningDigest: TimeOfDay(checkedHour: 8, minute: 30)
        case .handoverReminder: TimeOfDay(checkedHour: 16, minute: 45)
        }
    }

    var identifierPrefix: String { "badger.daily.\(rawValue)." }

    func identifier(on day: LocalDate) -> String { identifierPrefix + day.description }

    /// What to say on `day` at `time`, judged from today's data; `nil` when there is nothing to say.
    func request(on day: LocalDate, at time: TimeOfDay, tasks: [TaskItem], handovers: [Handover])
        -> DailyNotificationRequest?
    {
        let fireAt = resolveGap(LocalDateTime(date: day, time: time))
        switch self {
        case .morningDigest:
            let due = TaskLists.grouped(tasks, now: fireAt).filter { $0.group == .overdue || $0.group == .today }
            let waiting = HandoverRepository.selectIncoming(handovers, today: day)
            guard !due.isEmpty || waiting != nil else { return nil }
            let counts = due.map { "\($0.items.count) \($0.group == .overdue ? "overdue" : "due today")" }
            // The handover first: a collapsed banner shows only two lines of the body.
            let handover = waiting.map { "Handover waiting from \(TaskLists.formatDay($0.date, now: fireAt))" }
            let titles = due.flatMap(\.items).prefix(Self.maxTitles).map(\.title).joined(separator: " · ")
            let lines = [handover, titles].compactMap(\.self).filter { !$0.isEmpty }
            return DailyNotificationRequest(
                kind: self, identifier: identifier(on: day), title: title,
                subtitle: counts.joined(separator: " · "), body: lines.joined(separator: "\n"), fireAt: fireAt)
        case .handoverReminder:
            let written = handovers.contains {
                $0.date == day.description && !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard !day.isWeekend, !written else { return nil }
            return DailyNotificationRequest(
                kind: self, identifier: identifier(on: day), title: "Write today's handover", subtitle: "",
                body: "What should tomorrow know?", fireAt: fireAt)
        }
    }
}

/// Whether a daily notification is on, and when it comes. Stored on this iPhone only.
public struct DailyNotificationSetting: Equatable, Sendable {
    public var isOn: Bool
    public var time: TimeOfDay
}

/// One day's digest or handover reminder. It has no badge, so it leaves the app's as it is.
public struct DailyNotificationRequest: Equatable, Sendable {
    public var kind: DailyNotification
    public var identifier: String
    public var title: String
    public var subtitle: String
    public var body: String
    public var fireAt: LocalDateTime
}
