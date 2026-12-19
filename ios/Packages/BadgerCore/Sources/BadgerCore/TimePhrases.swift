import Foundation

/// Pure English + Swedish natural-language date/time/repeat parser and quick-add planner,
/// ported from the Mac app (`src/lib/time-phrases.ts` and `src/lib/tasks.ts:575-635`).
///
/// Uses naive local `LocalDate` / `LocalDateTime` / `TimeOfDay` with an explicit `now` parameter
/// so parsing is deterministic across time zones and tests. Unlike desktop, `#tag` tokens are
/// left verbatim in the task title because iOS has no issues/projects.
public enum TimePhrases {
    public enum RepeatKind: String, Equatable, Sendable {
        case none, daily, weekdays, weekly, monthly
    }

    public struct ParsedReminder: Equatable, Sendable {
        public var text: String
        public var remindAt: LocalDateTime
        public var repeatKind: RepeatKind
        /// ISO weekdays 1 = Mon … 7 = Sun; only set for `weekly`.
        public var weekdays: [Int]
        /// 1–31; only set for `monthly`.
        public var monthDay: Int?
        /// A time was typed (`at 9`, `14:00`, `in 20 min`); false when it defaulted (09:00, or now for `in 2 days`).
        public var hasTime: Bool

        public init(
            text: String, remindAt: LocalDateTime, repeatKind: RepeatKind = .none,
            weekdays: [Int] = [], monthDay: Int? = nil, hasTime: Bool
        ) {
            self.text = text
            self.remindAt = remindAt
            self.repeatKind = repeatKind
            self.weekdays = weekdays
            self.monthDay = monthDay
            self.hasTime = hasTime
        }
    }

    public enum ParseResult: Equatable, Sendable {
        case parsed(ParsedReminder)
        case noTime(text: String)
        case noText(text: String)
    }

    public struct QuickAddPlan: Equatable, Sendable {
        public var title: String
        public var dueDate: String?
        public var dueTime: String?
        public var repeatRule: String
        public var weekdays: [Int]
        public var monthDay: Int?
        public var reminders: [ReminderInput]
        /// True when a date, time, or repeat phrase was recognized (false when `fallbackDueDate` was used).
        public var matchedPhrase: Bool
        /// True when a time phrase was parsed but no task text remained (e.g. `"tomorrow"`).
        public var isDateOnly: Bool

        public init(
            title: String, dueDate: String? = nil, dueTime: String? = nil, repeatRule: String = "none",
            weekdays: [Int] = [], monthDay: Int? = nil, reminders: [ReminderInput] = [],
            matchedPhrase: Bool = false, isDateOnly: Bool = false
        ) {
            self.title = title
            self.dueDate = dueDate
            self.dueTime = dueTime
            self.repeatRule = repeatRule
            self.weekdays = weekdays
            self.monthDay = monthDay
            self.reminders = reminders
            self.matchedPhrase = matchedPhrase
            self.isDateOnly = isDateOnly
        }

        public var taskInput: TaskInput {
            TaskInput(
                title: title, dueDate: dueDate, dueTime: dueTime, repeatRule: repeatRule,
                weekdays: weekdays, monthDay: monthDay)
        }

        /// Desktop `planError`: inline error before sending to `TaskRepository`.
        public var validationError: String? {
            if title.isEmpty { return "Type what the task is, not only when" }
            if title.unicodeScalars.count > TaskRepository.maxTitleCharacters {
                return "Title is too long (max \(TaskRepository.maxTitleCharacters) characters)"
            }
            return nil
        }

        /// `Daily`, `Weekdays`, `Weekly · Mon, Thu`, `Monthly on the 15th`; empty for one-offs.
        public var repeatLabel: String {
            TaskLists.repeatLabel(
                TaskItem(id: 0, title: title, repeatRule: repeatRule, weekdays: weekdays, monthDay: monthDay))
        }
    }

    // MARK: Public API

