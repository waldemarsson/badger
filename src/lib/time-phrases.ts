// Pure date/time phrase helpers: the `remind …` / quick-add parser (English + Swedish),
// snooze targets and short labels. Tasks (quick add, ⌘K "New task") read due dates and
// repeats from it. No runtime `#lib/…` imports: node:test loads this file directly. Times
// are naive local wall-clock strings (`YYYY-MM-DDTHH:MM:SS.mmm`), matching the Rust side.

export type Repeat = 'none' | 'daily' | 'weekdays' | 'weekly' | 'monthly';

export interface ParsedReminder {
	text: string;
	remindAt: string;
	repeat: Repeat;
	/** ISO weekdays 1 = Mon … 7 = Sun; only set for `weekly`. */
	weekdays: number[];
	/** 1–31; only set for `monthly`. */
	monthDay: number | null;
	/** A time was typed (`at 9`, `14:00`, `in 20 min`); false when it defaulted (09:00, or now for `in 2 days`). */
	hasTime: boolean;
}

export interface ParseError {
	error: 'no_time' | 'no_text';
	text: string;
}

export type ParseResult = ParsedReminder | ParseError;

/** A recognised phrase as typed: `[start, end)` in UTF-16 code units. */
export type Span = [start: number, end: number];

export interface Analysis {
	parsed: ParseResult;
	/** One per date, time and repeat phrase, in typed order. */
	phrases: Span[];
}

export type SnoozeChoice = '20m' | '1h' | '3h' | 'tomorrow';

export const SNOOZE_CHOICES: { choice: SnoozeChoice; label: string }[] = [
	{ choice: '20m', label: '20 min' },
	{ choice: '1h', label: '1 hour' },
	{ choice: '3h', label: '3 hours' },
	{ choice: 'tomorrow', label: 'Tomorrow 09:00' }
];

// ---------------------------------------------------------------------------
// Timestamps

const pad = (n: number, width = 2) => String(n).padStart(width, '0');

/** `YYYY-MM-DDTHH:MM:SS.mmm` in local time. */
export function toLocalTimestamp(d: Date): string {
	return (
		`${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}` +
		`T${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}.${pad(d.getMilliseconds(), 3)}`
	);
}

/** Parses a local timestamp (`T` or space separator, seconds/fraction optional). Invalid input → Invalid Date. */
export function parseLocalTimestamp(s: string): Date {
	const m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?$/.exec(s.trim());
	if (!m) return new Date(NaN);
	const ms = m[7] ? Number(m[7].slice(0, 3).padEnd(3, '0')) : 0;
	return new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], m[6] ? +m[6] : 0, ms);
}

// ---------------------------------------------------------------------------
// Calendar helpers (local time)

interface Ymd {
	y: number;
	m: number; // 0-based
	d: number;
}

const ymdOf = (d: Date): Ymd => ({ y: d.getFullYear(), m: d.getMonth(), d: d.getDate() });
const addDays = (date: Ymd, days: number): Ymd => ymdOf(new Date(date.y, date.m, date.d + days));
const at = (date: Ymd, h: number, min: number) => new Date(date.y, date.m, date.d, h, min, 0, 0);
const isoWeekday = (date: Ymd) => ((new Date(date.y, date.m, date.d).getDay() + 6) % 7) + 1;
const daysInMonth = (y: number, m: number) => new Date(y, m + 1, 0).getDate();
const sameYmd = (a: Ymd, b: Ymd) => a.y === b.y && a.m === b.m && a.d === b.d;
const ymdKey = (date: Ymd) => date.y * 10000 + date.m * 100 + date.d;

/** Whole-minute copy of `now` (seconds and milliseconds dropped). */
const floorMinute = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate(), d.getHours(), d.getMinutes(), 0, 0);

// ---------------------------------------------------------------------------
// Lexicon

const FULL_DAYS: Record<string, number> = {
	monday: 1,
	tuesday: 2,
	wednesday: 3,
	thursday: 4,
	friday: 5,
	saturday: 6,
	sunday: 7,
	måndag: 1,
	tisdag: 2,
	onsdag: 3,
	torsdag: 4,
	fredag: 5,
	lördag: 6,
	söndag: 7
};

const ABBR_DAYS: Record<string, number> = {
	mon: 1,
	tue: 2,
	tues: 2,
	wed: 3,
	thu: 4,
	thur: 4,
	thurs: 4,
	fri: 5,
	sat: 6,
	sun: 7,
	mån: 1,
	tis: 2,
	ons: 3,
	tor: 4,
	tors: 4,
	fre: 5,
	lör: 6,
	sön: 7
};

const MONTH_WORDS = [
	['january', 'januari', 'jan'],
	['february', 'februari', 'feb'],
	['march', 'mars', 'mar'],
	['april', 'apr'],
	['may', 'maj'],
	['june', 'juni', 'jun'],
	['july', 'juli', 'jul'],
	['august', 'augusti', 'aug'],
	['september', 'sept', 'sep'],
	['october', 'oktober', 'oct', 'okt'],
	['november', 'nov'],
	['december', 'dec']
];
const MONTHS: Record<string, number> = Object.fromEntries(MONTH_WORDS.flatMap((names, m) => names.map((n) => [n, m])));

