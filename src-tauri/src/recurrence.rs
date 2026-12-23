//! Recurrence rules and naive local wall-clock time, shared by tasks (repeat) and their
//! reminders.
//!
//! Times are stored as `%Y-%m-%dT%H:%M:%S%.3f` local strings, so string comparison orders
//! them and "09:00" stays 09:00 across DST and time-zone changes. A repeating series keeps
//! its `HH:MM` anchor; every occurrence returns to it, moved out of a DST gap when needed.
//!
//! The iPhone's twin is `ios/Packages/BadgerCore/Sources/BadgerCore/Recurrence.swift`; both
//! pass the case table in `tests/fixtures/recurrence-cases.json`.

use chrono::{Datelike, Duration, NaiveDate, NaiveDateTime, NaiveTime, TimeZone, Timelike};

use crate::AppError;

fn custom(msg: &str) -> AppError {
    AppError::Custom(msg.to_string())
}

/// Storage format of every timestamp (tasks, reminders and notes alike).
pub const TIMESTAMP_FORMAT: &str = "%Y-%m-%dT%H:%M:%S%.3f";
/// Storage format of `TimeOfDay`.
const TIME_OF_DAY_FORMAT: &str = "%H:%M";
/// How far ahead the occurrence search looks. Every rule matches at least once a month.
const SEARCH_DAYS: i64 = 400;

// ── Recurrence rule ───────────────────────────────────────────────────────────

/// A recurrence rule. One-off reminders have no rule (`Option<Rule>` is `None`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Rule {
    Daily,
    /// Monday to Friday.
    Weekdays,
    /// ISO weekdays (1 = Monday … 7 = Sunday), sorted, deduplicated, never empty.
    Weekly(Vec<u32>),
    /// Day of the month, 1–31; shorter months use their last day.
    Monthly(u32),
}

impl Rule {
    /// Builds a rule from user input, with user-facing validation messages.
    pub fn from_input(
        repeat: &str,
        weekdays: &[i64],
        month_day: Option<i64>,
    ) -> Result<Option<Rule>, AppError> {
        match repeat {
            "none" => Ok(None),
            "daily" => Ok(Some(Rule::Daily)),
            "weekdays" => Ok(Some(Rule::Weekdays)),
            "weekly" => {
                if weekdays.is_empty() {
                    return Err(custom("Pick at least one weekday"));
                }
                let mut days = Vec::with_capacity(weekdays.len());
                for &d in weekdays {
                    match u32::try_from(d) {
                        Ok(d) if (1..=7).contains(&d) => days.push(d),
                        _ => return Err(custom("Invalid weekday")),
                    }
                }
                days.sort_unstable();
                days.dedup();
                Ok(Some(Rule::Weekly(days)))
            }
            "monthly" => match month_day.and_then(|d| u32::try_from(d).ok()) {
                Some(d) if (1..=31).contains(&d) => Ok(Some(Rule::Monthly(d))),
                _ => Err(custom("Pick a day of the month (1–31)")),
            },
            _ => Err(custom("Invalid repeat")),
        }
    }

    /// Reads a rule back from its stored columns (`Repeat`, `Weekdays`, `MonthDay`).
    pub fn from_columns(
        repeat: &str,
        weekdays: &str,
        month_day: Option<i64>,
    ) -> Result<Option<Rule>, AppError> {
        let days: Vec<i64> = parse_weekdays(weekdays)
            .into_iter()
            .map(i64::from)
            .collect();
        Rule::from_input(repeat, &days, month_day)
    }

    /// Whether an occurrence falls on `date`.
    pub fn matches(&self, date: NaiveDate) -> bool {
        let weekday = date.weekday().number_from_monday();
        match self {
            Rule::Daily => true,
            Rule::Weekdays => weekday <= 5,
            Rule::Weekly(days) => days.contains(&weekday),
            Rule::Monthly(day) => date.day() == (*day).min(last_day_of_month(date)),
        }
    }
}

/// `Repeat` column value for an optional rule.
pub fn repeat_name(rule: Option<&Rule>) -> &'static str {
    match rule {
        None => "none",
        Some(Rule::Daily) => "daily",
        Some(Rule::Weekdays) => "weekdays",
        Some(Rule::Weekly(_)) => "weekly",
        Some(Rule::Monthly(_)) => "monthly",
    }
}

/// `Weekdays` column value: `"1,4"` for weekly rules, empty otherwise.
pub fn weekdays_column(rule: Option<&Rule>) -> String {
    match rule {
        Some(Rule::Weekly(days)) => days
            .iter()
            .map(u32::to_string)
            .collect::<Vec<_>>()
            .join(","),
        _ => String::new(),
    }
}