    /// Parses natural-language input into a reminder. Recognised phrases are removed from the
    /// text; a leading `remind [me]` / `påminn [mig]` and `to` / `att` are dropped too.
    public static func parseReminder(_ input: String, now: LocalDateTime) -> ParseResult {
        var parser = Parser(input)
        let today = now.date

        let repeatSpec = matchRepeat(&parser)
        let relative = matchRelative(&parser)

        var date: LocalDate?
        var time: Hm?
        let hasTime: Bool
        var weekday: (wd: Int, next: Bool)?
        // `today` / `idag` names a day but keeps the next-occurrence rule for bare hours.
        var todayWord = false

        if let relative, relative.unit != .day {
            // `in 20 min` is complete on its own; nothing else is parsed as a time.
            let minutes = relative.unit == .min ? relative.n : relative.n * 60
            let target = now.minuteFloor.adding(minutes: minutes)
            date = target.date
            time = Hm(h: target.hour, m: target.minute)
            hasTime = true
        } else {
            if let relative {
                date = today.adding(days: relative.n)
            } else {
                date = matchDate(&parser, now: now)
                if date == nil {
                    if let dw = matchDayWord(&parser, now: now) {
                        switch dw {
                        case .date(let d):
                            date = d
                            todayWord = d == today
                        case .weekday(let wd, let next):
                            weekday = (wd, next)
                        }
                    }
                }
            }
            time = matchTime(&parser)
            if let t = time, t.bare {
                let rule: BareRule =
                    repeatSpec != nil
                    ? .asTyped
                    : (relative != nil || (date != nil && !todayWord) || weekday != nil) ? .dayPm : .next
                time = Hm(h: bareHour(t.h, rule: rule, now: now), m: t.m)
            }
            hasTime = time != nil
            // `in N days` keeps the current time of day.
            if time == nil, relative != nil {
                time = Hm(h: now.hour, m: now.minute)
            }
        }

        let text = extractText(parser)
        if repeatSpec == nil && date == nil && weekday == nil && time == nil {
            return .noTime(text: text)
        }
        if text.isEmpty {
            return .noText(text: text)
        }

        let tod = time ?? Hm(h: 9, m: 0)

        if let weekday {
            var days = (weekday.wd - today.isoWeekday + 7) % 7
            if days == 0 && (weekday.next || at(today, tod.h, tod.m) <= now) { days = 7 }
            date = today.adding(days: days)
        }

        if let repeatSpec {
            let anchorDay = date ?? today
            let weekdays =
                repeatSpec.repeatKind == .weekly && repeatSpec.weekdays.isEmpty
                ? [anchorDay.isoWeekday] : repeatSpec.weekdays
            let monthDay = repeatSpec.repeatKind == .monthly ? (repeatSpec.monthDay ?? anchorDay.day) : nil
            let spec = RepeatSpec(repeatKind: repeatSpec.repeatKind, weekdays: weekdays, monthDay: monthDay)
            // First occurrence: the first matching day on/after the start whose time is still ahead.
            var day = anchorDay
            var found = at(day, tod.h, tod.m)
            for _ in 0..<800 {
                let candidate = at(day, tod.h, tod.m)
                if matchesRule(day, spec: spec) && candidate > now {
                    found = candidate
                    break
                }
                day = day.adding(days: 1)
            }
            let sortedDays = spec.repeatKind == .weekly ? Array(Set(spec.weekdays)).sorted() : []
            return .parsed(
                ParsedReminder(
                    text: text, remindAt: found, repeatKind: spec.repeatKind,
                    weekdays: sortedDays, monthDay: spec.monthDay, hasTime: hasTime))
        }

        // A time without a date: today, or tomorrow once it has passed.
        let resolvedDate = date ?? (at(today, tod.h, tod.m) > now ? today : today.adding(days: 1))
        return .parsed(
            ParsedReminder(
                text: text, remindAt: at(resolvedDate, tod.h, tod.m),
                repeatKind: .none, weekdays: [], monthDay: nil, hasTime: hasTime))
    }

    /// Maps quick-add text to a task plan. `#tag` tokens are kept verbatim in the title.
    public static func planQuickAdd(
        _ input: String, now: LocalDateTime, fallbackDueDate: LocalDate? = nil
    ) -> QuickAddPlan {
        switch parseReminder(input, now: now) {
        case .parsed(let parsed):
            let dueTime = parsed.hasTime ? parsed.remindAt.timeOfDay.description : nil
            return QuickAddPlan(
                title: parsed.text.trimmingCharacters(in: .whitespacesAndNewlines),
                dueDate: parsed.remindAt.date.description,
                dueTime: dueTime,
                repeatRule: parsed.repeatKind.rawValue,
                weekdays: parsed.weekdays,
                monthDay: parsed.monthDay,
                reminders: dueTime != nil ? [.offset(0)] : [],
                matchedPhrase: true,
                isDateOnly: false)
        case .noTime(let text):
            return QuickAddPlan(
                title: text.trimmingCharacters(in: .whitespacesAndNewlines),
                dueDate: fallbackDueDate?.description,
                matchedPhrase: false,
                isDateOnly: false)
        case .noText(let text):
            return QuickAddPlan(
                title: text.trimmingCharacters(in: .whitespacesAndNewlines),
                matchedPhrase: true,
                isDateOnly: true)
        }
    }

