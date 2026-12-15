import Foundation
import Testing

@testable import BadgerCore

/// Test vectors ported from `src-tauri/src/recurrence.rs`. 2026-11-07 is a Saturday, 2026-11-09 a Monday.
struct RecurrenceTests {
    private let always: (LocalDateTime) -> Bool = { _ in true }
    private let nine = TimeOfDay(checkedHour: 9, minute: 0)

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

    @Test func ruleInputValidation() throws {
        #expect(try RepeatRule.from(repeat: "none", weekdays: [], monthDay: nil) == nil)
        #expect(try RepeatRule.from(repeat: "weekly", weekdays: [4, 1, 4], monthDay: nil) == .weekly([1, 4]))
        expectError("Pick at least one weekday") {
            _ = try RepeatRule.from(repeat: "weekly", weekdays: [], monthDay: nil)
        }
        expectError("Invalid weekday") { _ = try RepeatRule.from(repeat: "weekly", weekdays: [8], monthDay: nil) }
        expectError("Pick a day of the month (1–31)") {
            _ = try RepeatRule.from(repeat: "monthly", weekdays: [], monthDay: 32)
        }
        expectError("Pick a day of the month (1–31)") {
            _ = try RepeatRule.from(repeat: "monthly", weekdays: [], monthDay: 0)
        }
        expectError("Invalid repeat") { _ = try RepeatRule.from(repeat: "hourly", weekdays: [], monthDay: nil) }
    }

    @Test func ruleColumnsRoundTrip() throws {
        for rule in [nil, RepeatRule.daily, .weekdays, .weekly([1, 4]), .monthly(31)] {
            let back = try RepeatRule.from(
                columns: RepeatRule.name(rule), weekdays: RepeatRule.weekdaysColumn(rule),
                monthDay: RepeatRule.monthDayColumn(rule))
            #expect(back == rule)
        }
        #expect(RepeatRule.weekdaysColumn(.weekly([1, 4])) == "1,4")
    }

    @Test func firstOccurrenceMovesOntoAMatchingDay() {
        let sat = local("2026-11-07T09:00")
        #expect(RepeatRule.weekdays.firstOccurrence(from: sat, at: nine, exists: always) == local("2026-11-09T09:00"))
        let mon = local("2026-11-09T09:00")
        #expect(RepeatRule.weekdays.firstOccurrence(from: mon, at: nine, exists: always) == mon)
        #expect(
            RepeatRule.weekly([4]).firstOccurrence(from: mon, at: nine, exists: always) == local("2026-11-12T09:00"))
        let ten = TimeOfDay(checkedHour: 10, minute: 0)
        #expect(
            RepeatRule.monthly(15).firstOccurrence(from: local("2026-11-20T10:00"), at: ten, exists: always)
                == local("2026-12-15T10:00"))
    }

    @Test func nextDailyIsStrictlyAfter() {
        #expect(
            RepeatRule.daily.nextOccurrence(after: local("2026-11-08T09:00"), at: nine) == local("2026-11-09T09:00"))
        #expect(
            RepeatRule.daily.nextOccurrence(after: local("2026-11-08T08:59"), at: nine) == local("2026-11-08T09:00"))
    }

    @Test func nextWeekdaysSkipsTheWeekend() {
        #expect(
            RepeatRule.weekdays.nextOccurrence(after: local("2026-11-06T09:00"), at: nine) == local("2026-11-09T09:00"))
    }

    @Test func nextWeeklyMonAndThu() throws {
        let rule = RepeatRule.weekly([1, 4])
        let thu = try #require(rule.nextOccurrence(after: local("2026-11-09T09:00"), at: nine))
        #expect(thu == local("2026-11-12T09:00"))
        #expect(rule.nextOccurrence(after: thu, at: nine) == local("2026-11-16T09:00"))
    }

    @Test func monthlyOnThe31stClampsThroughFebruaryAndReturns() {
        let rule = RepeatRule.monthly(31)
        let step = { (from: String) in rule.nextOccurrence(after: local(from), at: nine, exists: always) }
        #expect(step("2027-01-31T09:00") == local("2027-02-28T09:00"))
        #expect(step("2027-02-28T09:00") == local("2027-03-31T09:00"))
        #expect(step("2027-03-31T09:00") == local("2027-04-30T09:00"))
        #expect(step("2027-04-30T09:00") == local("2027-05-31T09:00"))
        #expect(step("2028-01-31T09:00") == local("2028-02-29T09:00"))
        #expect(step("2028-02-29T09:00") == local("2028-03-31T09:00"))
    }

    @Test func nextAfterASnoozeReturnsToTimeOfDay() {
        #expect(
            RepeatRule.daily.nextOccurrence(after: local("2026-11-08T10:00"), at: nine) == local("2026-11-09T09:00"))
    }

    @Test func latestDueOccurrenceCollapsesMissedOnes() {
        let daily = RepeatRule.daily
        #expect(
            daily.latestDueOccurrence(since: local("2026-11-05T09:00"), at: nine, now: local("2026-11-08T12:00"))
                == local("2026-11-08T09:00"))
        #expect(
            daily.latestDueOccurrence(since: local("2026-11-05T09:00"), at: nine, now: local("2026-11-08T08:00"))
                == local("2026-11-07T09:00"))
        #expect(
            daily.latestDueOccurrence(since: local("2026-11-08T09:00"), at: nine, now: local("2026-11-08T12:00")) == nil
        )
        #expect(
            daily.latestDueOccurrence(since: local("2026-11-08T10:00"), at: nine, now: local("2026-11-08T10:00:30"))
                == nil)
        #expect(
            RepeatRule.weekdays.latestDueOccurrence(
                since: local("2026-11-06T09:00"), at: nine, now: local("2026-11-08T12:00")) == nil)
    }

    @Test func simulatedDSTGapMovesToTheFirstValidMinute() throws {
        let gapDay = try #require(LocalDate("2027-03-28"))
        let exists = { (t: LocalDateTime) in !(t.date == gapDay && t.hour == 2) }
        #expect(resolveGap(local("2027-03-28T02:30"), exists: exists) == local("2027-03-28T03:00"))
        #expect(resolveGap(local("2027-03-27T02:30"), exists: exists) == local("2027-03-27T02:30"))
        let half = TimeOfDay(checkedHour: 2, minute: 30)
        let onGap = try #require(
            RepeatRule.daily.nextOccurrence(after: local("2027-03-27T02:30"), at: half, exists: exists))
        #expect(onGap == local("2027-03-28T03:00"))
        #expect(RepeatRule.daily.nextOccurrence(after: onGap, at: half, exists: exists) == local("2027-03-29T02:30"))
    }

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
