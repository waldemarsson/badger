import Foundation
import Testing

@testable import BadgerCore

/// Repeat rules run from `tests/fixtures/recurrence-cases.json`, which `recurrence.rs` runs too.
struct RecurrenceTests {
    @Test func localDateMath() throws {
        let date = try #require(LocalDate("2026-11-09"))
        #expect(date.isoWeekday == 1)
        #expect(date.adding(days: -2).description == "2026-11-07")
        #expect(date.adding(days: -2).isoWeekday == 6)
        #expect(date.adding(days: 60).description == "2027-01-08")
        #expect(LocalDate("2028-02-29")?.lastDayOfMonth == 29)
        #expect(LocalDate("2027-02-29") == nil)
        #expect(LocalDate("2026-1-05") == nil)
        #expect(LocalDate("1970-01-01")?.isoWeekday == 4)
        #expect(LocalDate("2026-11-15")?.weekStart.description == "2026-11-09")
    }

    @Test func timestampsParseWithOrWithoutSecondsAndFormatWithMillis() {
        #expect(local("2026-11-09T09:00").description == "2026-11-09T09:00:00.000")
        #expect(local("2026-11-09T09:00:05.250").description == "2026-11-09T09:00:05.250")
        #expect(LocalDateTime("tomorrow") == nil)
        #expect(LocalDateTime("2026-11-09T25:00") == nil)
        #expect(local("2026-11-09T09:05:30").timeOfDay.description == "09:05")
        #expect(local("2026-12-31T23:30").adding(minutes: 45).description == "2027-01-01T00:15:00.000")
    }

    @Test func utcStampIsRFC3339WithMilliseconds() {
        #expect(utcStamp(Date(timeIntervalSince1970: 1_796_895_000.25)) == "2026-12-10T09:30:00.250Z")
    }

    // MARK: - Shared case table

    @Test(arguments: try table().input)
    func ruleInputMatchesSharedCase(_ c: InputCase) throws {
        let build = {
            try RepeatRule.from(repeat: c.input.repeat, weekdays: c.input.weekdays ?? [], monthDay: c.input.monthDay)
        }
        if let error = c.error {
            #expect(c.rule == nil)
            expectError(error) { _ = try build() }
        } else {
            let want = try #require(c.rule).rule()
            #expect(try build() == want)
        }
    }

    @Test(arguments: try table().columns)
    func ruleColumnsMatchSharedCase(_ c: ColumnsCase) throws {
        let rule = try c.rule.rule()
        #expect(RepeatRule.name(rule) == c.columns.repeat)
        #expect(RepeatRule.weekdaysColumn(rule) == c.columns.weekdays)
        #expect(RepeatRule.monthDayColumn(rule) == c.columns.monthDay)
        let back = try RepeatRule.from(
            columns: c.columns.repeat, weekdays: c.columns.weekdays, monthDay: c.columns.monthDay)
        #expect(back == rule)
    }

    @Test(arguments: try table().read)
    func readingColumnsMatchesSharedCase(_ c: ReadCase) throws {
        let read = {
            try RepeatRule.from(
                columns: c.columns.repeat, weekdays: c.columns.weekdays, monthDay: c.columns.monthDay)
        }
        if let error = c.error {
            #expect(c.rule == nil)
            expectError(error) { _ = try read() }
        } else {
            let want = try #require(c.rule).rule()
            #expect(try read() == want)
        }
    }

    @Test(arguments: try table().storedWeekdays)
    func storedWeekdaysMatchSharedCase(_ c: WeekdaysCase) {
        #expect(RepeatRule.parseWeekdays(c.stored) == c.weekdays)
    }

    @Test(arguments: try table().resolveGap)
    func resolveGapMatchesSharedCase(_ c: GapCase) {
        #expect(resolveGap(local(c.at), exists: Self.existsOutside(c.gap)) == local(c.expect))
    }

    @Test(arguments: try table().first)
    func firstOccurrenceMatchesSharedCase(_ c: OccurrenceCase) throws {
        let rule = try #require(try c.rule.rule())
        let time = try #require(TimeOfDay(c.time))
        let got = rule.firstOccurrence(from: local(c.from), at: time, exists: Self.existsOutside(c.gap))
        #expect(got == c.expect.map { local($0) })
    }