    // MARK: Lexicon

    private static let fullDays: [String: Int] = [
        "monday": 1, "tuesday": 2, "wednesday": 3, "thursday": 4,
        "friday": 5, "saturday": 6, "sunday": 7,
        "måndag": 1, "tisdag": 2, "onsdag": 3, "torsdag": 4,
        "fredag": 5, "lördag": 6, "söndag": 7,
    ]

    private static let abbrDays: [String: Int] = [
        "mon": 1, "tue": 2, "tues": 2, "wed": 3, "thu": 4, "thur": 4, "thurs": 4,
        "fri": 5, "sat": 6, "sun": 7,
        "mån": 1, "tis": 2, "ons": 3, "tor": 4, "tors": 4, "fre": 5, "lör": 6, "sön": 7,
    ]

    private enum Unit { case min, hour, day }

    private static let units: [String: Unit] = [
        "m": .min, "min": .min, "mins": .min, "minute": .min, "minutes": .min,
        "minut": .min, "minuter": .min,
        "h": .hour, "hr": .hour, "hrs": .hour, "hour": .hour, "hours": .hour,
        "t": .hour, "tim": .hour, "timme": .hour, "timmar": .hour,
        "d": .day, "day": .day, "days": .day, "dag": .day, "dagar": .day,
    ]

    private static let oneWords: Set<String> = ["a", "an", "one", "en", "ett"]
    private static let atWords: Set<String> = ["at", "kl", "klockan", "@"]
    private static let onWords: Set<String> = ["on", "på"]
    private static let nextWords: Set<String> = ["next", "nästa"]
    private static let everyWords: Set<String> = ["every", "varje"]
    private static let andWords: Set<String> = ["and", "och", "&", "+"]

    // MARK: Token & parser helpers

    private struct Token {
        let raw: String
        /// Lowercased, trailing punctuation removed.
        let w: String
    }

    private struct Hm {
        let h: Int
        let m: Int
        /// A bare hour 1–12 (`at 3`, `mon 3`): no minutes, am/pm or leading zero.
        let bare: Bool

        init(h: Int, m: Int, bare: Bool = false) {
            self.h = h
            self.m = m
            self.bare = bare
        }
    }

    private struct MatchedTime {
        let hm: Hm
        let len: Int
    }

    private static func at(_ date: LocalDate, _ h: Int, _ m: Int) -> LocalDateTime {
        LocalDateTime(date: date, hour: h, minute: m)
    }

    private static func stripTrailing(_ s: String, _ chars: Set<Character>) -> String {
        var end = s.endIndex
        while end > s.startIndex && chars.contains(s[s.index(before: end)]) {
            end = s.index(before: end)
        }
        return String(s[..<end])
    }

    private static func stripEdge(_ s: String, _ chars: Set<Character>) -> String {
        var start = s.startIndex
        while start < s.endIndex && (chars.contains(s[start]) || s[start].isWhitespace) {
            start = s.index(after: start)
        }
        var end = s.endIndex
        while end > start && (chars.contains(s[s.index(before: end)]) || s[s.index(before: end)].isWhitespace) {
            end = s.index(before: end)
        }
        return String(s[start..<end])
    }

    private static func isAsciiDigits(_ s: Substring) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isAmpm(_ w: String?) -> Bool {
        guard let w else { return false }
        return w == "am" || w == "pm" || w == "a.m" || w == "p.m"
    }

    private static func weekdayOf(_ w: String?, allowAbbr: Bool) -> Int? {
        guard let w else { return nil }
        if let d = fullDays[w] { return d }
        if allowAbbr, let d = abbrDays[w] { return d }
        return nil
    }

    private static func makeHm(_ h: Int, _ m: Int, ampm: String?) -> Hm? {
        guard (0...59).contains(m) else { return nil }
        if let ampm {
            guard (1...12).contains(h) else { return nil }
            let pm = ampm.hasPrefix("p")
            return Hm(h: (h % 12) + (pm ? 12 : 0), m: m)
        }
        return (0...23).contains(h) ? Hm(h: h, m: m) : nil
    }

