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

    /// A recognised date, time or repeat phrase, as typed.
    public struct Phrase: Equatable, Sendable {
        /// UTF-16 offsets into the input, as UIKit text fields count.
        public let range: Range<Int>
        public let text: String

        /// What replaces the phrase to keep it as text.
        public var quoted: String { "\"\(text)\"" }
        /// Where the cursor goes after that: behind the closing quote.
        public var cursorAfterKeeping: Int { range.lowerBound + quoted.utf16.count }
        public var keepActionName: String { "Keep “\(text)” as text" }

        /// `input`, which this phrase was found in, with the phrase quoted.
        public func keeping(in input: String) -> String {
            let units = Array(input.utf16)
            guard range.upperBound <= units.count else { return input }
            let head = String(decoding: units[..<range.lowerBound], as: UTF16.self)
            let tail = String(decoding: units[range.upperBound...], as: UTF16.self)
            return head + quoted + tail
        }
    }

    public struct Analysis: Equatable, Sendable {
        public var parsed: ParseResult
        /// One per date, time and repeat phrase, in typed order.
        public var phrases: [Phrase]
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
        /// What was recognised in the input, to light up in the field.
        public var phrases: [Phrase]

        public init(
            title: String, dueDate: String? = nil, dueTime: String? = nil, repeatRule: String = "none",
            weekdays: [Int] = [], monthDay: Int? = nil, reminders: [ReminderInput] = [],
            matchedPhrase: Bool = false, isDateOnly: Bool = false, phrases: [Phrase] = []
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
            self.phrases = phrases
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

    /// Parses natural-language input into a reminder and says where each recognised phrase is.
    /// Phrases are removed from the text; a leading `remind [me]` / `påminn [mig]` and `to` / `att`
    /// are dropped too. Words in double quotes are never read; the quotes go when they kept
    /// something from being read.
    public static func analyzeReminder(_ input: String, now: LocalDateTime) -> Analysis {
        let pairs = quotePairs(Array(input.utf16))
        var parser = Parser(toks: tokenize(input, pairs: pairs))
        let found = recognise(&parser, now: now)
        let removed = pairs.indices.filter { protects(parser, pairs: pairs, $0, now: now) }.map { pairs[$0] }
        let units = Array(input.utf16)
        let phrases = parser.phrases.sorted { $0.start < $1.start }.map { phrase in
            let last = parser.toks[phrase.start + phrase.len - 1]
            let range = parser.toks[phrase.start].at..<(last.at + stripTrailing(last.raw, trailing).utf16.count)
            return Phrase(range: range, text: String(decoding: units[range], as: UTF16.self))
        }
        let text = extractText(parser, removing: removed)
        return Analysis(parsed: resolveDue(found, text: text, now: now), phrases: phrases)
    }

    public static func parseReminder(_ input: String, now: LocalDateTime) -> ParseResult {
        analyzeReminder(input, now: now).parsed
    }

    /// Maps quick-add text to a task plan. `#tag` tokens are kept verbatim in the title.
    public static func planQuickAdd(
        _ input: String, now: LocalDateTime, fallbackDueDate: LocalDate? = nil
    ) -> QuickAddPlan {
        let analysis = analyzeReminder(input, now: now)
        switch analysis.parsed {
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
                isDateOnly: false,
                phrases: analysis.phrases)
        case .noTime(let text):
            return QuickAddPlan(
                title: text.trimmingCharacters(in: .whitespacesAndNewlines),
                dueDate: fallbackDueDate?.description,
                matchedPhrase: false,
                isDateOnly: false,
                phrases: analysis.phrases)
        case .noText(let text):
            return QuickAddPlan(
                title: text.trimmingCharacters(in: .whitespacesAndNewlines),
                matchedPhrase: true,
                isDateOnly: true,
                phrases: analysis.phrases)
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

    private static let months: [String: Int] = [
        "january": 1, "januari": 1, "jan": 1,
        "february": 2, "februari": 2, "feb": 2,
        "march": 3, "mars": 3, "mar": 3,
        "april": 4, "apr": 4,
        "may": 5, "maj": 5,
        "june": 6, "juni": 6, "jun": 6,
        "july": 7, "juli": 7, "jul": 7,
        "august": 8, "augusti": 8, "aug": 8,
        "september": 9, "sept": 9, "sep": 9,
        "october": 10, "oktober": 10, "oct": 10, "okt": 10,
        "november": 11, "nov": 11,
        "december": 12, "dec": 12,
    ]

    private enum Unit {
        case min, hour, day, week

        var isDays: Bool { self == .day || self == .week }
    }

    private static let units: [String: Unit] = [
        "m": .min, "min": .min, "mins": .min, "minute": .min, "minutes": .min,
        "minut": .min, "minuter": .min,
        "h": .hour, "hr": .hour, "hrs": .hour, "hour": .hour, "hours": .hour,
        "t": .hour, "tim": .hour, "timme": .hour, "timmar": .hour,
        "d": .day, "day": .day, "days": .day, "dag": .day, "dagar": .day,
        "week": .week, "weeks": .week, "vecka": .week, "veckor": .week,
    ]

    /// Larger counts are left as text; the date arithmetic would overflow on absurd ones.
    private static let maxCount = 1_000_000

    private static let oneWords: Set<String> = ["a", "an", "one", "en", "ett"]
    private static let atWords: Set<String> = ["at", "kl", "klockan", "@"]
    private static let onWords: Set<String> = ["on", "på"]
    private static let nextWords: Set<String> = ["next", "nästa"]
    private static let everyWords: Set<String> = ["every", "varje"]
    private static let articles: Set<String> = ["the", "den"]
    private static let tomorrowWords: Set<String> = ["tomorrow", "imorgon", "tmrw"]
    /// Days whose Swedish ordinal ends in `a` (`1:a`, `22:a`).
    private static let aDays: Set<Int> = [1, 2, 21, 22, 31]
    private static let andWords: Set<String> = ["and", "och", "&", "+"]

    // MARK: Tokens and quotes

    private struct Token {
        let raw: String
        /// Lowercased, trailing punctuation removed.
        let w: String
        /// UTF-16 offset in the input.
        let at: Int
        /// The quote pair the token is inside, or `nil`.
        let pair: Int?

        init(_ raw: String, at: Int, pair: Int?) {
            self.raw = raw
            w = TimePhrases.stripTrailing(raw.lowercased(), TimePhrases.trailing)
            self.at = at
            self.pair = pair
        }
    }

    /// UTF-16 offsets of an opening and a closing quote.
    private struct Pair {
        let open: Int
        let close: Int
    }

    /// `"`, `“`, `”` and `„`.
    private static let quotes: Set<UInt16> = [0x22, 0x201C, 0x201D, 0x201E]
    private static let trailing: Set<Character> = [".", ",", ";", ":", "!", "?"]

    private static func isSpace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.properties.isWhitespace ?? false
    }

    private static func isSpaceOrPunctuation(_ unit: UInt16) -> Bool {
        guard let properties = Unicode.Scalar(unit)?.properties else { return false }
        switch properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
            .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return true
        default:
            return properties.isWhitespace
        }
    }

    /// A pair opens at the start or after a space or `(`, and closes before a space, punctuation or the end.
    private static func quotePairs(_ units: [UInt16]) -> [Pair] {
        var pairs: [Pair] = []
        var i = 0
        while i < units.count {
            if quotes.contains(units[i]), i == 0 || isSpace(units[i - 1]) || units[i - 1] == 0x28 {
                for j in (i + 1)..<units.count
                where quotes.contains(units[j]) && (j + 1 == units.count || isSpaceOrPunctuation(units[j + 1])) {
                    pairs.append(Pair(open: i, close: j))
                    i = j
                    break
                }
            }
            i += 1
        }
        return pairs
    }

    private static func tokenize(_ input: String, pairs: [Pair]) -> [Token] {
        let units = Array(input.utf16)
        return units.indices.split { isSpace(units[$0]) }.map { word in
            Token(
                String(decoding: units[word.startIndex..<word.endIndex], as: UTF16.self), at: word.startIndex,
                pair: pairs.firstIndex { word.startIndex <= $0.close && word.endIndex > $0.open })
        }
    }

    /// The token without the quote characters of `pairs`.
    private static func unquote(_ token: Token, _ pairs: [Pair]) -> Token {
        let quoteOffsets = Set(pairs.flatMap { [$0.open, $0.close] })
        let units = token.raw.utf16.enumerated().filter { !quoteOffsets.contains(token.at + $0.offset) }.map(\.element)
        return Token(String(decoding: units, as: UTF16.self), at: token.at, pair: nil)
    }

    // MARK: Parser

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

    private static func isAsciiDigits(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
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

    /// Quoted tokens are words that no phrase may use. A parser with a `focus` asks one question:
    /// would a phrase be read inside one pair? It only takes phrases that reach those tokens.
    private struct Parser {
        let toks: [Token]
        var used: [Bool]
        /// Indices that end a day/date/repeat phrase; a bare number right after one is an hour.
        var anchors: Set<Int>
        /// First token and token count of each phrase taken.
        var phrases: [(start: Int, len: Int)] = []
        /// Tokens of phrases found outside the focus: not words when finding first and last.
        let ignored: [Bool]
        let focus: Set<Int>?

        init(toks: [Token], focus: Set<Int>? = nil, ignored: [Bool] = [], anchors: Set<Int> = []) {
            self.toks = toks
            used = Array(repeating: false, count: toks.count)
            self.focus = focus
            self.ignored = ignored
            self.anchors = anchors
        }

        func free(_ i: Int) -> Bool {
            i >= 0 && i < toks.count && !used[i] && toks[i].pair == nil
        }

        func w(_ i: Int) -> String? {
            free(i) ? toks[i].w : nil
        }

        func word(_ i: Int, isIn words: Set<String>) -> Bool {
            w(i).map(words.contains) ?? false
        }

        /// False when a focus parser has no use for the phrase.
        @discardableResult
        mutating func take(_ start: Int, _ len: Int, anchor: Bool = false) -> Bool {
            if let focus, !(start..<(start + len)).contains(where: focus.contains) { return false }
            for k in start..<(start + len) { used[k] = true }
            if anchor { anchors.insert(start + len - 1) }
            phrases.append((start, len))
            return true
        }

        /// Indices of a leading `remind [me]` / `påminn [mig]` and `to` / `att`.
        func lead() -> [Int] {
            let rest = toks.indices.filter { !used[$0] }
            func word(_ k: Int) -> String? {
                k < rest.count ? toks[rest[k]].w : nil
            }
            var k = 0
            if word(0) == "remind" || word(0) == "påminn" {
                k = word(1) == "me" || word(1) == "mig" ? 2 : 1
            }
            if word(k) == "to" || word(k) == "att" { k += 1 }
            return Array(rest.prefix(k))
        }

        /// Tokens that don't count as words of the task: other phrases, `#tags` and the lead.
        private func skippable() -> (Int) -> Bool {
            let lead = Set(lead())
            return { i in
                used[i] || (i < ignored.count && ignored[i]) || lead.contains(i) || toks[i].raw.hasPrefix("#")
            }
        }

        /// Nothing but skippable tokens and times before `i`.
        func isFirst(_ i: Int) -> Bool {
            let skip = skippable()
            var k = 0
            while k < i {
                let len = skip(k) ? 1 : (timePhraseAt(k, allowBare: false)?.len ?? 0)
                if len == 0 { return false }
                k += len
            }
            return k == i
        }

        /// Nothing but skippable tokens and times from `i` on; a bare hour may come first.
        func isLast(_ i: Int) -> Bool {
            let skip = skippable()
            var k = i
            while k < toks.count {
                let len =
                    skip(k)
                    ? 1
                    : (timePhraseAt(k, allowBare: false)?.len
                        ?? (k == i && timeAt(k, allowBare: true) != nil ? 1 : 0))
                if len == 0 { return false }
                k += len
            }
            return true
        }

        /// Time at token `i`; bare hours only when `allowBare`.
        func timeAt(_ i: Int, allowBare: Bool) -> MatchedTime? {
            guard let w = w(i) else { return nil }
            let next = self.w(i + 1)
            let nextAmpm = isAmpm(next) ? next : nil

            if let m = w.wholeMatch(of: /^([0-9]{1,2})[:.]([0-9]{2})(am|pm)?$/),
                let h = Int(m.1), let min = Int(m.2)
            {
                let suffix = m.3.map(String.init)
                guard let t = makeHm(h, min, ampm: suffix ?? nextAmpm) else { return nil }
                return MatchedTime(hm: t, len: suffix == nil && nextAmpm != nil ? 2 : 1)
            }
            if let m = w.wholeMatch(of: /^([0-9]{1,2})(am|pm)$/), let h = Int(m.1) {
                guard let t = makeHm(h, 0, ampm: String(m.2)) else { return nil }
                return MatchedTime(hm: t, len: 1)
            }
            if w.count <= 2 && isAsciiDigits(w), let h = Int(w) {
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

        /// Time phrase at `i`, including a leading `at` / `kl` / `klockan`.
        func timePhraseAt(_ i: Int, allowBare: Bool) -> MatchedTime? {
            if word(i, isIn: atWords) {
                guard let t = timeAt(i + 1, allowBare: true) else { return nil }
                return MatchedTime(hm: t.hm, len: t.len + 1)
            }
            return timeAt(i, allowBare: allowBare)
        }

        /// Day of month at `i`: `15th`, `15:e`, `1:a`, `1a` after `den`, or a plain `15` when `allowPlain`.
        func monthDayAt(_ i: Int, allowPlain: Bool, den: Bool = false) -> Int? {
            guard free(i) else { return nil }
            let raw = stripTrailing(toks[i].raw.lowercased(), [".", ",", ";", "!", "?"])
            guard let m = raw.wholeMatch(of: /^([0-9]{1,2})(st|nd|rd|th|:e|e|:a|a)?$/),
                m.2 != nil || allowPlain,
                m.2 != "a" || den,
                let day = Int(m.1), (1...31).contains(day)
            else { return nil }
            if (m.2 == "a" || m.2 == ":a") && !aDays.contains(day) { return nil }
            return day
        }

        /// `[on] [the|den] 15th` → `(day, len)`.
        func onTheDayAt(_ i: Int) -> (day: Int, len: Int)? {
            var k = i
            if word(k, isIn: onWords) { k += 1 }
            let article = word(k, isIn: articles)
            let den = w(k) == "den"
            if article { k += 1 }
            guard let day = monthDayAt(k, allowPlain: article, den: den) else { return nil }
            return (day, k + 1 - i)
        }

        /// `onTheDayAt` for a one-off: a plain number only after `den`; `plain` marks that form.
        func dayOfMonthAt(_ i: Int) -> (day: Int, len: Int, plain: Bool)? {
            guard let on = onTheDayAt(i) else { return nil }
            let k = i + on.len - 1
            let plain = w(k).map(isAsciiDigits) ?? false
            if plain && (w(k - 1) != "den" || isAmpm(w(k + 1))) { return nil }
            return (on.day, on.len, plain)
        }

        /// `[on] [the|den] 27 [of] dec [2027]` or `dec 27 [2027]` at `i`.
        func monthDateAt(_ i: Int) -> (day: Int, month: Int, year: Int?, len: Int)? {
            var k = i
            if word(k, isIn: onWords) { k += 1 }
            let den = w(k) == "den"
            if word(k, isIn: articles) { k += 1 }
            // A number right after `at` / `kl` is an hour.
            var day = word(k - 1, isIn: atWords) ? nil : monthDayAt(k, allowPlain: true, den: den)
            let monthWord: String?
            let end: Int
            if day != nil {
                end = w(k + 1) == "of" ? k + 2 : k + 1
                monthWord = w(end)
            } else {
                monthWord = w(k)
                end = k + 1
                day = isAmpm(w(end + 1)) ? nil : monthDayAt(end, allowPlain: true)
            }
            guard let day, let monthWord, let month = months[monthWord] else { return nil }
            let year = w(end + 1).flatMap { $0.count == 4 && isAsciiDigits($0) ? Int($0) : nil }
            return (day, month, year, end + (year == nil ? 1 : 2) - i)
        }

        /// Start of a weekday (`fredag`, `on fri`, `next friday`) directly before `i`, else `i`.
        func weekdayBefore(_ i: Int) -> Int {
            if weekdayOf(w(i - 1), allowAbbr: true) == nil { return i }
            return word(i - 2, isIn: onWords) || word(i - 2, isIn: nextWords) ? i - 2 : i - 1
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
                if word(k, isIn: andWords), weekdayOf(w(k + 1), allowAbbr: true) != nil {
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
        /// Monthly day; `nil` = today's day of month.
        let monthDay: Int?
    }

    private static func matchRepeat(_ p: inout Parser) -> RepeatSpec? {
        for i in 0..<p.toks.count {
            guard let w = p.w(i) else { continue }

            if (w == "daily" || w == "dagligen") && p.take(i, 1, anchor: true) {
                return RepeatSpec(repeatKind: .daily, weekdays: [], monthDay: nil)
            }

            if everyWords.contains(w) {
                let n = p.w(i + 1)
                if (n == "day" || n == "dag") && p.take(i, 2, anchor: true) {
                    return RepeatSpec(repeatKind: .daily, weekdays: [], monthDay: nil)
                }
                if (n == "weekday" || n == "vardag") && p.take(i, 2, anchor: true) {
                    return RepeatSpec(repeatKind: .weekdays, weekdays: [], monthDay: nil)
                }
                if n == "month" || n == "månad" {
                    let on = p.onTheDayAt(i + 2)
                    if p.take(i, 2 + (on?.len ?? 0), anchor: true) {
                        return RepeatSpec(repeatKind: .monthly, weekdays: [], monthDay: on?.day)
                    }
                }
                if n == "week" || n == "vecka" {
                    let list = p.word(i + 2, isIn: onWords) ? p.weekdayListAt(i + 3) : nil
                    if p.take(i, 2 + (list.map { $0.len + 1 } ?? 0), anchor: true) {
                        return RepeatSpec(repeatKind: .weekly, weekdays: list?.days ?? [], monthDay: nil)
                    }
                }
                if let day = p.monthDayAt(i + 1, allowPlain: false), p.take(i, 2, anchor: true) {
                    return RepeatSpec(repeatKind: .monthly, weekdays: [], monthDay: day)
                }
                if let list = p.weekdayListAt(i + 1), p.take(i, 1 + list.len, anchor: true) {
                    return RepeatSpec(repeatKind: .weekly, weekdays: list.days, monthDay: nil)
                }
            }

            // `den 15 varje månad`, `the 15th of every month`, `on the 15th every month`
            if let on = p.onTheDayAt(i) {
                var k = i + on.len
                if p.w(k) == "of" { k += 1 }
                if p.word(k, isIn: everyWords), p.w(k + 1) == "month" || p.w(k + 1) == "månad",
                    p.take(i, k + 2 - i, anchor: true)
                {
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
            if let m = a.wholeMatch(of: /^([0-9]+)([a-zåäö]+)$/),
                let n = Int(m.1), (1...maxCount).contains(n), let unit = units[String(m.2)],
                p.take(i, 2, anchor: unit.isDays)
            {
                return Relative(unit: unit, n: n)
            }
            let n = isAsciiDigits(a) ? (Int(a) ?? 0) : (oneWords.contains(a) ? 1 : 0)
            if (1...maxCount).contains(n), let unitWord = p.w(i + 2), let unit = units[unitWord],
                p.take(i, 3, anchor: unit.isDays)
            {
                return Relative(unit: unit, n: n)
            }
        }
        return nil
    }

    /// The next such day and month from today, today included; `nil` when no year has it (31 Nov).
    private static func nextDate(_ today: LocalDate, month: Int, day: Int) -> LocalDate? {
        // Nine years cover the longest gap between two 29 Februaries.
        (today.year...(today.year + 8)).lazy
            .compactMap { LocalDate(year: $0, month: month, day: day) }
            .first { $0 >= today }
    }

    /// A calendar date; without a year it is the next such one.
    private static func dateOf(_ today: LocalDate, year: Int?, month: Int, day: Int) -> LocalDate? {
        guard let year else { return nextDate(today, month: month, day: day) }
        return LocalDate(year: year, month: month, day: day)
    }

    /// `2026-11-20`, `20/11[/2027]` or a month name, with any weekday directly before it.
    private static func matchDate(_ p: inout Parser, now: LocalDateTime) -> LocalDate? {
        let today = now.date
        for i in 0..<p.toks.count {
            var k = i
            if p.word(k, isIn: onWords) { k += 1 }
            if p.word(k, isIn: articles) { k += 1 }
            let w = p.w(k) ?? ""
            var date: LocalDate?
            var end = k + 1
            if let m = w.wholeMatch(of: /^([0-9]{4})-([0-9]{2})-([0-9]{2})$/),
                let y = Int(m.1), let mo = Int(m.2), let d = Int(m.3)
            {
                date = dateOf(today, year: y, month: mo, day: d)
            } else if let m = w.wholeMatch(of: /^([0-9]{1,2})\/([0-9]{1,2})(?:\/([0-9]{4}|[0-9]{2}))?$/),
                let d = Int(m.1), let mo = Int(m.2)
            {
                let year = m.3.flatMap { text in Int(text).map { text.count == 2 ? 2000 + $0 : $0 } }
                date = dateOf(today, year: year, month: mo, day: d)
            } else if let named = p.monthDateAt(i) {
                date = dateOf(today, year: named.year, month: named.month, day: named.day)
                end = i + named.len
            }
            guard let date else { continue }
            let start = p.weekdayBefore(i)
            if p.take(start, end - start, anchor: true) { return date }
        }
        return nil
    }

    /// A day of month (`27e`, `on the 27th`, `den 27`). It counts as the first or last words of the
    /// task or right before a time; a plain `den 27` counts anywhere.
    private static func matchDayOfMonth(_ p: inout Parser, needsWeekday: Bool) -> Int? {
        for i in 0..<p.toks.count {
            guard let found = p.dayOfMonthAt(i) else { continue }
            let start = p.weekdayBefore(i)
            if needsWeekday && start == i { continue }
            let end = i + found.len
            if !found.plain && !p.isFirst(start) && !p.isLast(end) && p.timePhraseAt(end, allowBare: false) == nil {
                continue
            }
            if p.take(start, end - start, anchor: true) { return found.day }
        }
        return nil
    }

    private struct Weekday {
        let wd: Int
        let next: Bool
    }

    private enum DayWord {
        case date(LocalDate)
        case weekday(Weekday)
    }

    /// `next week` / `nästa vecka` at `i`, with a weekday on either side of it.
    private static func nextWeekAt(_ p: Parser, _ i: Int) -> (wd: Int?, len: Int)? {
        func week(_ k: Int) -> Bool {
            (p.w(k) == "next" && p.w(k + 1) == "week") || (p.w(k) == "nästa" && p.w(k + 1) == "vecka")
        }
        func skipOn(_ k: Int) -> Int {
            p.word(k, isIn: onWords) ? k + 1 : k
        }
        if week(i) {
            let k = skipOn(i + 2)
            let wd = weekdayOf(p.w(k), allowAbbr: true)
            return (wd, wd == nil ? 2 : k + 1 - i)
        }
        var k = skipOn(i)
        if p.word(k, isIn: nextWords) { k += 1 }
        guard let wd = weekdayOf(p.w(k), allowAbbr: true) else { return nil }
        let after = skipOn(k + 1)
        return week(after) ? (wd, after + 2 - i) : nil
    }

    private static func matchDayWord(_ p: inout Parser, now: LocalDateTime) -> DayWord? {
        let today = now.date
        func day(_ start: Int, _ len: Int, _ date: LocalDate) -> DayWord? {
            p.take(start, len, anchor: true) ? .date(date) : nil
        }
        func weekday(_ start: Int, _ len: Int, _ wd: Int, next: Bool) -> DayWord? {
            p.take(start, len, anchor: true) ? .weekday(Weekday(wd: wd, next: next)) : nil
        }
        for i in 0..<p.toks.count {
            guard let w = p.w(i) else { continue }
            let n = p.w(i + 1)
            let found: DayWord?

            // `day after tomorrow`, `the day after tomorrow`
            let k = w == "the" ? i + 1 : i
            if let nextWeek = nextWeekAt(p, i) {
                let monday = today.weekStart.adding(days: 7)
                found = day(i, nextWeek.len, monday.adding(days: (nextWeek.wd ?? 1) - 1))
            } else if p.w(k) == "day", p.w(k + 1) == "after", p.word(k + 2, isIn: tomorrowWords) {
                found = day(i, k + 3 - i, today.adding(days: 2))
            } else if w == "övermorgon" {
                found = day(i, 1, today.adding(days: 2))
            } else if w == "i" && n == "övermorgon" {
                found = day(i, 2, today.adding(days: 2))
            } else if w == "today" || w == "idag" {
                found = day(i, 1, today)
            } else if tomorrowWords.contains(w) {
                found = day(i, 1, today.adding(days: 1))
            } else if w == "i" && (n == "dag" || n == "morgon") {
                found = day(i, 2, n == "dag" ? today : today.adding(days: 1))
            } else if nextWords.contains(w) || onWords.contains(w), let wd = weekdayOf(n, allowAbbr: true) {
                found = weekday(i, 2, wd, next: nextWords.contains(w))
            } else if let full = weekdayOf(w, allowAbbr: false) {
                found = weekday(i, 1, full, next: false)
            } else if let abbr = weekdayOf(w, allowAbbr: true), p.timePhraseAt(i + 1, allowBare: true) != nil {
                // Abbreviations stand alone only directly before a time (`fri 16:00`, `ons kl 9`).
                found = weekday(i, 1, abbr, next: false)
            } else {
                found = nil
            }
            if let found { return found }
        }
        return nil
    }

    /// A short weekday without a time counts only as the last word (`handla fre`).
    private static func matchLastWeekday(_ p: inout Parser) -> Weekday? {
        for i in 0..<p.toks.count {
            if let wd = weekdayOf(p.w(i), allowAbbr: true), p.isLast(i + 1), p.take(i, 1, anchor: true) {
                return Weekday(wd: wd, next: false)
            }
        }
        return nil
    }

    private static func matchTime(_ p: inout Parser) -> Hm? {
        for i in 0..<p.toks.count {
            if let t = p.timePhraseAt(i, allowBare: p.anchors.contains(i - 1)), p.take(i, t.len) {
                return t.hm
            }
        }
        return nil
    }

    private struct Found {
        var repeatSpec: RepeatSpec?
        var relative: Relative?
        /// A date that needs no time to resolve.
        var date: LocalDate?
        var weekday: Weekday?
        var monthDay: Int?
        /// `today` / `idag` names a day but keeps the next-occurrence rule for bare hours.
        var todayWord = false
        var time: Hm?
    }

    /// Takes every phrase of the input: repeat, then one date, then one time.
    private static func recognise(_ p: inout Parser, now: LocalDateTime) -> Found {
        let today = now.date
        var found = Found()
        found.repeatSpec = matchRepeat(&p)
        found.relative = matchRelative(&p)
        // `in 20 min` is complete on its own; nothing else is parsed as a date or time.
        if let relative = found.relative, !relative.unit.isDays { return found }

        if let relative = found.relative {
            found.date = today.adding(days: relative.unit == .week ? relative.n * 7 : relative.n)
        } else {
            found.date = matchDate(&p, now: now)
        }
        // Clearer dates win over a bare day of month or a lone short weekday.
        if found.date == nil { found.monthDay = matchDayOfMonth(&p, needsWeekday: true) }
        if found.date == nil && found.monthDay == nil {
            switch matchDayWord(&p, now: now) {
            case .date(let date):
                found.date = date
                found.todayWord = date == today
            case .weekday(let weekday):
                found.weekday = weekday
            case nil:
                found.monthDay = matchDayOfMonth(&p, needsWeekday: false)
                if found.monthDay == nil { found.weekday = matchLastWeekday(&p) }
            }
        }
        found.time = matchTime(&p)
        return found
    }

    /// The next such day of month, today included unless a typed time has passed.
    private static func nextMonthDay(_ day: Int, time: Hm?, now: LocalDateTime) -> LocalDate {
        let today = now.date
        var (year, month) = (today.year, today.month)
        while true {
            if let date = LocalDate(year: year, month: month, day: day), date >= today {
                if let time, date == today, at(today, time.h, time.m) <= now {
                    // Passed: the next month that has the day.
                } else {
                    return date
                }
            }
            (year, month) = month == 12 ? (year + 1, 1) : (year, month + 1)
        }
    }

    private enum BareRule { case asTyped, dayPm, next }

    /// Hour for a bare `1`–`12`; see `bareHour` in `src/lib/time-phrases.ts`.
    private static func bareHour(_ h: Int, rule: BareRule, now: LocalDateTime) -> Int {
        if h == 12 || rule == .asTyped { return h }
        if rule == .dayPm { return h <= 7 ? h + 12 : h }
        let today = now.date
        let candidates = [h % 12, (h % 12) + 12]
        return candidates.first { at(today, $0, 0) > now } ?? candidates[0]
    }

    /// The unused words, without the lead and the quote pairs that kept something from being read.
    private static func extractText(_ p: Parser, removing: [Pair]) -> String {
        let lead = Set(p.lead())
        let words = p.toks.indices
            .filter { !p.used[$0] && !lead.contains($0) }
            .map { unquote(p.toks[$0], removing).raw }
            .filter { !$0.isEmpty }
        return stripEdge(words.joined(separator: " "), [",", ";", ":", "–", "-"])
    }

    /// Whether the pair's words would be read as a date, time or repeat if nothing else were.
    private static func protects(_ p: Parser, pairs: [Pair], _ n: Int, now: LocalDateTime) -> Bool {
        var toks: [Token] = []
        var focus: Set<Int> = []
        var ignored: [Bool] = []
        var anchors: Set<Int> = []
        for (i, token) in p.toks.enumerated() {
            let open = token.pair == n ? unquote(token, [pairs[n]]) : token
            if open.raw.isEmpty { continue }
            if token.pair == n { focus.insert(toks.count) }
            if p.anchors.contains(i) { anchors.insert(toks.count) }
            ignored.append(p.used[i])
            toks.append(open)
        }
        var inner = Parser(toks: toks, focus: focus, ignored: ignored, anchors: anchors)
        _ = recognise(&inner, now: now)
        return !inner.phrases.isEmpty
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

    private static func resolveDue(_ found: Found, text: String, now: LocalDateTime) -> ParseResult {
        let today = now.date
        var date = found.date
        var time = found.time
        let hasTime: Bool

        if let relative = found.relative, !relative.unit.isDays {
            let minutes = relative.unit == .min ? relative.n : relative.n * 60
            let target = now.minuteFloor.adding(minutes: minutes)
            date = target.date
            time = Hm(h: target.hour, m: target.minute)
            hasTime = true
        } else {
            if let t = time, t.bare {
                let hasDay =
                    found.relative != nil || (date != nil && !found.todayWord) || found.weekday != nil
                    || found.monthDay != nil
                let rule: BareRule = found.repeatSpec != nil ? .asTyped : hasDay ? .dayPm : .next
                time = Hm(h: bareHour(t.h, rule: rule, now: now), m: t.m)
            }
            hasTime = time != nil
            if let monthDay = found.monthDay { date = nextMonthDay(monthDay, time: time, now: now) }
            // `in N days` keeps the current time of day.
            if time == nil, found.relative?.unit == .day {
                time = Hm(h: now.hour, m: now.minute)
            }
        }

        if found.repeatSpec == nil && date == nil && found.weekday == nil && time == nil {
            return .noTime(text: text)
        }
        if text.isEmpty {
            return .noText(text: text)
        }

        let tod = time ?? Hm(h: 9, m: 0)

        if let weekday = found.weekday {
            var days = (weekday.wd - today.isoWeekday + 7) % 7
            if days == 0 && (weekday.next || at(today, tod.h, tod.m) <= now) { days = 7 }
            date = today.adding(days: days)
        }

        if let repeatSpec = found.repeatSpec {
            let anchorDay = date ?? today
            let weekdays =
                repeatSpec.repeatKind == .weekly && repeatSpec.weekdays.isEmpty
                ? [anchorDay.isoWeekday] : repeatSpec.weekdays
            let monthDay = repeatSpec.repeatKind == .monthly ? (repeatSpec.monthDay ?? anchorDay.day) : nil
            let spec = RepeatSpec(repeatKind: repeatSpec.repeatKind, weekdays: weekdays, monthDay: monthDay)
            // First occurrence: the first matching day on/after the start whose time is still ahead.
            var day = anchorDay
            var first = at(day, tod.h, tod.m)
            for _ in 0..<800 {
                let candidate = at(day, tod.h, tod.m)
                if matchesRule(day, spec: spec) && candidate > now {
                    first = candidate
                    break
                }
                day = day.adding(days: 1)
            }
            let sortedDays = spec.repeatKind == .weekly ? Array(Set(spec.weekdays)).sorted() : []
            return .parsed(
                ParsedReminder(
                    text: text, remindAt: first, repeatKind: spec.repeatKind,
                    weekdays: sortedDays, monthDay: spec.monthDay, hasTime: hasTime))
        }

        // A time without a date: today, or tomorrow once it has passed.
        let resolvedDate = date ?? (at(today, tod.h, tod.m) > now ? today : today.adding(days: 1))
        return .parsed(
            ParsedReminder(
                text: text, remindAt: at(resolvedDate, tod.h, tod.m),
                repeatKind: .none, weekdays: [], monthDay: nil, hasTime: hasTime))
    }
}
