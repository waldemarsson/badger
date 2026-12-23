import Foundation
import Testing

@testable import BadgerCore

@Suite struct TimePhrasesTests {
    // Sunday 2026-11-08 14:30:15 local time.
    private static let sun = LocalDateTime(
        date: LocalDate(year: 2026, month: 11, day: 8)!, hour: 14, minute: 30, second: 15)
    // Monday 2026-11-09 08:00:00 local time.
    private static let mon = LocalDateTime(date: LocalDate(year: 2026, month: 11, day: 9)!, hour: 8, minute: 0)
    // Saturday 2026-11-14 10:00:00 local time.
    private static let sat = LocalDateTime(date: LocalDate(year: 2026, month: 11, day: 14)!, hour: 10, minute: 0)

    private func once(
        _ text: String, _ stamp: String
    ) -> TimePhrases.ParseResult {
        .parsed(TimePhrases.ParsedReminder(text: text, remindAt: LocalDateTime(stamp)!, hasTime: false))
    }

    private func parseWithoutHasTime(_ input: String, now: LocalDateTime = Self.sun) -> TimePhrases.ParseResult {
        switch TimePhrases.parseReminder(input, now: now) {
        case .parsed(var p):
            p.hasTime = false
            return .parsed(p)
        case let err:
            return err
        }
    }

    private func repeated(
        _ text: String, _ stamp: String, _ kind: TimePhrases.RepeatKind,
        weekdays: [Int] = [], monthDay: Int? = nil
    ) -> TimePhrases.ParseResult {
        .parsed(
            TimePhrases.ParsedReminder(
                text: text, remindAt: LocalDateTime(stamp)!, repeatKind: kind,
                weekdays: weekdays, monthDay: monthDay, hasTime: false))
    }

    @Test func relativeEnglish() {
        #expect(parseWithoutHasTime("call Anna in 20 min") == once("call Anna", "2026-11-08T14:50:00.000"))
        #expect(parseWithoutHasTime("call Anna in 20min") == once("call Anna", "2026-11-08T14:50:00.000"))
        #expect(parseWithoutHasTime("stretch in 2 hours") == once("stretch", "2026-11-08T16:30:00.000"))
        #expect(parseWithoutHasTime("stretch in an hour") == once("stretch", "2026-11-08T15:30:00.000"))
        #expect(parseWithoutHasTime("late call in 10 h") == once("late call", "2026-11-09T00:30:00.000"))
        #expect(parseWithoutHasTime("review PR in 3 days") == once("review PR", "2026-11-11T14:30:00.000"))
        #expect(parseWithoutHasTime("review PR in 3 days at 10") == once("review PR", "2026-11-11T10:00:00.000"))
    }

    @Test func relativeSwedish() {
        #expect(parseWithoutHasTime("ring Anna om 20 min") == once("ring Anna", "2026-11-08T14:50:00.000"))
        #expect(parseWithoutHasTime("ring Anna om 2 tim") == once("ring Anna", "2026-11-08T16:30:00.000"))
        #expect(parseWithoutHasTime("ring Anna om en timme") == once("ring Anna", "2026-11-08T15:30:00.000"))
        #expect(parseWithoutHasTime("granska om 3 dagar") == once("granska", "2026-11-11T14:30:00.000"))
        #expect(parseWithoutHasTime("granska om 3 dagar kl 10") == once("granska", "2026-11-11T10:00:00.000"))
        #expect(parseWithoutHasTime("prata om budget imorgon") == once("prata om budget", "2026-11-09T09:00:00.000"))
    }

    @Test func todayAndTomorrow() {
        #expect(parseWithoutHasTime("send invoice tomorrow") == once("send invoice", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("send invoice tmrw") == once("send invoice", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("skicka faktura imorgon") == once("skicka faktura", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("skicka faktura i morgon") == once("skicka faktura", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("send invoice tomorrow at 4pm") == once("send invoice", "2026-11-09T16:00:00.000"))
        #expect(parseWithoutHasTime("send invoice today 17:00") == once("send invoice", "2026-11-08T17:00:00.000"))
        #expect(parseWithoutHasTime("skicka faktura idag kl 17") == once("skicka faktura", "2026-11-08T17:00:00.000"))
        #expect(parseWithoutHasTime("skicka faktura i dag 17") == once("skicka faktura", "2026-11-08T17:00:00.000"))
        #expect(parseWithoutHasTime("standup today", now: Self.mon) == once("standup", "2026-11-09T09:00:00.000"))
    }