    @Test(arguments: try table().next)
    func nextOccurrenceMatchesSharedCase(_ c: OccurrenceCase) throws {
        let rule = try #require(try c.rule.rule())
        let time = try #require(TimeOfDay(c.time))
        let got = rule.nextOccurrence(after: local(c.from), at: time, exists: Self.existsOutside(c.gap))
        #expect(got == c.expect.map { local($0) })
    }

    @Test(arguments: try table().latestDue)
    func latestDueOccurrenceMatchesSharedCase(_ c: OccurrenceCase) throws {
        let rule = try #require(try c.rule.rule())
        let time = try #require(TimeOfDay(c.time))
        let now = local(try #require(c.now))
        let got = rule.latestDueOccurrence(
            since: local(c.from), at: time, now: now, exists: Self.existsOutside(c.gap))
        #expect(got == c.expect.map { local($0) })
    }

    // MARK: - iOS only

    @Test func realAucklandDSTGap() throws {
        // New Zealand springs forward at 02:00 on the last Sunday of September (2026-09-27).
        #expect(!LocalDateTime.existsLocally(local("2026-09-27T02:30")))
        #expect(LocalDateTime.existsLocally(local("2026-09-27T03:00")))
        #expect(resolveGap(local("2026-09-27T02:30")) == local("2026-09-27T03:00"))
        let half = TimeOfDay(checkedHour: 2, minute: 30)
        let onGap = try #require(RepeatRule.daily.nextOccurrence(after: local("2026-09-26T02:30"), at: half))
        #expect(onGap == local("2026-09-27T03:00"))
        #expect(RepeatRule.daily.nextOccurrence(after: onGap, at: half) == local("2026-09-28T02:30"))
    }
}

// MARK: - Shared case table types

extension RecurrenceTests {
    struct Cases: Decodable {
        let input: [InputCase]
        let columns: [ColumnsCase]
        let read: [ReadCase]
        let storedWeekdays: [WeekdaysCase]
        let resolveGap: [GapCase]
        let first: [OccurrenceCase]
        let next: [OccurrenceCase]
        let latestDue: [OccurrenceCase]
    }

    static func table() throws -> Cases {
        try ParserFixtureTests.load("recurrence-cases.json", as: Cases.self)
    }

    /// A rule as the table writes it, built directly rather than through `RepeatRule.from`.
    struct RuleSpec: Decodable, Sendable {
        let `repeat`: String
        let weekdays: [Int]?
        let monthDay: Int?

        func rule() throws -> RepeatRule? {
            switch self.repeat {
            case "none": nil
            case "daily": .daily
            case "weekdays": .weekdays
            case "weekly": .weekly(weekdays ?? [])
            case "monthly": .monthly(try #require(monthDay))
            default: throw BadgerError("no rule named \(self.repeat)")
            }
        }
    }

    struct Columns: Decodable, Sendable {
        let `repeat`: String
        let weekdays: String
        let monthDay: Int?
    }

    /// A case is named in test output by its `name`.
    protocol NamedCase: Decodable, Sendable, CustomTestStringConvertible {
        var name: String { get }
    }

    struct InputCase: NamedCase {
        let name: String
        let input: RuleSpec
        let rule: RuleSpec?
        let error: String?
    }

    struct ColumnsCase: NamedCase {
        let name: String
        let rule: RuleSpec
        let columns: Columns
    }

    struct ReadCase: NamedCase {
        let name: String
        let columns: Columns
        let rule: RuleSpec?
        let error: String?
    }

    struct WeekdaysCase: NamedCase {
        let name: String
        let stored: String
        let weekdays: [Int]
    }

    /// A simulated spring-forward: every time in `hour` on `date` is missing.
    struct Gap: Decodable, Sendable {
        let date: String
        let hour: Int
    }

    static func existsOutside(_ gap: Gap?) -> (LocalDateTime) -> Bool {
        let date = gap.map { local($0.date + "T00:00").date }
        return { !($0.date == date && $0.hour == gap?.hour) }
    }

    struct GapCase: NamedCase {
        let name: String
        let gap: Gap
        let at: String
        let expect: String
    }

    /// `first`: at or after `from`. `next`: after `from`. `latestDue`: in `(from, now]`.
    struct OccurrenceCase: NamedCase {
        let name: String
        let rule: RuleSpec
        let from: String
        let time: String
        let now: String?
        let gap: Gap?
        let expect: String?
    }
}

extension RecurrenceTests.NamedCase {
    var testDescription: String { name }
}