    private static func tokenize(_ input: String) -> [Token] {
        let trailing: Set<Character> = [".", ",", ";", ":", "!", "?"]
        return input.split(whereSeparator: \.isWhitespace).map { rawSub in
            let raw = String(rawSub)
            return Token(raw: raw, w: stripTrailing(raw.lowercased(), trailing))
        }
    }

    private struct Parser {
        let toks: [Token]
        var used: [Bool]
        /// Indices that end a day/date/repeat phrase; a bare number right after one is an hour.
        var anchors: Set<Int> = []

        init(_ input: String) {
            toks = tokenize(input)
            used = Array(repeating: false, count: toks.count)
        }

        func free(_ i: Int) -> Bool {
            i >= 0 && i < toks.count && !used[i]
        }

        func w(_ i: Int) -> String? {
            free(i) ? toks[i].w : nil
        }

        mutating func take(_ start: Int, _ len: Int, anchor: Bool = false) {
            for k in start..<(start + len) { used[k] = true }
            if anchor { anchors.insert(start + len - 1) }
        }

        func timeAt(_ i: Int, allowBare: Bool) -> MatchedTime? {
            guard let w = w(i) else { return nil }
            let next = self.w(i + 1)
            let nextAmpm = isAmpm(next) ? next : nil

            if let m = w.wholeMatch(of: /^(\d{1,2})[:.](\d{2})(am|pm)?$/),
                let h = Int(m.1), let min = Int(m.2)
            {
                let suffix = m.3.map(String.init)
                let ampm = suffix ?? nextAmpm
                guard let t = makeHm(h, min, ampm: ampm) else { return nil }
                return MatchedTime(hm: t, len: suffix == nil && nextAmpm != nil ? 2 : 1)
            }
            if let m = w.wholeMatch(of: /^(\d{1,2})(am|pm)$/), let h = Int(m.1) {
                guard let t = makeHm(h, 0, ampm: String(m.2)) else { return nil }
                return MatchedTime(hm: t, len: 1)
            }
            if w.count <= 2 && isAsciiDigits(w[...]), let h = Int(w) {
                if let nextAmpm {
                    guard let t = makeHm(h, 0, ampm: nextAmpm) else { return nil }
                    return MatchedTime(hm: t, len: 2)
                }
                if allowBare, let t = makeHm(h, 0, ampm: nil) {
                    let bare = !w.hasPrefix("0") && (1...12).contains(t.h)
                    return MatchedTime(hm: Hm(h: t.h, m: t.m, bare: bare), len: 1)
                }
            }
            return nil
        }

        func timePhraseAt(_ i: Int, allowBare: Bool) -> MatchedTime? {
            if let w = w(i), atWords.contains(w) {
                guard let t = timeAt(i + 1, allowBare: true) else { return nil }
                return MatchedTime(hm: t.hm, len: t.len + 1)
            }
            return timeAt(i, allowBare: allowBare)
        }

        /// Day of month at `i`: `15th`, `15:e`, or a plain `15` when `allowPlain`.
        func monthDayAt(_ i: Int, allowPlain: Bool) -> Int? {
            guard free(i) else { return nil }
            let trailing: Set<Character> = [".", ",", ";", "!", "?"]
            let raw = stripTrailing(toks[i].raw.lowercased(), trailing)
            guard let m = raw.wholeMatch(of: /^(\d{1,2})(st|nd|rd|th|:e|e)?$/),
                m.2 != nil || allowPlain,
                let day = Int(m.1), (1...31).contains(day)
            else { return nil }
            return day
        }

        /// `[on] [the|den] 15th` → `(day, len)`.
        func onTheDayAt(_ i: Int) -> (day: Int, len: Int)? {
            var k = i
            if let w = w(k), onWords.contains(w) { k += 1 }
            let article = w(k) == "the" || w(k) == "den"
            if article { k += 1 }
            guard let day = monthDayAt(k, allowPlain: article) else { return nil }
            return (day, k + 1 - i)
        }

        /// Weekday list `mon and thu, fri` starting at `i` (abbreviations allowed).
        func weekdayListAt(_ i: Int) -> (days: [Int], len: Int)? {
            var days: [Int] = []
            var k = i
            var end = i
            while let wd = weekdayOf(w(k), allowAbbr: true) {
                days.append(wd)
                end = k + 1
                k = end
                if let conj = w(k), andWords.contains(conj), weekdayOf(w(k + 1), allowAbbr: true) != nil {
                    k += 1
                }
            }
            return days.isEmpty ? nil : (days, end - i)
        }
    }