    @Test func timesAndFormats() {
        #expect(parseWithoutHasTime("call Anna at 16") == once("call Anna", "2026-11-08T16:00:00.000"))
        #expect(parseWithoutHasTime("call Anna at 9") == once("call Anna", "2026-11-08T21:00:00.000"))
        #expect(parseWithoutHasTime("call Anna 14:30") == once("call Anna", "2026-11-09T14:30:00.000"))
        #expect(parseWithoutHasTime("ring Anna kl 9.30") == once("ring Anna", "2026-11-09T09:30:00.000"))
        #expect(parseWithoutHasTime("ring Anna kl. 18.45") == once("ring Anna", "2026-11-08T18:45:00.000"))
        #expect(parseWithoutHasTime("ring Anna klockan 20") == once("ring Anna", "2026-11-08T20:00:00.000"))
        #expect(parseWithoutHasTime("x 9:30") == once("x", "2026-11-09T09:30:00.000"))
        #expect(parseWithoutHasTime("x 21.05") == once("x", "2026-11-08T21:05:00.000"))
        #expect(parseWithoutHasTime("x 4pm") == once("x", "2026-11-08T16:00:00.000"))
        #expect(parseWithoutHasTime("x 4 pm") == once("x", "2026-11-08T16:00:00.000"))
        #expect(parseWithoutHasTime("x 11:15pm") == once("x", "2026-11-08T23:15:00.000"))
        #expect(parseWithoutHasTime("x tomorrow 12am") == once("x", "2026-11-09T00:00:00.000"))
        #expect(parseWithoutHasTime("x tomorrow 12pm") == once("x", "2026-11-09T12:00:00.000"))
        #expect(parseWithoutHasTime("x 25:00") == .noTime(text: "x 25:00"))
        #expect(parseWithoutHasTime("x 13pm") == .noTime(text: "x 13pm"))
    }

    @Test func bareHoursAndNumbers() {
        #expect(parseWithoutHasTime("do 9 pushups tomorrow") == once("do 9 pushups", "2026-11-09T09:00:00.000"))
        #expect(
            parseWithoutHasTime("gör 9 armhävningar imorgon")
                == once("gör 9 armhävningar", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("do 9 pushups tomorrow 7") == once("do 9 pushups", "2026-11-09T19:00:00.000"))
        #expect(parseWithoutHasTime("buy 3 apples") == .noTime(text: "buy 3 apples"))
        #expect(parseWithoutHasTime("dentist friday 8") == once("dentist", "2026-11-13T08:00:00.000"))
        #expect(parseWithoutHasTime("dentist at 8 friday") == once("dentist", "2026-11-13T08:00:00.000"))
        #expect(parseWithoutHasTime("meet at office tomorrow") == once("meet at office", "2026-11-09T09:00:00.000"))

        #expect(parseWithoutHasTime("call Anna at 3") == once("call Anna", "2026-11-08T15:00:00.000"))
        #expect(parseWithoutHasTime("call Anna at 9", now: Self.mon) == once("call Anna", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("ring Anna kl 3") == once("ring Anna", "2026-11-08T15:00:00.000"))
        #expect(parseWithoutHasTime("call Anna at 2") == once("call Anna", "2026-11-09T02:00:00.000"))
        let sunLate = LocalDateTime(date: LocalDate(year: 2026, month: 11, day: 8)!, hour: 22, minute: 0)
        #expect(parseWithoutHasTime("late call at 9", now: sunLate) == once("late call", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("sync mon 3") == once("sync", "2026-11-09T15:00:00.000"))
        #expect(parseWithoutHasTime("sync tomorrow 3") == once("sync", "2026-11-09T15:00:00.000"))
        #expect(parseWithoutHasTime("synk fre kl 4") == once("synk", "2026-11-13T16:00:00.000"))
        #expect(parseWithoutHasTime("sync tomorrow 8") == once("sync", "2026-11-09T08:00:00.000"))
        #expect(parseWithoutHasTime("sync tomorrow at 12") == once("sync", "2026-11-09T12:00:00.000"))
        #expect(parseWithoutHasTime("sync 20/11 kl 5") == once("sync", "2026-11-20T17:00:00.000"))
        #expect(parseWithoutHasTime("sync tomorrow 03:00") == once("sync", "2026-11-09T03:00:00.000"))
        #expect(parseWithoutHasTime("sync tomorrow 3am") == once("sync", "2026-11-09T03:00:00.000"))
        #expect(parseWithoutHasTime("sync tomorrow kl 03") == once("sync", "2026-11-09T03:00:00.000"))
        #expect(parseWithoutHasTime("sync at 15") == once("sync", "2026-11-08T15:00:00.000"))
        #expect(parseWithoutHasTime("call Anna today at 9") == once("call Anna", "2026-11-08T21:00:00.000"))
        #expect(parseWithoutHasTime("ring Anna idag kl 9") == once("ring Anna", "2026-11-08T21:00:00.000"))
        #expect(parseWithoutHasTime("ring Anna i dag kl 9") == once("ring Anna", "2026-11-08T21:00:00.000"))
        #expect(parseWithoutHasTime("call Anna today 3") == once("call Anna", "2026-11-08T15:00:00.000"))
        #expect(parseWithoutHasTime("lunch at 12") == once("lunch", "2026-11-09T12:00:00.000"))
        #expect(parseWithoutHasTime("lunch at 12", now: Self.mon) == once("lunch", "2026-11-09T12:00:00.000"))
        #expect(parseWithoutHasTime("x 00:00") == once("x", "2026-11-09T00:00:00.000"))
        #expect(parseWithoutHasTime("x kl 00") == once("x", "2026-11-09T00:00:00.000"))
    }

