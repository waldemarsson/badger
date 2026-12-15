import Foundation

/// A user-facing failure with the same wording as the Mac app.
public struct BadgerError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// A calendar date without a time zone (`YYYY-MM-DD`), like every date Badger stores.
public struct LocalDate: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// A real date, else `nil` (no `2026-02-30`).
    public init?(year: Int, month: Int, day: Int) {
        guard (1...12).contains(month), day >= 1, day <= Self.daysInMonth(year: year, month: month) else {
            return nil
        }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Strict `YYYY-MM-DD` (no `2026-1-5`, no `2026-02-30`).
    public init?(_ string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        self.init(year: year, month: month, day: day)
    }

    /// Days since 1970-01-01 (proleptic Gregorian).
    init(daysSinceEpoch: Int) {
        let z = daysSinceEpoch + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        self.year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        self.month = month
        self.day = day
    }

    var daysSinceEpoch: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    public func adding(days: Int) -> LocalDate {
        LocalDate(daysSinceEpoch: daysSinceEpoch + days)
    }

    /// 1 = Monday … 7 = Sunday.
    public var isoWeekday: Int {
        ((daysSinceEpoch % 7 + 7) % 7 + 3) % 7 + 1
    }

    public var isWeekend: Bool { isoWeekday >= 6 }

    /// Monday of this date's week.
    public var weekStart: LocalDate { adding(days: 1 - isoWeekday) }

    public var lastDayOfMonth: Int { Self.daysInMonth(year: year, month: month) }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    public var description: String {
        "\(pad(year, 4))-\(pad(month))-\(pad(day))"
    }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// A wall-clock time of day (`HH:MM`).
public struct TimeOfDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let hour: Int
    public let minute: Int

    public init?(hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    /// For components already known to be in range.
    init(checkedHour hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    /// `HH:MM`, or `HH:MM:SS` with the seconds dropped.
    public init?(_ string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ $0.count == 2 }),
            parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
            let hour = Int(parts[0]), let minute = Int(parts[1])
        else { return nil }
        if parts.count == 3, let second = Int(parts[2]), second > 59 { return nil }
        self.init(hour: hour, minute: minute)
    }

    public var description: String { "\(pad(hour)):\(pad(minute))" }

    public static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }
}

/// Naive local wall-clock time, stored as `YYYY-MM-DDTHH:MM:SS.mmm` so text order is time order
/// and 09:00 stays 09:00 across DST and time-zone changes (the Mac app's format).
public struct LocalDateTime: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let date: LocalDate
    public let hour: Int
    public let minute: Int
    public let second: Int
    public let millisecond: Int

    public init(date: LocalDate, hour: Int = 0, minute: Int = 0, second: Int = 0, millisecond: Int = 0) {
        self.date = date
        self.hour = hour
        self.minute = minute
        self.second = second
        self.millisecond = millisecond
    }

    public init(date: LocalDate, time: TimeOfDay) {
        self.init(date: date, hour: time.hour, minute: time.minute)
    }

    /// `YYYY-MM-DDTHH:MM`, with optional `:SS` and fraction (the Mac's `parse_timestamp`).
    public init?(_ raw: String) {
        let string = raw.trimmingCharacters(in: .whitespaces)
        let halves = string.split(separator: "T", omittingEmptySubsequences: false)
        guard halves.count == 2, let date = LocalDate(String(halves[0])) else { return nil }
        let clock = halves[1].split(separator: ".", omittingEmptySubsequences: false)
        guard clock.count <= 2 else { return nil }
        let parts = clock[0].split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ $0.count == 2 }),
            parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
            let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60
        else { return nil }
        let second = parts.count == 3 ? Int(parts[2]) ?? 99 : 0
        guard second < 60 else { return nil }
        var millisecond = 0
        if clock.count == 2 {
            let fraction = clock[1]
            guard !fraction.isEmpty, fraction.allSatisfy({ $0.isASCII && $0.isNumber }), parts.count == 3 else {
                return nil
            }
            millisecond = Int(String((fraction + "00").prefix(3))) ?? 0
        }
        self.init(date: date, hour: hour, minute: minute, second: second, millisecond: millisecond)
    }

    /// The wall-clock reading of `instant` in `timeZone`.
    public init(_ instant: Date, in timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: instant)
        let date =
            LocalDate(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
            ?? LocalDate(daysSinceEpoch: 0)
        self.init(
            date: date, hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0,
            millisecond: min(999, (c.nanosecond ?? 0) / 1_000_000))
    }

    public var timeOfDay: TimeOfDay {
        TimeOfDay(checkedHour: hour, minute: minute)
    }

    /// `HH:MM` with seconds dropped: the anchor every repeat returns to.
    public var minuteFloor: LocalDateTime { LocalDateTime(date: date, hour: hour, minute: minute) }

    private var totalMilliseconds: Int {
        ((date.daysSinceEpoch * 24 + hour) * 60 + minute) * 60_000 + second * 1000 + millisecond
    }

    private init(totalMilliseconds total: Int) {
        let perDay = 86_400_000
        let days = total >= 0 ? total / perDay : (total - perDay + 1) / perDay
        var rest = total - days * perDay
        let hour = rest / 3_600_000
        rest -= hour * 3_600_000
        let minute = rest / 60_000
        rest -= minute * 60_000
        self.init(
            date: LocalDate(daysSinceEpoch: days), hour: hour, minute: minute, second: rest / 1000,
            millisecond: rest % 1000)
    }

    public func adding(minutes: Int) -> LocalDateTime {
        LocalDateTime(totalMilliseconds: totalMilliseconds + minutes * 60_000)
    }

    public func adding(milliseconds: Int) -> LocalDateTime {
        LocalDateTime(totalMilliseconds: totalMilliseconds + milliseconds)
    }

    /// The instant this wall-clock time means in `timeZone`; `nil` inside a DST gap.
    public func instant(in timeZone: TimeZone = .current) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            year: date.year, month: date.month, day: date.day, hour: hour, minute: minute, second: second,
            nanosecond: millisecond * 1_000_000)
        guard let instant = calendar.date(from: components),
            LocalDateTime(instant, in: timeZone).minuteFloor == minuteFloor
        else { return nil }
        return instant
    }

    /// Whether this time exists on the local clock (false inside a DST gap).
    public static func existsLocally(_ time: LocalDateTime) -> Bool {
        time.instant() != nil
    }

    public var description: String {
        "\(date)T\(pad(hour)):\(pad(minute)):\(pad(second)).\(pad(millisecond, 3))"
    }

    /// `YYYY-MM-DDTHH:MM`.
    public var minuteStamp: String { "\(date)T\(pad(hour)):\(pad(minute))" }

    public static func < (lhs: LocalDateTime, rhs: LocalDateTime) -> Bool {
        lhs.totalMilliseconds < rhs.totalMilliseconds
    }
}

/// RFC 3339 UTC with milliseconds (`2026-12-10T09:30:00.000Z`), the `UpdatedAtUtc` format.
public func utcStamp(_ instant: Date) -> String {
    let utc = LocalDateTime(instant, in: TimeZone(identifier: "UTC") ?? .gmt)
    return "\(utc)Z"
}

func pad(_ value: Int, _ width: Int = 2) -> String {
    let digits = String(abs(value))
    return (value < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
}