    // MARK: Matchers

    private struct RepeatSpec {
        let repeatKind: RepeatKind
        let weekdays: [Int]
        let monthDay: Int?
    }

    private static func matchRepeat(_ p: inout Parser) -> RepeatSpec? {
        for i in 0..<p.toks.count {
            guard let w = p.w(i) else { continue }

            if w == "daily" || w == "dagligen" {
                p.take(i, 1, anchor: true)
                return RepeatSpec(repeatKind: .daily, weekdays: [], monthDay: nil)
            }

            if everyWords.contains(w) {
                let n = p.w(i + 1)
                if n == "day" || n == "dag" {
                    p.take(i, 2, anchor: true)
                    return RepeatSpec(repeatKind: .daily, weekdays: [], monthDay: nil)
                }
                if n == "weekday" || n == "vardag" {
                    p.take(i, 2, anchor: true)
                    return RepeatSpec(repeatKind: .weekdays, weekdays: [], monthDay: nil)
                }
                if n == "month" || n == "månad" {
                    let on = p.onTheDayAt(i + 2)
                    p.take(i, 2 + (on?.len ?? 0), anchor: true)
                    return RepeatSpec(repeatKind: .monthly, weekdays: [], monthDay: on?.day)
                }
                if n == "week" || n == "vecka" {
                    let hasOn = p.w(i + 2).map(onWords.contains) ?? false
                    let list = hasOn ? p.weekdayListAt(i + 3) : nil
                    p.take(i, 2 + (list.map { $0.len + 1 } ?? 0), anchor: true)
                    return RepeatSpec(repeatKind: .weekly, weekdays: list?.days ?? [], monthDay: nil)
                }
                if let day = p.monthDayAt(i + 1, allowPlain: false) {
                    p.take(i, 2, anchor: true)
                    return RepeatSpec(repeatKind: .monthly, weekdays: [], monthDay: day)
                }
                if let list = p.weekdayListAt(i + 1) {
                    p.take(i, 1 + list.len, anchor: true)
                    return RepeatSpec(repeatKind: .weekly, weekdays: list.days, monthDay: nil)
                }
            }

            // `den 15 varje månad`, `the 15th of every month`, `on the 15th every month`
            if let on = p.onTheDayAt(i) {
                var k = i + on.len
                if p.w(k) == "of" { k += 1 }
                if let ev = p.w(k), everyWords.contains(ev), p.w(k + 1) == "month" || p.w(k + 1) == "månad" {
                    p.take(i, k + 2 - i, anchor: true)
                    return RepeatSpec(repeatKind: .monthly, weekdays: [], monthDay: on.day)
                }
            }
        }
        return nil
    }

    private struct Relative {
        let unit: Unit
        let n: Int
    }

    private static func matchRelative(_ p: inout Parser) -> Relative? {
        for i in 0..<p.toks.count {
            guard let w = p.w(i), w == "in" || w == "om", let a = p.w(i + 1) else { continue }
            if let m = a.wholeMatch(of: /^(\d+)([a-zåäö]+)$/),
                let n = Int(m.1), n > 0, let unit = units[String(m.2)]
            {
                p.take(i, 2, anchor: unit == .day)
                return Relative(unit: unit, n: n)
            }
            let n = isAsciiDigits(a[...]) ? (Int(a) ?? 0) : (oneWords.contains(a) ? 1 : 0)
            if n > 0, let unitWord = p.w(i + 2), let unit = units[unitWord] {
                p.take(i, 3, anchor: unit == .day)
                return Relative(unit: unit, n: n)
            }
        }
        return nil
    }