type Unit = 'min' | 'hour' | 'day' | 'week';

const UNITS: Record<string, Unit> = {
	m: 'min',
	min: 'min',
	mins: 'min',
	minute: 'min',
	minutes: 'min',
	minut: 'min',
	minuter: 'min',
	h: 'hour',
	hr: 'hour',
	hrs: 'hour',
	hour: 'hour',
	hours: 'hour',
	t: 'hour',
	tim: 'hour',
	timme: 'hour',
	timmar: 'hour',
	d: 'day',
	day: 'day',
	days: 'day',
	dag: 'day',
	dagar: 'day',
	week: 'week',
	weeks: 'week',
	vecka: 'week',
	veckor: 'week'
};

const ONE = new Set(['a', 'an', 'one', 'en', 'ett']);
const AT_WORDS = new Set(['at', 'kl', 'klockan', '@']);
const ON_WORDS = new Set(['on', 'på']);
const NEXT_WORDS = new Set(['next', 'nästa']);
const EVERY_WORDS = new Set(['every', 'varje']);
const ARTICLES = new Set(['the', 'den']);
const TOMORROW_WORDS = new Set(['tomorrow', 'imorgon', 'tmrw']);
/** Days whose Swedish ordinal ends in `a` (`1:a`, `22:a`). */
const A_DAYS = new Set([1, 2, 21, 22, 31]);
const AND_WORDS = new Set(['and', 'och', '&', '+']);

// ---------------------------------------------------------------------------
// Token matchers

interface Hm {
	h: number;
	m: number;
	/** A bare hour 1–12 (`at 3`, `mon 3`): no minutes, am/pm or leading zero, so it may mean AM or PM. */
	bare?: boolean;
}

function weekdayOf(w: string | undefined, allowAbbr: boolean): number | null {
	if (w === undefined) return null;
	if (Object.hasOwn(FULL_DAYS, w)) return FULL_DAYS[w];
	if (allowAbbr && Object.hasOwn(ABBR_DAYS, w)) return ABBR_DAYS[w];
	return null;
}

function hm(h: number, m: number, ampm?: string): Hm | null {
	if (m < 0 || m > 59) return null;
	if (ampm) {
		if (h < 1 || h > 12) return null;
		const pm = ampm.startsWith('p');
		return { h: (h % 12) + (pm ? 12 : 0), m };
	}
	return h >= 0 && h <= 23 ? { h, m } : null;
}

const AMPM = /^(am|pm|a\.m|p\.m)$/;

// ---------------------------------------------------------------------------
// Tokens and quotes

interface Token {
	raw: string;
	/** Lowercased, trailing punctuation removed. */
	w: string;
	/** Offset in the input. */
	at: number;
	/** The quote pair the token is inside, or -1. */
	pair: number;
}

/** Offsets of an opening and a closing quote. */
type Pair = [open: number, close: number];

const QUOTES = '"“”„';
const TRAILING = /[.,;:!?]+$/;

const token = (raw: string, at: number, pair: number): Token => ({ raw, w: raw.toLowerCase().replace(TRAILING, ''), at, pair });

