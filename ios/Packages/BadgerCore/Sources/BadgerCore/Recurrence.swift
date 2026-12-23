import Foundation

/// Recurrence rules for repeating tasks, ported from the Mac app (`src-tauri/src/recurrence.rs`).
///
/// A repeating series keeps its `HH:MM` anchor; every occurrence returns to it, moved out of a DST
/// gap when needed. `exists` answers whether a wall-clock time exists locally; it is
/// `LocalDateTime.existsLocally` outside tests.
///
/// Both apps pass the case table in `tests/fixtures/recurrence-cases.json`.
public enum RepeatRule: Hashable, Sendable {
    case daily
    /// Monday to Friday.
    case weekdays
    /// ISO weekdays (1 = Monday … 7 = Sunday), sorted, deduplicated, never empty.
    case weekly([Int])
    /// Day of the month, 1–31; shorter months use their last day.
    case monthly(Int)

    /// How far ahead the occurrence search looks. Every rule matches at least once a month.
    static let searchDays = 400

    /// Builds a rule from user input, with the Mac's validation messages. `none` is `nil`.
    public static func from(repeat name: String, weekdays: [Int], monthDay: Int?) throws -> RepeatRule? {
        switch name {
        case "none": return nil
        case "daily": return .daily
        case "weekdays": return .weekdays
        case "weekly":
            if weekdays.isEmpty { throw BadgerError("Pick at least one weekday") }
            guard weekdays.allSatisfy({ (1...7).contains($0) }) else { throw BadgerError("Invalid weekday") }
            return .weekly(Array(Set(weekdays)).sorted())
        case "monthly":
            guard let day = monthDay, (1...31).contains(day) else {
                throw BadgerError("Pick a day of the month (1–31)")
            }
            return .monthly(day)
        default: throw BadgerError("Invalid repeat")
        }
    }

    /// Reads a rule back from the stored `Repeat`, `Weekdays` and `MonthDay` columns.
    public static func from(columns name: String, weekdays: String, monthDay: Int?) throws -> RepeatRule? {
        try from(repeat: name, weekdays: parseWeekdays(weekdays), monthDay: monthDay)
    }

    /// `Repeat` column value.
    public static func name(_ rule: RepeatRule?) -> String {
        switch rule {
        case nil: "none"
        case .daily: "daily"
        case .weekdays: "weekdays"
        case .weekly: "weekly"
        case .monthly: "monthly"
        }
    }

    /// `Weekdays` column value: `"1,4"` for weekly rules, empty otherwise.
    public static func weekdaysColumn(_ rule: RepeatRule?) -> String {
        if case .weekly(let days) = rule { return days.map(String.init).joined(separator: ",") }
        return ""
    }

    /// `MonthDay` column value.
    public static func monthDayColumn(_ rule: RepeatRule?) -> Int? {
        if case .monthly(let day) = rule { return day }
        return nil
    }

    /// Parses a stored `Weekdays` value; ignores anything that is not 1–7.
    public static func parseWeekdays(_ stored: String) -> [Int] {
        stored.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            .filter { (1...7).contains($0) }
    }

    /// Whether an occurrence falls on `date`.
    public func matches(_ date: LocalDate) -> Bool {
        switch self {
        case .daily: true
        case .weekdays: date.isoWeekday <= 5
        case .weekly(let days): days.contains(date.isoWeekday)
        case .monthly(let day): date.day == min(day, date.lastDayOfMonth)
        }
    }

    private func occurrence(
        on date: LocalDate, at time: TimeOfDay, exists: (LocalDateTime) -> Bool
    ) -> LocalDateTime {
        resolveGap(LocalDateTime(date: date, time: time), exists: exists)
    }

    /// First occurrence at or after `start`.
    public func firstOccurrence(
        from start: LocalDateTime, at time: TimeOfDay,
        exists: (LocalDateTime) -> Bool = LocalDateTime.existsLocally
    ) -> LocalDateTime? {
        for offset in 0..<Self.searchDays {
            let date = start.date.adding(days: offset)
            guard matches(date) else { continue }
            let candidate = occurrence(on: date, at: time, exists: exists)
            if candidate >= start { return candidate }
        }
        return nil
    }

    /// First occurrence strictly after `after`.
    public func nextOccurrence(
        after: LocalDateTime, at time: TimeOfDay,
        exists: (LocalDateTime) -> Bool = LocalDateTime.existsLocally
    ) -> LocalDateTime? {
        for offset in 0..<Self.searchDays {
            let date = after.date.adding(days: offset)
            guard matches(date) else { continue }
            let candidate = occurrence(on: date, at: time, exists: exists)
            if candidate > after { return candidate }
        }
        return nil
    }

    /// The latest occurrence in `(remindAt, now]`, so missed occurrences collapse into one.
    public func latestDueOccurrence(
        since remindAt: LocalDateTime, at time: TimeOfDay, now: LocalDateTime,
        exists: (LocalDateTime) -> Bool = LocalDateTime.existsLocally
    ) -> LocalDateTime? {
        for offset in 0..<Self.searchDays {
            let date = now.date.adding(days: -offset)
            if date < remindAt.date { return nil }
            guard matches(date) else { continue }
            let candidate = occurrence(on: date, at: time, exists: exists)
            if candidate <= remindAt { return nil }
            if candidate <= now { return candidate }
        }
        return nil
    }
}

/// Moves a time that does not exist locally (DST gap) to the first valid minute after it.
public func resolveGap(
    _ time: LocalDateTime, exists: (LocalDateTime) -> Bool = LocalDateTime.existsLocally
) -> LocalDateTime {
    if exists(time) { return time }
    var candidate = time.minuteFloor
    // A gap is at most a few hours; give up after a day and keep the original.
    for _ in 0..<(24 * 60) {
        candidate = candidate.adding(minutes: 1)
        if exists(candidate) { return candidate }
    }
    return time
}