    @Test func datesAndWeekdays() {
        #expect(parseWithoutHasTime("report 2026-11-20") == once("report", "2026-11-20T09:00:00.000"))
        #expect(parseWithoutHasTime("report on 2026-11-20 at 15:00") == once("report", "2026-11-20T15:00:00.000"))
        #expect(parseWithoutHasTime("rapport den 20/11") == once("rapport", "2026-11-20T09:00:00.000"))
        #expect(parseWithoutHasTime("party 3/12") == once("party", "2026-12-03T09:00:00.000"))
        #expect(parseWithoutHasTime("renew 1/11 10:00") == once("renew", "2027-11-01T10:00:00.000"))
        #expect(parseWithoutHasTime("renew 1/11/2028") == once("renew", "2028-11-01T09:00:00.000"))
        #expect(parseWithoutHasTime("renew 1/11/28") == once("renew", "2028-11-01T09:00:00.000"))
        #expect(parseWithoutHasTime("x 31/11") == .noTime(text: "x 31/11"))
        #expect(parseWithoutHasTime("x 2026-02-30") == .noTime(text: "x 2026-02-30"))

        #expect(parseWithoutHasTime("sync on fri") == once("sync", "2026-11-13T09:00:00.000"))
        #expect(parseWithoutHasTime("synk på fre") == once("synk", "2026-11-13T09:00:00.000"))
        #expect(parseWithoutHasTime("deploy fri 16:00") == once("deploy", "2026-11-13T16:00:00.000"))
        #expect(parseWithoutHasTime("möte ons kl 10") == once("möte", "2026-11-11T10:00:00.000"))
        #expect(parseWithoutHasTime("buy sun cream") == .noTime(text: "buy sun cream"))
        #expect(parseWithoutHasTime("remind ons möte kl 10") == once("ons möte", "2026-11-08T22:00:00.000"))
        #expect(parseWithoutHasTime("call Martin on Sunday") == once("call Martin", "2026-11-15T09:00:00.000"))
        #expect(parseWithoutHasTime("walk sunday 18:00") == once("walk", "2026-11-08T18:00:00.000"))
        #expect(parseWithoutHasTime("promenad söndag") == once("promenad", "2026-11-15T09:00:00.000"))
        #expect(parseWithoutHasTime("plan next monday") == once("plan", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("planera nästa måndag") == once("planera", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("plan next monday", now: Self.mon) == once("plan", "2026-11-16T09:00:00.000"))
        #expect(parseWithoutHasTime("plan monday", now: Self.mon) == once("plan", "2026-11-09T09:00:00.000"))
    }