/** A pair opens at the start or after a space or `(`, and closes before a space, punctuation or the end. */
function quotePairs(input: string): Pair[] {
	const pairs: Pair[] = [];
	for (let i = 0; i < input.length; i++) {
		if (!QUOTES.includes(input[i]) || (i > 0 && !/[\s(]/.test(input[i - 1]))) continue;
		for (let j = i + 1; j < input.length; j++) {
			if (QUOTES.includes(input[j]) && (j + 1 === input.length || /[\s\p{P}]/u.test(input[j + 1]))) {
				pairs.push([i, j]);
				i = j;
				break;
			}
		}
	}
	return pairs;
}

function tokenize(input: string, pairs: readonly Pair[]): Token[] {
	return Array.from(input.matchAll(/\S+/g), (m) =>
		token(
			m[0],
			m.index,
			pairs.findIndex(([open, close]) => m.index <= close && m.index + m[0].length > open)
		)
	);
}

/** The token without the pair's two quote characters. */
function unquote(t: Token, [open, close]: Pair): Token {
	const raw = [...t.raw.split('').entries()]
		.filter(([k]) => t.at + k !== open && t.at + k !== close)
		.map(([, c]) => c)
		.join('');
	return token(raw, t.at, -1);
}

// ---------------------------------------------------------------------------
// Parser

/**
 * Quoted tokens are words that no phrase may use. A `focus` parser asks one question: would a
 * phrase be read inside one pair? It only takes phrases that reach those tokens.
 */
class Parser {
	readonly toks: Token[];
	readonly used: boolean[];
	/** Indices that end a day/date/repeat phrase; a bare number right after one is an hour. */
	readonly anchors: Set<number>;
	/** `[first token, token count]` of each phrase taken. */
	readonly phrases: [number, number][] = [];
	/** Tokens of phrases found outside the focus: not words when finding first and last. */
	readonly ignored: readonly boolean[];
	readonly focus: ReadonlySet<number> | null;

	constructor(toks: Token[], focus: ReadonlySet<number> | null = null, outer: { used: readonly boolean[]; anchors: Iterable<number> } | null = null) {
		this.toks = toks;
		this.used = toks.map(() => false);
		this.focus = focus;
		this.ignored = outer?.used ?? [];
		this.anchors = new Set(outer?.anchors);
	}

	free(i: number): boolean {
		return i >= 0 && i < this.toks.length && !this.used[i] && this.toks[i].pair < 0;
	}

	w(i: number): string | undefined {
		return this.free(i) ? this.toks[i].w : undefined;
	}

	/** False when a focus parser has no use for the phrase. */
	take(start: number, len: number, anchor = false): boolean {
		if (this.focus && !Array.from({ length: len }, (_, k) => start + k).some((k) => this.focus?.has(k))) return false;
		for (let k = start; k < start + len; k++) this.used[k] = true;
		if (anchor) this.anchors.add(start + len - 1);
		this.phrases.push([start, len]);
		return true;
	}

	/** Indices of a leading `remind [me]` / `påminn [mig]` and `to` / `att`. */
	lead(): number[] {
		const rest = this.toks.map((_, i) => i).filter((i) => !this.used[i]);
		const word = (k: number) => (k < rest.length ? this.toks[rest[k]].w : undefined);
		let k = 0;
		if (word(0) === 'remind' || word(0) === 'påminn') k = word(1) === 'me' || word(1) === 'mig' ? 2 : 1;
		if (word(k) === 'to' || word(k) === 'att') k++;
		return rest.slice(0, k);
	}

	/** Tokens that don't count as words of the task: other phrases, `#tags` and the lead. */
	private skippable(): (i: number) => boolean {
		const lead = new Set(this.lead());
		return (i) => this.used[i] || this.ignored[i] || lead.has(i) || this.toks[i].raw.startsWith('#');
	}

	/** Nothing but skippable tokens and times before `i`. */
	isFirst(i: number): boolean {
		const skip = this.skippable();
		let k = 0;
		while (k < i) {
			const len = skip(k) ? 1 : (this.timePhraseAt(k, false)?.len ?? 0);
			if (!len) return false;
			k += len;
		}
		return k === i;
	}

	/** Nothing but skippable tokens and times from `i` on; a bare hour may come first. */
	isLast(i: number): boolean {
		const skip = this.skippable();
		let k = i;
		while (k < this.toks.length) {
			const len = skip(k) ? 1 : (this.timePhraseAt(k, false)?.len ?? (k === i && this.timeAt(k, true) ? 1 : 0));
			if (!len) return false;
			k += len;
		}
		return true;
	}

	/** Time at token `i` → `{h, m, len}`; bare hours only when `allowBare`. */
	timeAt(i: number, allowBare: boolean): (Hm & { len: number }) | null {
		const w = this.w(i);
		if (w === undefined) return null;
		const next = this.w(i + 1);
		const nextAmpm = next !== undefined && AMPM.test(next) ? next : undefined;
		let m = /^(\d{1,2})[:.](\d{2})(am|pm)?$/.exec(w);
		if (m) {
			const ampm = m[3] ?? nextAmpm;
			const t = hm(+m[1], +m[2], ampm);
			return t && { ...t, len: !m[3] && nextAmpm ? 2 : 1 };
		}
		m = /^(\d{1,2})(am|pm)$/.exec(w);
		if (m) {
			const t = hm(+m[1], 0, m[2]);
			return t && { ...t, len: 1 };
		}
		if (/^\d{1,2}$/.test(w)) {
			if (nextAmpm) {
				const t = hm(+w, 0, nextAmpm);
				return t && { ...t, len: 2 };
			}
			if (allowBare) {
				const t = hm(+w, 0);
				return t && { ...t, len: 1, bare: !w.startsWith('0') && t.h >= 1 && t.h <= 12 };
			}
		}
		return null;
	}

	/** Time phrase at `i`, including a leading `at` / `kl` / `klockan`. */
	timePhraseAt(i: number, allowBare: boolean): (Hm & { len: number }) | null {
		const w = this.w(i);
		if (w !== undefined && AT_WORDS.has(w)) {
			const t = this.timeAt(i + 1, true);
			return t && { ...t, len: t.len + 1 };
		}
		return this.timeAt(i, allowBare);
	}

	/** Day of month at `i`: `15th`, `15:e`, `1:a`, `1a` after `den`, or a plain `15` when `allowPlain`. */
	monthDayAt(i: number, allowPlain: boolean, den = false): number | null {
		const raw = this.free(i) ? this.toks[i].raw.toLowerCase().replace(/[.,;!?]+$/, '') : undefined;
		if (raw === undefined) return null;
		const m = /^(\d{1,2})(st|nd|rd|th|:e|e|:a|a)?$/.exec(raw);
		if (!m || (!m[2] && !allowPlain) || (m[2] === 'a' && !den)) return null;
		const day = +m[1];
		if ((m[2] === 'a' || m[2] === ':a') && !A_DAYS.has(day)) return null;
		return day >= 1 && day <= 31 ? day : null;
	}

	/** `[on] [the|den] 15th` → `{day, len}`. */
	onTheDayAt(i: number): { day: number; len: number } | null {
		let k = i;
		if (ON_WORDS.has(this.w(k) ?? '')) k++;
		const article = ARTICLES.has(this.w(k) ?? '');
		const den = this.w(k) === 'den';
		if (article) k++;
		const day = this.monthDayAt(k, article, den);
		return day === null ? null : { day, len: k + 1 - i };
	}

	/** `onTheDayAt` for a one-off: a plain number only after `den`; `plain` marks that form. */
	dayOfMonthAt(i: number): { day: number; len: number; plain: boolean } | null {
		const on = this.onTheDayAt(i);
		if (!on) return null;
		const k = i + on.len - 1;
		const plain = /^\d+$/.test(this.w(k) ?? '');
		if (plain && (this.w(k - 1) !== 'den' || AMPM.test(this.w(k + 1) ?? ''))) return null;
		return { ...on, plain };
	}

	/** `[on] [the|den] 27 [of] dec [2027]` or `dec 27 [2027]` at `i`; `m` is 0-based. */
	monthDateAt(i: number): { d: number; m: number; y: number | null; len: number } | null {
		let k = i;
		if (ON_WORDS.has(this.w(k) ?? '')) k++;
		const den = this.w(k) === 'den';
		if (ARTICLES.has(this.w(k) ?? '')) k++;
		// A number right after `at` / `kl` is an hour.
		let d = AT_WORDS.has(this.w(k - 1) ?? '') ? null : this.monthDayAt(k, true, den);
		let month: string;
		let end: number;
		if (d !== null) {
			end = this.w(k + 1) === 'of' ? k + 2 : k + 1;
			month = this.w(end) ?? '';
		} else {
			month = this.w(k) ?? '';
			end = k + 1;
			d = AMPM.test(this.w(end + 1) ?? '') ? null : this.monthDayAt(end, true);
		}
		if (d === null || !Object.hasOwn(MONTHS, month)) return null;
		const year = /^\d{4}$/.test(this.w(end + 1) ?? '') ? Number(this.w(end + 1)) : null;
		return { d, m: MONTHS[month], y: year, len: end + (year === null ? 1 : 2) - i };
	}

	/** Start of a weekday (`fredag`, `on fri`, `next friday`) directly before `i`, else `i`. */
	weekdayBefore(i: number): number {
		if (weekdayOf(this.w(i - 1), true) === null) return i;
		const prev = this.w(i - 2) ?? '';
		return ON_WORDS.has(prev) || NEXT_WORDS.has(prev) ? i - 2 : i - 1;
	}

	/** Weekday list `mon and thu, fri` starting at `i` (abbreviations allowed). */
	weekdayListAt(i: number): { days: number[]; len: number } | null {
		const days: number[] = [];
		let k = i;
		let end = i;
		for (;;) {
			const wd = weekdayOf(this.w(k), true);
			if (wd === null) break;
			days.push(wd);
			end = k + 1;
			k = end;
			if (AND_WORDS.has(this.w(k) ?? '') && weekdayOf(this.w(k + 1), true) !== null) k++;
		}
		return days.length ? { days, len: end - i } : null;
	}
}

interface RepeatSpec {
	repeat: Exclude<Repeat, 'none'>;
	weekdays: number[];
	/** Monthly day; `null` = today's day of month. */
	monthDay: number | null;
}

function matchRepeat(p: Parser): RepeatSpec | null {
	for (let i = 0; i < p.toks.length; i++) {
		const w = p.w(i);
		if (w === undefined) continue;

		if ((w === 'daily' || w === 'dagligen') && p.take(i, 1, true)) {
			return { repeat: 'daily', weekdays: [], monthDay: null };
		}

		if (EVERY_WORDS.has(w)) {
			const n = p.w(i + 1);
			if ((n === 'day' || n === 'dag') && p.take(i, 2, true)) {
				return { repeat: 'daily', weekdays: [], monthDay: null };
			}
			if ((n === 'weekday' || n === 'vardag') && p.take(i, 2, true)) {
				return { repeat: 'weekdays', weekdays: [], monthDay: null };
			}
			if (n === 'month' || n === 'månad') {
				const on = p.onTheDayAt(i + 2);
				if (p.take(i, 2 + (on?.len ?? 0), true)) return { repeat: 'monthly', weekdays: [], monthDay: on?.day ?? null };
			}
			if (n === 'week' || n === 'vecka') {
				const hasOn = ON_WORDS.has(p.w(i + 2) ?? '');
				const list = hasOn ? p.weekdayListAt(i + 3) : null;
				if (p.take(i, 2 + (list ? list.len + 1 : 0), true)) return { repeat: 'weekly', weekdays: list ? list.days : [], monthDay: null };
			}
			const day = p.monthDayAt(i + 1, false);
			if (day !== null && p.take(i, 2, true)) {
				return { repeat: 'monthly', weekdays: [], monthDay: day };
			}
			const list = p.weekdayListAt(i + 1);
			if (list && p.take(i, 1 + list.len, true)) {
				return { repeat: 'weekly', weekdays: list.days, monthDay: null };
			}
		}

		// `den 15 varje månad`, `the 15th of every month`, `on the 15th every month`
		const on = p.onTheDayAt(i);
		if (on) {
			let k = i + on.len;
			if (p.w(k) === 'of') k++;
			if (EVERY_WORDS.has(p.w(k) ?? '') && (p.w(k + 1) === 'month' || p.w(k + 1) === 'månad') && p.take(i, k + 2 - i, true)) {
				return { repeat: 'monthly', weekdays: [], monthDay: on.day };
			}
		}
	}
	return null;
}

type Relative = { unit: Unit; n: number };

const isDays = (unit: Unit) => unit === 'day' || unit === 'week';

function matchRelative(p: Parser): Relative | null {
	for (let i = 0; i < p.toks.length; i++) {
		const w = p.w(i);
		if (w !== 'in' && w !== 'om') continue;
		const a = p.w(i + 1);
		if (a === undefined) continue;
		const joined = /^(\d+)([a-zåäö]+)$/.exec(a);
		if (joined && joined[2] in UNITS && +joined[1] > 0 && p.take(i, 2, isDays(UNITS[joined[2]]))) {
			return { unit: UNITS[joined[2]], n: +joined[1] };
		}
		const n = /^\d+$/.test(a) ? +a : ONE.has(a) ? 1 : 0;
		const unit = UNITS[p.w(i + 2) ?? ''];
		if (n > 0 && unit && p.take(i, 3, isDays(unit))) {
			return { unit, n };
		}
	}
	return null;
}

/** The next such day and month from today, today included; null when no year has it (31 Nov). */
function nextDate(today: Ymd, m: number, d: number): Ymd | null {
	// Nine years cover the longest gap between two 29 Februaries.
	for (let y = today.y; y <= today.y + 8; y++) {
		if (d <= daysInMonth(y, m) && ymdKey({ y, m, d }) >= ymdKey(today)) return { y, m, d };
	}
	return null;
}

/** A calendar date; without a year it is the next such one. `m` is 0-based. */
function dateOf(today: Ymd, y: number | null, m: number, d: number): Ymd | null {
	if (m < 0 || m > 11 || d < 1) return null;
	if (y === null) return nextDate(today, m, d);
	return d <= daysInMonth(y, m) ? { y, m, d } : null;
}

/** `2026-11-20`, `20/11[/2027]` or a month name, with any weekday directly before it. */
function matchDate(p: Parser, now: Date): Ymd | null {
	const today = ymdOf(now);
	for (let i = 0; i < p.toks.length; i++) {
		let k = i;
		if (ON_WORDS.has(p.w(k) ?? '')) k++;
		if (ARTICLES.has(p.w(k) ?? '')) k++;
		const w = p.w(k) ?? '';
		const iso = /^(\d{4})-(\d{2})-(\d{2})$/.exec(w);
		const slash = /^(\d{1,2})\/(\d{1,2})(?:\/(\d{4}|\d{2}))?$/.exec(w);
		let date: Ymd | null = null;
		let end = k + 1;
		if (iso) date = dateOf(today, +iso[1], +iso[2] - 1, +iso[3]);
		else if (slash) {
			const y = slash[3] ? (slash[3].length === 2 ? 2000 : 0) + +slash[3] : null;
			date = dateOf(today, y, +slash[2] - 1, +slash[1]);
		} else {
			const named = p.monthDateAt(i);
			if (named) {
				date = dateOf(today, named.y, named.m, named.d);
				end = i + named.len;
			}
		}
		if (!date) continue;
		const start = p.weekdayBefore(i);
		if (p.take(start, end - start, true)) return date;
	}
	return null;
}

/**
 * A day of month (`27e`, `on the 27th`, `den 27`). It counts as the first or last words of the
 * task or right before a time; a plain `den 27` counts anywhere.
 */
function matchDayOfMonth(p: Parser, needsWeekday: boolean): number | null {
	for (let i = 0; i < p.toks.length; i++) {
		const found = p.dayOfMonthAt(i);
		if (!found) continue;
		const start = p.weekdayBefore(i);
		if (needsWeekday && start === i) continue;
		const end = i + found.len;
		if (!found.plain && !p.isFirst(start) && !p.isLast(end) && !p.timePhraseAt(end, false)) continue;
		if (p.take(start, end - start, true)) return found.day;
	}
	return null;
}

type DayWord = { kind: 'date'; date: Ymd } | { kind: 'weekday'; wd: number; next: boolean };

/** `next week` / `nästa vecka` at `i`, with a weekday on either side of it. */
function nextWeekAt(p: Parser, i: number): { wd: number | null; len: number } | null {
	const week = (k: number) => (p.w(k) === 'next' && p.w(k + 1) === 'week') || (p.w(k) === 'nästa' && p.w(k + 1) === 'vecka');
	const skipOn = (k: number) => (ON_WORDS.has(p.w(k) ?? '') ? k + 1 : k);
	if (week(i)) {
		const k = skipOn(i + 2);
		const wd = weekdayOf(p.w(k), true);
		return { wd, len: wd === null ? 2 : k + 1 - i };
	}
	let k = skipOn(i);
	if (NEXT_WORDS.has(p.w(k) ?? '')) k++;
	const wd = weekdayOf(p.w(k), true);
	if (wd === null) return null;
	const after = skipOn(k + 1);
	return week(after) ? { wd, len: after + 2 - i } : null;
}

function matchDayWord(p: Parser, now: Date): DayWord | null {
	const today = ymdOf(now);
	const day = (start: number, len: number, date: Ymd): DayWord | null => (p.take(start, len, true) ? { kind: 'date', date } : null);
	const weekday = (start: number, len: number, wd: number, next: boolean): DayWord | null =>
		p.take(start, len, true) ? { kind: 'weekday', wd, next } : null;
	for (let i = 0; i < p.toks.length; i++) {
		const w = p.w(i);
		if (w === undefined) continue;
		const n = p.w(i + 1);
		let found: DayWord | null = null;

		const nextWeek = nextWeekAt(p, i);
		// `day after tomorrow`, `the day after tomorrow`
		const k = w === 'the' ? i + 1 : i;
		if (nextWeek) {
			const monday = addDays(today, 8 - isoWeekday(today));
			found = day(i, nextWeek.len, addDays(monday, (nextWeek.wd ?? 1) - 1));
		} else if (p.w(k) === 'day' && p.w(k + 1) === 'after' && TOMORROW_WORDS.has(p.w(k + 2) ?? '')) {
			found = day(i, k + 3 - i, addDays(today, 2));
		} else if (w === 'övermorgon') found = day(i, 1, addDays(today, 2));
		else if (w === 'i' && n === 'övermorgon') found = day(i, 2, addDays(today, 2));
		else if (w === 'today' || w === 'idag') found = day(i, 1, today);
		else if (TOMORROW_WORDS.has(w)) found = day(i, 1, addDays(today, 1));
		else if (w === 'i' && (n === 'dag' || n === 'morgon')) found = day(i, 2, n === 'dag' ? today : addDays(today, 1));
		else {
			const after = NEXT_WORDS.has(w) || ON_WORDS.has(w) ? weekdayOf(n, true) : null;
			const full = weekdayOf(w, false);
			// Abbreviations stand alone only directly before a time (`fri 16:00`, `ons kl 9`).
			const abbr = weekdayOf(w, true);
			if (after !== null) found = weekday(i, 2, after, NEXT_WORDS.has(w));
			else if (full !== null) found = weekday(i, 1, full, false);
			else if (abbr !== null && p.timePhraseAt(i + 1, true)) found = weekday(i, 1, abbr, false);
		}
		if (found) return found;
	}
	return null;
}

/** A short weekday without a time counts only as the last word (`handla fre`). */
function matchLastWeekday(p: Parser): { wd: number; next: boolean } | null {
	for (let i = 0; i < p.toks.length; i++) {
		const wd = weekdayOf(p.w(i), true);
		if (wd !== null && p.isLast(i + 1) && p.take(i, 1, true)) return { wd, next: false };
	}
	return null;
}

function matchTime(p: Parser): Hm | null {
	for (let i = 0; i < p.toks.length; i++) {
		const t = p.timePhraseAt(i, p.anchors.has(i - 1));
		if (t && p.take(i, t.len)) return t;
	}
	return null;
}

interface Found {
	repeat: RepeatSpec | null;
	relative: Relative | null;
	/** A date that needs no time to resolve. */
	date: Ymd | null;
	weekday: { wd: number; next: boolean } | null;
	monthDay: number | null;
	/** `today` / `idag` names a day but keeps the next-occurrence rule for bare hours. */
	todayWord: boolean;
	time: Hm | null;
}

/** Takes every phrase of the input: repeat, then one date, then one time. */
function recognise(p: Parser, now: Date): Found {
	const today = ymdOf(now);
	const found: Found = { repeat: matchRepeat(p), relative: matchRelative(p), date: null, weekday: null, monthDay: null, todayWord: false, time: null };
	const { relative } = found;
	// `in 20 min` is complete on its own; nothing else is parsed as a date or time.
	if (relative && !isDays(relative.unit)) return found;

	if (relative) found.date = addDays(today, relative.unit === 'week' ? relative.n * 7 : relative.n);
	else found.date = matchDate(p, now);
	// Clearer dates win over a bare day of month or a lone short weekday.
	if (!found.date) found.monthDay = matchDayOfMonth(p, true);
	if (!found.date && found.monthDay === null) {
		const dw = matchDayWord(p, now);
		if (dw?.kind === 'date') {
			found.date = dw.date;
			found.todayWord = ymdKey(dw.date) === ymdKey(today);
		} else if (dw) found.weekday = dw;
		else {
			found.monthDay = matchDayOfMonth(p, false);
			if (found.monthDay === null) found.weekday = matchLastWeekday(p);
		}
	}
	found.time = matchTime(p);
	return found;
}

/** The next such day of month, today included unless a typed time has passed. */
function nextMonthDay(day: number, time: Hm | null, now: Date): Ymd {
	const today = ymdOf(now);
	for (let k = 0; ; k++) {
		const { y, m } = ymdOf(new Date(today.y, today.m + k, 1));
		const date = { y, m, d: day };
		if (day > daysInMonth(y, m) || ymdKey(date) < ymdKey(today)) continue;
		if (time && sameYmd(date, today) && at(today, time.h, time.m) <= now) continue;
		return date;
	}
}

type BareRule = 'asTyped' | 'dayPm' | 'next';

/**
 * Hour for a bare `1`–`12`. A bare `12` is always noon. After a repeat phrase (`every weekday
 * at 7`, `varje dag kl 3`) it is taken as typed. With a day (`mon 3`, `tomorrow 3`, a date,
 * `in 2 days`) 1–7 mean PM and 8–11 stay as typed. Without one (an explicit `today` counts as
 * none) it is the next occurrence of that hour (`at 3` at 14:30 → 15:00, `at 9` at 14:30 →
 * 21:00, `at 9` at 08:00 → 09:00).
 */
function bareHour(h: number, rule: BareRule, now: Date): number {
	if (h === 12 || rule === 'asTyped') return h;
	if (rule === 'dayPm') return h <= 7 ? h + 12 : h;
	const today = ymdOf(now);
	const candidates = [h % 12, (h % 12) + 12];
	return candidates.find((c) => at(today, c, 0) > now) ?? candidates[0];
}

/** The unused words, without the lead and the quote pairs that kept something from being read. */
function extractText(p: Parser, removed: readonly Pair[]): string {
	const lead = new Set(p.lead());
	return p.toks
		.filter((_, i) => !p.used[i] && !lead.has(i))
		.map((t) => removed.reduce(unquote, t).raw)
		.filter(Boolean)
		.join(' ')
		.replace(/^[\s,;:–-]+|[\s,;:–-]+$/g, '');
}

/** Whether the pair's words would be read as a date, time or repeat if nothing else were. */
function protects(p: Parser, pairs: readonly Pair[], n: number, now: Date): boolean {
	const toks: Token[] = [];
	const focus = new Set<number>();
	const ignored: boolean[] = [];
	const anchors: number[] = [];
	p.toks.forEach((t, i) => {
		const open = t.pair === n ? unquote(t, pairs[n]) : t;
		if (!open.raw) return;
		if (t.pair === n) focus.add(toks.length);
		if (p.anchors.has(i)) anchors.push(toks.length);
		ignored.push(p.used[i]);
		toks.push(open);
	});
	const inner = new Parser(toks, focus, { used: ignored, anchors });
	recognise(inner, now);
	return inner.phrases.length > 0;
}

function matchesRule(date: Ymd, spec: RepeatSpec): boolean {
	switch (spec.repeat) {
		case 'daily':
			return true;
		case 'weekdays':
			return isoWeekday(date) <= 5;
		case 'weekly':
			return spec.weekdays.includes(isoWeekday(date));
		case 'monthly':
			return date.d === Math.min(spec.monthDay ?? 1, daysInMonth(date.y, date.m));
	}
}

/**
 * Parses `remind …` input into a reminder and says where each recognised phrase is. Phrases
 * are removed from the text; a leading `remind [me]` / `påminn [mig]` and `to` / `att` are
 * dropped too. Words in double quotes are never read; the quotes go when they kept something
 * from being read.
 */
export function analyzeReminder(input: string, now: Date): Analysis {
	const pairs = quotePairs(input);
	const p = new Parser(tokenize(input, pairs));
	const found = recognise(p, now);
	const removed = pairs.filter((_, n) => protects(p, pairs, n, now));
	const phrases = p.phrases
		.map(([start, len]): Span => {
			const last = p.toks[start + len - 1];
			return [p.toks[start].at, last.at + last.raw.replace(TRAILING, '').length];
		})
		.sort((a, b) => a[0] - b[0]);
	return { parsed: resolveDue(found, extractText(p, removed), now), phrases };
}

export function parseReminder(input: string, now: Date): ParseResult {
	return analyzeReminder(input, now).parsed;
}

function resolveDue({ repeat, relative, todayWord, monthDay, weekday, ...found }: Found, text: string, now: Date): ParseResult {
	const today = ymdOf(now);
	let { date, time } = found;
	let hasTime: boolean;

	if (relative && !isDays(relative.unit)) {
		const minutes = relative.unit === 'min' ? relative.n : relative.n * 60;
		const target = floorMinute(new Date(now.getTime() + minutes * 60_000));
		date = ymdOf(target);
		time = { h: target.getHours(), m: target.getMinutes() };
		hasTime = true;
	} else {
		if (time?.bare) {
			const rule: BareRule = repeat ? 'asTyped' : relative || (date && !todayWord) || weekday || monthDay !== null ? 'dayPm' : 'next';
			time = { h: bareHour(time.h, rule, now), m: time.m };
		}
		hasTime = time !== null;
		if (monthDay !== null) date = nextMonthDay(monthDay, time, now);
		// `in N days` keeps the current time of day.
		if (!time && relative?.unit === 'day') time = { h: now.getHours(), m: now.getMinutes() };
	}

	if (!repeat && !date && !weekday && !time) return { error: 'no_time', text };
	if (!text) return { error: 'no_text', text };

	const tod: Hm = time ?? { h: 9, m: 0 };

	if (weekday) {
		let days = (weekday.wd - isoWeekday(today) + 7) % 7;
		if (days === 0 && (weekday.next || at(today, tod.h, tod.m) <= now)) days = 7;
		date = addDays(today, days);
	}

	if (repeat) {
		const spec: RepeatSpec = {
			...repeat,
			weekdays: repeat.repeat === 'weekly' && !repeat.weekdays.length ? [isoWeekday(date ?? today)] : repeat.weekdays,
			monthDay: repeat.repeat === 'monthly' ? (repeat.monthDay ?? (date ?? today).d) : null
		};
		// First occurrence: the first matching day on/after the start whose time is still ahead.
		let day = date ?? today;
		for (let k = 0; k < 800 && !(matchesRule(day, spec) && at(day, tod.h, tod.m) > now); k++) day = addDays(day, 1);
		return {
			text,
			remindAt: toLocalTimestamp(at(day, tod.h, tod.m)),
			repeat: spec.repeat,
			weekdays: spec.repeat === 'weekly' ? [...new Set(spec.weekdays)].sort((a, b) => a - b) : [],
			monthDay: spec.monthDay,
			hasTime
		};
	}

	// A time without a date: today, or tomorrow once it has passed.
	if (!date) date = at(today, tod.h, tod.m) > now ? today : addDays(today, 1);

	return { text, remindAt: toLocalTimestamp(at(date, tod.h, tod.m)), repeat: 'none', weekdays: [], monthDay: null, hasTime };
}

// ---------------------------------------------------------------------------
// Snooze

/** Local timestamp a snooze choice moves the reminder to. */
export function snoozeUntil(choice: SnoozeChoice, now: Date): string {
	if (choice === 'tomorrow') return toLocalTimestamp(at(addDays(ymdOf(now), 1), 9, 0));
	const minutes = choice === '20m' ? 20 : choice === '1h' ? 60 : 180;
	return toLocalTimestamp(floorMinute(new Date(now.getTime() + minutes * 60_000)));
}

// ---------------------------------------------------------------------------
// Labels

const DAY_NAMES = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const MONTH_NAMES = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/**
 * Short label relative to `now`: `14:52`, `Tomorrow 09:00`, `Yesterday 09:00`,
 * `Fri 16:00` (within the coming week), `20 Nov 09:00`, `20 Nov 2027 09:00`.
 */
export function formatRemindAt(remindAt: string, now: Date): string {
	const d = parseLocalTimestamp(remindAt);
	if (Number.isNaN(d.getTime())) return remindAt;
	const time = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
	const day = ymdOf(d);
	const today = ymdOf(now);
	if (sameYmd(day, today)) return time;
	if (sameYmd(day, addDays(today, 1))) return `Tomorrow ${time}`;
	if (sameYmd(day, addDays(today, -1))) return `Yesterday ${time}`;
	const ahead = Math.round((at(day, 12, 0).getTime() - at(today, 12, 0).getTime()) / 86_400_000);
	if (ahead > 1 && ahead < 7) return `${DAY_NAMES[isoWeekday(day) - 1]} ${time}`;
	const year = day.y === today.y ? '' : ` ${day.y}`;
	return `${day.d} ${MONTH_NAMES[day.m]}${year} ${time}`;
}

/** `1st`, `2nd`, `3rd`, `11th`, `21st` … */
export function ordinal(n: number): string {
	const teen = n % 100 >= 11 && n % 100 <= 13;
	const suffix = teen ? 'th' : ({ 1: 'st', 2: 'nd', 3: 'rd' } as Record<number, string>)[n % 10] ?? 'th';
	return `${n}${suffix}`;
}

/** `daily`, `weekdays`, `Mon, Thu`, `monthly on the 15th`; `''` for one-offs. Accepts rows and parse results. */
export function formatRepeat(r: {
	repeat: Repeat;
	weekdays: readonly number[];
	month_day?: number | null;
	monthDay?: number | null;
}): string {
	switch (r.repeat) {
		case 'none':
			return '';
		case 'daily':
			return 'daily';
		case 'weekdays':
			return 'weekdays';
		case 'weekly':
			return [...new Set(r.weekdays)]
				.filter((d) => d >= 1 && d <= 7)
				.sort((a, b) => a - b)
				.map((d) => DAY_NAMES[d - 1])
				.join(', ');
		case 'monthly': {
			const day = r.month_day ?? r.monthDay;
			return day ? `monthly on the ${ordinal(day)}` : 'monthly';
		}
	}
}

// ---------------------------------------------------------------------------
// UI helpers

/** True when the local timestamp is not after `now`. */
export function isPast(remindAt: string, now: Date): boolean {
	const d = parseLocalTimestamp(remindAt);
	return !Number.isNaN(d.getTime()) && d <= now;
}