/// `MonthDay` column value: the day for monthly rules, `NULL` otherwise.
pub fn month_day_column(rule: Option<&Rule>) -> Option<i64> {
    match rule {
        Some(Rule::Monthly(day)) => Some(i64::from(*day)),
        _ => None,
    }
}

/// Parses a stored `Weekdays` value; ignores anything that is not 1–7.
pub fn parse_weekdays(stored: &str) -> Vec<u32> {
    stored
        .split(',')
        .filter_map(|s| s.trim().parse::<u32>().ok())
        .filter(|d| (1..=7).contains(d))
        .collect()
}

fn last_day_of_month(date: NaiveDate) -> u32 {
    let (y, m) = (date.year(), date.month());
    let next = if m == 12 {
        NaiveDate::from_ymd_opt(y + 1, 1, 1)
    } else {
        NaiveDate::from_ymd_opt(y, m + 1, 1)
    };
    next.and_then(|n| n.pred_opt()).map_or(28, |d| d.day())
}

// ── Local time ────────────────────────────────────────────────────────────────

/// Whether `naive` exists on the local clock (false inside a DST gap).
pub fn local_exists(naive: NaiveDateTime) -> bool {
    chrono::Local
        .from_local_datetime(&naive)
        .earliest()
        .is_some()
}

/// The local wall-clock time now.
pub fn local_now() -> NaiveDateTime {
    chrono::Local::now().naive_local()
}

/// Moves a time that does not exist locally (DST gap) to the first valid minute after.
/// `exists` is `local_exists` outside tests.
pub fn resolve_gap(naive: NaiveDateTime, exists: impl Fn(NaiveDateTime) -> bool) -> NaiveDateTime {
    if exists(naive) {
        return naive;
    }
    let Some(mut t) = naive.with_second(0).and_then(|t| t.with_nanosecond(0)) else {
        return naive;
    };
    // A gap is at most a few hours; give up after a day and keep the original.
    for _ in 0..(24 * 60) {
        t += Duration::minutes(1);
        if exists(t) {
            return t;
        }
    }
    naive
}