    private static func matchDate(_ p: inout Parser, now: LocalDateTime) -> LocalDate? {
        let today = now.date
        for i in 0..<p.toks.count {
            guard let w = p.w(i) else { continue }
            var date: LocalDate?
            if let m = w.wholeMatch(of: /^(\d{4})-(\d{2})-(\d{2})$/),
                let y = Int(m.1), let mo = Int(m.2), let d = Int(m.3)
            {
                date = LocalDate(year: y, month: mo, day: d)
            } else if let m = w.wholeMatch(of: /^(\d{1,2})\/(\d{1,2})(?:\/(\d{4}|\d{2}))?$/),
                let d = Int(m.1), let mo = Int(m.2)
            {
                let yearStr = m.3.map(String.init)
                let y: Int
                if let yearStr, let parsedYear = Int(yearStr) {
                    y = yearStr.count == 2 ? 2000 + parsedYear : parsedYear
                } else {
                    y = today.year
                }
                if let candidate = LocalDate(year: y, month: mo, day: d) {
                    // Day/month without a year: the next such date.
                    date = yearStr == nil && candidate < today ? LocalDate(year: y + 1, month: mo, day: d) : candidate
                }
            }
            guard let resolved = date else { continue }
            let prev = p.w(i - 1)
            let lead = prev.map { onWords.contains($0) || $0 == "den" } == true ? 1 : 0
            p.take(i - lead, 1 + lead, anchor: true)
            return resolved
        }
        return nil
    }

    private enum DayWord {
        case date(LocalDate)
        case weekday(wd: Int, next: Bool)
    }

    private static func matchDayWord(_ p: inout Parser, now: LocalDateTime) -> DayWord? {
        let today = now.date
        for i in 0..<p.toks.count {
            guard let w = p.w(i) else { continue }
            let n = p.w(i + 1)
            if w == "today" || w == "idag" {
                p.take(i, 1, anchor: true)
                return .date(today)
            }
            if w == "tomorrow" || w == "imorgon" || w == "tmrw" {
                p.take(i, 1, anchor: true)
                return .date(today.adding(days: 1))
            }
            if w == "i" && (n == "dag" || n == "morgon") {
                p.take(i, 2, anchor: true)
                return .date(n == "dag" ? today : today.adding(days: 1))
            }
            if nextWords.contains(w) || onWords.contains(w), let wd = weekdayOf(n, allowAbbr: true) {
                p.take(i, 2, anchor: true)
                return .weekday(wd: wd, next: nextWords.contains(w))
            }
            if let full = weekdayOf(w, allowAbbr: false) {
                p.take(i, 1, anchor: true)
                return .weekday(wd: full, next: false)
            }
            // Abbreviations stand alone only directly before a time (`fri 16:00`, `ons kl 9`).
            if let abbr = weekdayOf(w, allowAbbr: true), p.timePhraseAt(i + 1, allowBare: true) != nil {
                p.take(i, 1, anchor: true)
                return .weekday(wd: abbr, next: false)
            }
        }
        return nil
    }

    private static func matchTime(_ p: inout Parser) -> Hm? {
        for i in 0..<p.toks.count {
            if let t = p.timePhraseAt(i, allowBare: p.anchors.contains(i - 1) && p.used[i - 1]) {
                p.take(i, t.len)
                return t.hm
            }
        }
        return nil
    }

    private enum BareRule { case asTyped, dayPm, next }

    private static func bareHour(_ h: Int, rule: BareRule, now: LocalDateTime) -> Int {
        if h == 12 || rule == .asTyped { return h }
        if rule == .dayPm { return h <= 7 ? h + 12 : h }
        let today = now.date
        let candidates = [h % 12, (h % 12) + 12]
        return candidates.first { at(today, $0, 0) > now } ?? candidates[0]
    }

    private static func extractText(_ p: Parser) -> String {
        let trailing: Set<Character> = [".", ",", ";", ":", "!", "?"]
        let words = zip(p.toks, p.used).compactMap { tok, used in used ? nil : tok.raw }
        func lead(_ k: Int) -> String? {
            k < words.count ? stripTrailing(words[k].lowercased(), trailing) : nil
        }
        var k = 0
        if lead(0) == "remind" || lead(0) == "påminn" {
            k = 1
            if lead(1) == "me" || lead(1) == "mig" { k = 2 }
        }
        if lead(k) == "to" || lead(k) == "att" { k += 1 }
        let edge: Set<Character> = [",", ";", ":", "–", "-"]
        return stripEdge(words.dropFirst(k).joined(separator: " "), edge)
    }

    private static func matchesRule(_ date: LocalDate, spec: RepeatSpec) -> Bool {
        switch spec.repeatKind {
        case .none: false
        case .daily: true
        case .weekdays: date.isoWeekday <= 5
        case .weekly: spec.weekdays.contains(date.isoWeekday)
        case .monthly: date.day == min(spec.monthDay ?? 1, date.lastDayOfMonth)
        }
    }
}