    @Test func repeats() {
        #expect(
            parseWithoutHasTime("water plants every day")
                == repeated("water plants", "2026-11-09T09:00:00.000", .daily))
        #expect(
            parseWithoutHasTime("water plants every day at 18")
                == repeated("water plants", "2026-11-08T18:00:00.000", .daily))
        #expect(parseWithoutHasTime("vattna varje dag kl 8") == repeated("vattna", "2026-11-09T08:00:00.000", .daily))
        #expect(parseWithoutHasTime("vattna dagligen 20:00") == repeated("vattna", "2026-11-08T20:00:00.000", .daily))
        #expect(
            parseWithoutHasTime("standup every weekday 9", now: Self.sat)
                == repeated("standup", "2026-11-16T09:00:00.000", .weekdays))
        #expect(
            parseWithoutHasTime("standup varje vardag kl 9", now: Self.sat)
                == repeated("standup", "2026-11-16T09:00:00.000", .weekdays))
        #expect(
            parseWithoutHasTime("gym every mon and thu 7:30")
                == repeated("gym", "2026-11-09T07:30:00.000", .weekly, weekdays: [1, 4]))
        #expect(
            parseWithoutHasTime("gym varje mån och tor")
                == repeated("gym", "2026-11-09T09:00:00.000", .weekly, weekdays: [1, 4]))
        #expect(
            parseWithoutHasTime("gym every thursday, monday at 7")
                == repeated("gym", "2026-11-09T07:00:00.000", .weekly, weekdays: [1, 4]))
        #expect(
            parseWithoutHasTime("sync every week on fri")
                == repeated("sync", "2026-11-13T09:00:00.000", .weekly, weekdays: [5]))
        #expect(
            parseWithoutHasTime("review every week")
                == repeated("review", "2026-11-15T09:00:00.000", .weekly, weekdays: [7]))
        #expect(
            parseWithoutHasTime("pay rent every month on the 15th")
                == repeated("pay rent", "2026-11-15T09:00:00.000", .monthly, monthDay: 15))
        #expect(
            parseWithoutHasTime("betala hyran varje månad den 15")
                == repeated("betala hyran", "2026-11-15T09:00:00.000", .monthly, monthDay: 15))
        #expect(
            parseWithoutHasTime("pay rent every 15th")
                == repeated("pay rent", "2026-11-15T09:00:00.000", .monthly, monthDay: 15))
        #expect(
            parseWithoutHasTime("betala hyran den 15:e varje månad kl 8")
                == repeated("betala hyran", "2026-11-15T08:00:00.000", .monthly, monthDay: 15))
        #expect(
            parseWithoutHasTime("invoice every 1st")
                == repeated("invoice", "2026-12-01T09:00:00.000", .monthly, monthDay: 1))
        #expect(
            parseWithoutHasTime("close books every 31st")
                == repeated("close books", "2026-11-30T09:00:00.000", .monthly, monthDay: 31))
        #expect(
            parseWithoutHasTime("backup every month")
                == repeated("backup", "2026-12-08T09:00:00.000", .monthly, monthDay: 8))
        #expect(
            parseWithoutHasTime("vattna varje dag kl 3")
                == repeated("vattna", "2026-11-09T03:00:00.000", .daily))
        #expect(
            parseWithoutHasTime("lunch every day at 12")
                == repeated("lunch", "2026-11-09T12:00:00.000", .daily))
    }

    @Test func textExtractionAndErrors() {
        #expect(parseWithoutHasTime("remind me to call Anna in 20 min") == once("call Anna", "2026-11-08T14:50:00.000"))
        #expect(parseWithoutHasTime("to call Anna tomorrow") == once("call Anna", "2026-11-09T09:00:00.000"))
        #expect(
            parseWithoutHasTime("påminn mig att ringa Anna imorgon")
                == once("ringa Anna", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("Call Anna, tomorrow at 10") == once("Call Anna", "2026-11-09T10:00:00.000"))
        #expect(parseWithoutHasTime("talk to Anna tomorrow") == once("talk to Anna", "2026-11-09T09:00:00.000"))
        #expect(parseWithoutHasTime("call Anna") == .noTime(text: "call Anna"))
        #expect(parseWithoutHasTime("remind me to call Anna") == .noTime(text: "call Anna"))
        #expect(parseWithoutHasTime("") == .noTime(text: ""))
        #expect(parseWithoutHasTime("tomorrow at 9") == .noText(text: ""))
        #expect(parseWithoutHasTime("remind me in 20 min") == .noText(text: ""))
    }

    @Test func hasTimeSemantics() {
        func hasTime(_ input: String) -> Bool? {
            if case .parsed(let p) = TimePhrases.parseReminder(input, now: Self.sun) { return p.hasTime }
            return nil
        }
        #expect(hasTime("call Anna at 9") == true)
        #expect(hasTime("call Anna tomorrow 14:00") == true)
        #expect(hasTime("call Anna in 20 min") == true)
        #expect(hasTime("call Anna in 2 hours") == true)
        #expect(hasTime("call Anna tomorrow") == false)
        #expect(hasTime("call Anna in 2 days") == false)
        #expect(hasTime("water plants every day") == false)
        #expect(hasTime("water plants every day at 7") == true)
        #expect(hasTime("call Anna") == nil)
    }

    @Test func planQuickAddParityAndTagsPreserved() {
        let withTime = TimePhrases.planQuickAdd("skicka faktura imorgon kl 17", now: Self.sun)
        #expect(withTime.title == "skicka faktura")
        #expect(withTime.dueDate == "2026-11-09")
        #expect(withTime.dueTime == "17:00")
        #expect(withTime.reminders == [ReminderInput(offsetMinutes: 0)])
        #expect(withTime.matchedPhrase == true)
        #expect(withTime.validationError == nil)

        let dateOnly = TimePhrases.planQuickAdd("call Martin on Sunday", now: Self.sun)
        #expect(dateOnly.title == "call Martin")
        #expect(dateOnly.dueDate == "2026-11-15")
        #expect(dateOnly.dueTime == nil)
        #expect(dateOnly.reminders.isEmpty)

        // `#tag` tokens are kept verbatim on iOS.
        let withTag = TimePhrases.planQuickAdd("Fix checkout #northwind tomorrow", now: Self.sun)
        #expect(withTag.title == "Fix checkout #northwind")
        #expect(withTag.dueDate == "2026-11-09")

        // Fallback due date used only when nothing matched.
        let fallback = LocalDate(year: 2026, month: 11, day: 8)!
        let noTime = TimePhrases.planQuickAdd("buy 3 apples", now: Self.sun, fallbackDueDate: fallback)
        #expect(noTime.title == "buy 3 apples")
        #expect(noTime.dueDate == "2026-11-08")
        #expect(noTime.dueTime == nil)
        #expect(noTime.matchedPhrase == false)

        // Date-only phrase produces `noText` validation error.
        let onlyWhen = TimePhrases.planQuickAdd("tomorrow", now: Self.sun, fallbackDueDate: fallback)
        #expect(onlyWhen.title == "")
        #expect(onlyWhen.isDateOnly == true)
        #expect(onlyWhen.dueDate == nil)
        #expect(onlyWhen.validationError == "Type what the task is, not only when")

        // Repeat mapping.
        let recurring = TimePhrases.planQuickAdd("gym every mon and thu 7:30", now: Self.sun)
        #expect(recurring.repeatRule == "weekly")
        #expect(recurring.weekdays == [1, 4])
        #expect(recurring.dueTime == "07:30")
        #expect(recurring.reminders == [.offset(0)])
        #expect(recurring.repeatLabel == "Weekly · Mon, Thu")

        // Over-long title error.
        let tooLong = TimePhrases.planQuickAdd(String(repeating: "a", count: 501), now: Self.sun)
        #expect(tooLong.validationError == "Title is too long (max 500 characters)")
    }

    @Test func keepingAPhraseQuotesItAndPutsTheCursorBehindTheQuote() throws {
        // The emoji is two UTF-16 units, which is what a text field counts.
        let input = "🎉 fix version 10.15 fredag"
        let plan = TimePhrases.planQuickAdd(input, now: Self.sun)
        #expect(plan.phrases.map(\.text) == ["10.15", "fredag"])
        let phrase = try #require(plan.phrases.first)
        #expect(phrase.range == 15..<20)
        #expect(phrase.keepActionName == "Keep “10.15” as text")

        let kept = phrase.keeping(in: input)
        #expect(kept == "🎉 fix version \"10.15\" fredag")
        #expect(phrase.cursorAfterKeeping == 22)
        let after = TimePhrases.planQuickAdd(kept, now: Self.sun)
        #expect(after.phrases.map(\.text) == ["fredag"])
        #expect(after.title == "🎉 fix version 10.15")
        #expect(after.dueTime == nil)
    }

    @Test func quotingEveryPhraseLeavesTheDefaultDueDate() throws {
        let fallback = try #require(LocalDate("2026-11-20"))
        let plan = TimePhrases.planQuickAdd("call \"tomorrow\" \"15.00\"", now: Self.sun, fallbackDueDate: fallback)
        #expect(plan.dueDate == "2026-11-20")
        #expect(plan.dueTime == nil)
        #expect(!plan.matchedPhrase)
        #expect(plan.phrases.isEmpty)
        #expect(plan.title == "call tomorrow 15.00")
    }

    @Test(arguments: [
        "x in 9223372036854775807 h", "x in 9223372036854775807 weeks", "x om 99999999999999 dagar",
        "x in 9223372036854775807min",
    ])
    func absurdCountsStayText(_ input: String) {
        #expect(TimePhrases.parseReminder(input, now: Self.sun) == .noTime(text: input))
    }
}