/// Parses a timestamp from the frontend or the database. Seconds and fractions are optional.
pub fn parse_timestamp(s: &str) -> Result<NaiveDateTime, AppError> {
    let s = s.trim();
    NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S%.f")
        .or_else(|_| NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M"))
        .map_err(|_| custom("Invalid time"))
}

pub fn format_timestamp(t: NaiveDateTime) -> String {
    t.format(TIMESTAMP_FORMAT).to_string()
}

pub fn format_time_of_day(t: NaiveTime) -> String {
    t.format(TIME_OF_DAY_FORMAT).to_string()
}

/// Parses a stored `TimeOfDay` (`HH:MM`).
pub fn parse_time_of_day(s: &str) -> Result<NaiveTime, AppError> {
    NaiveTime::parse_from_str(s.trim(), TIME_OF_DAY_FORMAT).map_err(|_| custom("Invalid time"))
}

/// `HH:MM` of `t`, seconds dropped: the anchor every occurrence returns to.
pub fn anchor_of(t: NaiveDateTime) -> NaiveTime {
    NaiveTime::from_hms_opt(t.hour(), t.minute(), 0).unwrap_or(NaiveTime::MIN)
}

// ── Occurrences ───────────────────────────────────────────────────────────────

/// The occurrence on `date` at `time_of_day`, moved out of a DST gap.
fn occurrence_on(
    date: NaiveDate,
    time_of_day: NaiveTime,
    exists: &impl Fn(NaiveDateTime) -> bool,
) -> NaiveDateTime {
    resolve_gap(date.and_time(time_of_day), exists)
}

/// First occurrence at or after `start`: a recurring reminder's first time, moved forward
/// onto the first matching day (`every weekday 9` typed on Saturday → Monday 09:00).
pub fn first_occurrence(
    rule: &Rule,
    start: NaiveDateTime,
    time_of_day: NaiveTime,
    exists: impl Fn(NaiveDateTime) -> bool,
) -> Option<NaiveDateTime> {
    (0..SEARCH_DAYS)
        .filter_map(|i| start.date().checked_add_signed(Duration::days(i)))
        .filter(|d| rule.matches(*d))
        .map(|d| occurrence_on(d, time_of_day, &exists))
        .find(|t| *t >= start)
}

/// First occurrence strictly after `after`, at `time_of_day`.
pub fn next_occurrence(
    rule: &Rule,
    after: NaiveDateTime,
    time_of_day: NaiveTime,
    exists: impl Fn(NaiveDateTime) -> bool,
) -> Option<NaiveDateTime> {
    (0..SEARCH_DAYS)
        .filter_map(|i| after.date().checked_add_signed(Duration::days(i)))
        .filter(|d| rule.matches(*d))
        .map(|d| occurrence_on(d, time_of_day, &exists))
        .find(|t| *t > after)
}

/// The latest occurrence in `(remind_at, now]`, if any: where a recurring reminder that
/// came due (or was ignored) moves to, so missed occurrences collapse into one.
pub fn latest_due_occurrence(
    rule: &Rule,
    remind_at: NaiveDateTime,
    time_of_day: NaiveTime,
    now: NaiveDateTime,
    exists: impl Fn(NaiveDateTime) -> bool,
) -> Option<NaiveDateTime> {
    for i in 0..SEARCH_DAYS {
        let date = now.date().checked_sub_signed(Duration::days(i))?;
        if date < remind_at.date() {
            return None;
        }
        if !rule.matches(date) {
            continue;
        }
        let t = occurrence_on(date, time_of_day, &exists);
        if t <= remind_at {
            return None;
        }
        if t <= now {
            return Some(t);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    fn at(s: &str) -> NaiveDateTime {
        parse_timestamp(s).unwrap()
    }

    fn tod(s: &str) -> NaiveTime {
        parse_time_of_day(s).unwrap()
    }

    // ── Shared case table ─────────────────────────────────────────────────────

    /// `tests/fixtures/recurrence-cases.json`, which `RecurrenceTests.swift` runs too.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Cases {
        input: Vec<InputCase>,
        columns: Vec<ColumnsCase>,
        read: Vec<ReadCase>,
        stored_weekdays: Vec<WeekdaysCase>,
        resolve_gap: Vec<GapCase>,
        first: Vec<OccurrenceCase>,
        next: Vec<OccurrenceCase>,
        latest_due: Vec<OccurrenceCase>,
    }

    /// A rule as the table writes it, built directly rather than through `from_input`.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct RuleSpec {
        repeat: String,
        #[serde(default)]
        weekdays: Vec<i64>,
        month_day: Option<i64>,
    }

    impl RuleSpec {
        fn rule(&self) -> Option<Rule> {
            let number = |n: i64| u32::try_from(n).unwrap();
            match self.repeat.as_str() {
                "none" => None,
                "daily" => Some(Rule::Daily),
                "weekdays" => Some(Rule::Weekdays),
                "weekly" => Some(Rule::Weekly(
                    self.weekdays.iter().map(|&d| number(d)).collect(),
                )),
                "monthly" => Some(Rule::Monthly(number(self.month_day.unwrap()))),
                other => panic!("no rule named {other}"),
            }
        }
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct InputCase {
        name: String,
        input: RuleSpec,
        rule: Option<RuleSpec>,
        error: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct Columns {
        repeat: String,
        weekdays: String,
        month_day: Option<i64>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ColumnsCase {
        name: String,
        rule: RuleSpec,
        columns: Columns,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ReadCase {
        name: String,
        columns: Columns,
        rule: Option<RuleSpec>,
        error: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct WeekdaysCase {
        name: String,
        stored: String,
        weekdays: Vec<u32>,
    }

    /// A simulated spring-forward: every time in `hour` on `date` is missing.
    #[derive(Deserialize, Clone)]
    #[serde(deny_unknown_fields)]
    struct Gap {
        date: String,
        hour: u32,
    }

    fn exists_outside(gap: Option<Gap>) -> impl Fn(NaiveDateTime) -> bool {
        let gap = gap.map(|g| (g.date.parse::<NaiveDate>().unwrap(), g.hour));
        move |t| !gap.is_some_and(|(date, hour)| t.date() == date && t.hour() == hour)
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct GapCase {
        name: String,
        gap: Gap,
        at: String,
        expect: String,
    }

    /// `first`: at or after `from`. `next`: after `from`. `latestDue`: in `(from, now]`.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct OccurrenceCase {
        name: String,
        rule: RuleSpec,
        from: String,
        time: String,
        now: Option<String>,
        gap: Option<Gap>,
        expect: Option<String>,
    }

    fn cases() -> Cases {
        serde_json::from_str(include_str!("../../tests/fixtures/recurrence-cases.json")).unwrap()
    }

    /// What a rule-building case expects: `rule` or `error`, never both.
    fn outcome(
        name: &str,
        rule: Option<RuleSpec>,
        error: Option<String>,
    ) -> Result<Option<Rule>, String> {
        match (rule, error) {
            (Some(rule), None) => Ok(rule.rule()),
            (None, Some(error)) => Err(error),
            _ => panic!("{name}: give either `rule` or `error`"),
        }
    }

    #[test]
    fn shared_table_has_cases_in_every_group() {
        let c = cases();
        let counts = [
            ("input", c.input.len()),
            ("columns", c.columns.len()),
            ("read", c.read.len()),
            ("storedWeekdays", c.stored_weekdays.len()),
            ("resolveGap", c.resolve_gap.len()),
            ("first", c.first.len()),
            ("next", c.next.len()),
            ("latestDue", c.latest_due.len()),
        ];
        let total: usize = counts.iter().map(|(_, n)| n).sum();
        println!("recurrence-cases.json: {total} cases {counts:?}");
        assert!(counts.iter().all(|(_, n)| *n > 0), "{counts:?}");
    }

    #[test]
    fn rule_input_matches_shared_cases() {
        for case in cases().input {
            let input = case.input;
            let got = Rule::from_input(&input.repeat, &input.weekdays, input.month_day)
                .map_err(|e| e.to_string());
            let want = outcome(&case.name, case.rule, case.error);
            assert_eq!(got, want, "{}", case.name);
        }
    }

    #[test]
    fn rule_columns_match_shared_cases() {
        for case in cases().columns {
            let (rule, columns) = (case.rule.rule(), case.columns);
            let r = rule.as_ref();
            assert_eq!(repeat_name(r), columns.repeat, "{}", case.name);
            assert_eq!(weekdays_column(r), columns.weekdays, "{}", case.name);
            assert_eq!(month_day_column(r), columns.month_day, "{}", case.name);
            let back =
                Rule::from_columns(&columns.repeat, &columns.weekdays, columns.month_day).unwrap();
            assert_eq!(back, rule, "{}", case.name);
        }
    }

    #[test]
    fn reading_columns_matches_shared_cases() {
        for case in cases().read {
            let c = case.columns;
            let got = Rule::from_columns(&c.repeat, &c.weekdays, c.month_day)
                .map_err(|e| e.to_string());
            let want = outcome(&case.name, case.rule, case.error);
            assert_eq!(got, want, "{}", case.name);
        }
    }

    #[test]
    fn stored_weekdays_match_shared_cases() {
        for case in cases().stored_weekdays {
            assert_eq!(
                parse_weekdays(&case.stored),
                case.weekdays,
                "{}",
                case.name
            );
        }
    }

    #[test]
    fn resolve_gap_matches_shared_cases() {
        for case in cases().resolve_gap {
            let got = resolve_gap(at(&case.at), exists_outside(Some(case.gap)));
            assert_eq!(got, at(&case.expect), "{}", case.name);
        }
    }

    #[test]
    fn first_occurrence_matches_shared_cases() {
        for case in cases().first {
            let rule = case.rule.rule().unwrap();
            let exists = exists_outside(case.gap);
            let got = first_occurrence(&rule, at(&case.from), tod(&case.time), exists);
            assert_eq!(got, case.expect.as_deref().map(at), "{}", case.name);
        }
    }

    #[test]
    fn next_occurrence_matches_shared_cases() {
        for case in cases().next {
            let rule = case.rule.rule().unwrap();
            let exists = exists_outside(case.gap);
            let got = next_occurrence(&rule, at(&case.from), tod(&case.time), exists);
            assert_eq!(got, case.expect.as_deref().map(at), "{}", case.name);
        }
    }

    #[test]
    fn latest_due_occurrence_matches_shared_cases() {
        for case in cases().latest_due {
            let rule = case.rule.rule().unwrap();
            let now = at(case.now.as_deref().expect("latestDue needs `now`"));
            let exists = exists_outside(case.gap);
            let got = latest_due_occurrence(&rule, at(&case.from), tod(&case.time), now, exists);
            assert_eq!(got, case.expect.as_deref().map(at), "{}", case.name);
        }
    }

    // ── Rust only ─────────────────────────────────────────────────────────────

    #[test]
    fn timestamps_parse_with_or_without_seconds_and_format_with_millis() {
        assert_eq!(
            format_timestamp(at("2026-11-09T09:00")),
            "2026-11-09T09:00:00.000"
        );
        assert_eq!(
            format_timestamp(at("2026-11-09T09:00:05.250")),
            "2026-11-09T09:00:05.250"
        );
        assert!(parse_timestamp("tomorrow").is_err());
        assert_eq!(
            format_time_of_day(anchor_of(at("2026-11-09T09:05:30"))),
            "09:05"
        );
    }

    #[test]
    fn local_exists_on_the_real_clock() {
        assert!(local_exists(at("2026-11-08T12:00")));
    }
}
