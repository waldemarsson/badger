import assert from 'node:assert/strict';
import test from 'node:test';

const {
	ymd,
	addDays,
	weekStart,
	formatDay,
	formatWhen,
	chipWhen,
	completedLabel,
	dueAnchor,
	isPastDue,
	hasActiveSnooze,
	needsAttention,
	overdueCount,
	canRescheduleReminder,
	rescheduleTarget,
	reschedulePresets,
	taskGroup,
	groupTasks,
	SCOPES,
	inScope,
	scopeTasks,
	scopeCounts,
	scopePhrase,
	scheduleDate,
	schedulePresets,
	scheduleInput,
	taskLink,
	completedTasks,
	moreDone,
	todayTasks,
	offsetLabel,
	reminderLabel,
	repeatLabel,
	taskChips,
	relativeFireAt,
	reminderStatus,
	reminderPresets,
	customReminderStart,
	taskInput,
	dueEdit,
	matchIssue,
	planQuickAdd,
	quickAddHighlights,
	planInput,
	planChips,
	planError,
	completionMessage,
	undoEntry,
	undoActive,
	nextFocusId,
	toastStack,
	TASKS_CHANGED_EVENT,
	REMINDERS_CHANGED_EVENT,
	TASKS_OPEN_EVENT,
	UNDO_MS
} = await import('../src/lib/tasks.ts');
const { analyzeReminder, parseReminder } = await import('../src/lib/time-phrases.ts');

// Wednesday 2026-11-25 11:20 local time (the mockup's "now").
const NOW = new Date(2026, 10, 25, 11, 20, 0);

let nextId = 1;
const task = (over = {}) => ({
	id: nextId++,
	title: 'Task',
	notes: null,
	done: false,
	completed_at: null,
	due_date: null,
	due_time: null,
	repeat: 'none',
	weekdays: [],
	month_day: null,
	issue_id: null,
	issue_title: null,
	project_id: null,
	project_name: null,
	customer_id: null,
	customer_name: null,
	note_id: null,
	note_title: null,
	created_at: '2026-11-20T10:00:00.000',
	updated_at: '2026-11-20T10:00:00.000',
	reminders: [],
	...over
});
const rem = (over = {}) => ({
	id: nextId++,
	task_id: 0,
	offset_minutes: null,
	at: null,
	state: 'pending',
	snoozed_until: null,
	fire_at: null,
	created_at: '2026-11-20T10:00:00.000',
	...over
});

test('event names match Rust', () => {
	assert.equal(TASKS_CHANGED_EVENT, 'tasks-changed');
	assert.equal(REMINDERS_CHANGED_EVENT, 'reminders-changed');
	assert.equal(TASKS_OPEN_EVENT, 'tasks-open');
});

test('date helpers', () => {
	assert.equal(ymd(NOW), '2026-11-25');
	assert.equal(addDays('2026-11-30', 1), '2026-12-01');
	assert.equal(addDays('2026-03-01', -1), '2026-02-28');
	assert.equal(weekStart('2026-11-25'), '2026-11-23');
	assert.equal(weekStart('2026-11-29'), '2026-11-23', 'Sunday belongs to the week before');
	assert.equal(weekStart('2026-11-23'), '2026-11-23');
	assert.equal(formatDay('2026-11-27', NOW), 'Fri 27 Nov');
	assert.equal(formatDay('2027-01-04', NOW), 'Mon 4 Jan 2027');
	assert.equal(formatWhen('2026-11-25T09:00:00.000', NOW), 'Today 09:00');
	assert.equal(formatWhen('2026-11-26T09:00', NOW), 'Tomorrow 09:00');
	assert.equal(formatWhen('2026-11-24T18:00', NOW), 'Yesterday 18:00');
	assert.equal(formatWhen('2026-11-27T10:00', NOW), 'Fri 27 Nov 10:00');
	assert.equal(chipWhen('2026-11-25T15:30:00.000', NOW), '15:30');
	assert.equal(chipWhen('2026-11-26T09:00', NOW), 'Thu 26 Nov 09:00');
	assert.equal(completedLabel({ completed_at: '2026-11-25T08:00:00.000' }, NOW), 'Completed today');
	assert.equal(completedLabel({ completed_at: '2026-11-24T08:00:00.000' }, NOW), 'Completed yesterday');
	assert.equal(completedLabel({ completed_at: '2026-11-23T08:00:00.000' }, NOW), 'Completed Mon 23 Nov');
});

test('overdue (D10): past due date, today with a time that has come, or a sent reminder', () => {
	assert.equal(dueAnchor(task({ due_date: '2026-11-25' })), '2026-11-25T09:00');
	assert.equal(dueAnchor(task({ due_date: '2026-11-25', due_time: '14:00' })), '2026-11-25T14:00');
	assert.equal(dueAnchor(task()), null);

	const yesterday = task({ due_date: '2026-11-24' });
	const todayUntimed = task({ due_date: '2026-11-25' });
	const todayPast = task({ due_date: '2026-11-25', due_time: '11:20' });
	const todayLater = task({ due_date: '2026-11-25', due_time: '14:00' });
	const sent = task({ reminders: [rem({ state: 'sent', at: '2026-11-25T08:00:00.000', fire_at: '2026-11-25T08:00:00.000' })] });
	const dismissed = task({ reminders: [rem({ state: 'dismissed', fire_at: '2026-11-25T08:00:00.000' })] });
	const doneLate = task({ done: true, due_date: '2026-11-20', reminders: [rem({ state: 'sent' })] });

	assert.equal(isPastDue(yesterday, NOW), true);
	assert.equal(isPastDue(todayUntimed, NOW), false, 'a date alone is due all day');
	assert.equal(isPastDue(todayPast, NOW), true, 'time ≤ now');
	assert.equal(isPastDue(todayLater, NOW), false);
	assert.equal(needsAttention(sent, NOW), true);
	assert.equal(needsAttention(dismissed, NOW), false, 'dismissed stops counting');
	assert.equal(needsAttention(doneLate, NOW), false);
	assert.equal(overdueCount([yesterday, todayUntimed, todayPast, todayLater, sent, dismissed, doneLate], NOW), 3);
	assert.equal(overdueCount([], NOW), 0);
});

test('groups: overdue, today, tomorrow, this week, later, no date; ordered by due date, time (untimed last), created', () => {
	const a = task({ title: 'a', due_date: '2026-11-25' });
	const b = task({ title: 'b', due_date: '2026-11-25', due_time: '14:00' });
	const c = task({ title: 'c', due_date: '2026-11-25', due_time: '09:00' });
	const d = task({ title: 'd', due_date: '2026-11-23' });
	const e = task({ title: 'e', due_date: '2026-11-27', due_time: '10:00' });
	const f = task({ title: 'f', due_date: '2026-11-27' });
	const g = task({ title: 'g', created_at: '2026-11-21T00:00:00.000' });
	const h = task({ title: 'h', created_at: '2026-11-19T00:00:00.000' });
	const i = task({ title: 'i', due_date: '2026-11-26' });
	const j = task({ title: 'j', due_date: '2026-11-29' });
	const k = task({ title: 'k', due_date: '2026-11-30' });
	const done = task({ title: 'done', done: true, completed_at: '2026-11-25T08:00:00.000' });
	const groups = groupTasks([a, b, c, d, e, f, g, h, i, j, k, done], NOW);
	assert.deepEqual(
		groups.map((x) => [x.key, x.label, x.items.map((t) => t.title).join('')]),
		[
			['overdue', 'Overdue', 'd'],
			['today', 'Today', 'cba'],
			['tomorrow', 'Tomorrow', 'i'],
			['week', 'This week', 'efj'],
			['later', 'Later', 'k'],
			['none', 'No date', 'hg']
		]
	);
	assert.deepEqual(groupTasks([done], NOW), [], 'empty groups are left out');
	assert.equal(taskGroup(done, NOW), 'done');
});

test('groups on a Saturday and a Sunday: tomorrow wins over this week, next week is later', () => {
	const sat = new Date(2026, 10, 28, 10, 0);
	const sun = new Date(2026, 10, 29, 10, 0);
	const at = (due_date) => task({ due_date });
	assert.equal(taskGroup(at('2026-11-28'), sat), 'today');
	assert.equal(taskGroup(at('2026-11-29'), sat), 'tomorrow', 'Sunday is tomorrow on Saturday');
	assert.equal(taskGroup(at('2026-11-30'), sat), 'later', 'Monday starts the next week');
	assert.equal(taskGroup(at('2026-11-29'), sun), 'today');
	assert.equal(taskGroup(at('2026-11-30'), sun), 'tomorrow', 'Monday (next week) is tomorrow on Sunday');
	assert.equal(taskGroup(at('2026-12-01'), sun), 'later');
	assert.equal(taskGroup(at('2026-11-27'), sun), 'overdue');
	assert.deepEqual(
		groupTasks([at('2026-11-30'), at('2026-12-01'), at('2026-11-29')], sun).map((g) => g.key),
		['today', 'tomorrow', 'later'],
		'This week is empty on a Sunday'
	);
	// Monday: the whole week through Sunday.
	const mon = new Date(2026, 10, 23, 10, 0);
	assert.equal(taskGroup(at('2026-11-24'), mon), 'tomorrow');
	assert.equal(taskGroup(at('2026-11-25'), mon), 'week');
	assert.equal(taskGroup(at('2026-11-29'), mon), 'week');
	assert.equal(taskGroup(at('2026-11-30'), mon), 'later');
});

test('scopes: cumulative sets, open only except All, counts match', () => {
	const over = task({ title: 'over', due_date: '2026-11-23' });
	const today = task({ title: 'today', due_date: '2026-11-25', due_time: '14:00' });
	const tomorrow = task({ title: 'tomorrow', due_date: '2026-11-26' });
	const week = task({ title: 'week', due_date: '2026-11-29' });
	const later = task({ title: 'later', due_date: '2026-11-30' });
	const none = task({ title: 'none' });
	const done = task({ title: 'done', done: true, due_date: '2026-11-25', completed_at: '2026-11-25T08:00:00.000' });
	const list = [over, today, tomorrow, week, later, none, done];
	const titles = (scope, now = NOW) => scopeTasks(list, scope, now).map((t) => t.title);
	assert.deepEqual(SCOPES.map((s) => s.key), ['all', 'today', 'tomorrow', 'week']);
	assert.deepEqual(titles('all'), ['over', 'today', 'tomorrow', 'week', 'later', 'none', 'done'], 'All keeps done (Completed)');
	assert.deepEqual(titles('today'), ['over', 'today']);
	assert.deepEqual(titles('tomorrow'), ['tomorrow']);
	assert.deepEqual(titles('week'), ['over', 'today', 'tomorrow', 'week']);
	assert.equal(inScope(done, 'today', NOW), false);
	assert.equal(inScope(done, 'all', NOW), true);
	assert.deepEqual(scopeCounts(list, NOW), { all: 6, today: 2, tomorrow: 1, week: 4, attention: 1 });
	// Sunday: tomorrow (Monday) is next week, so Week stops at today.
	const sun = new Date(2026, 10, 29, 10, 0);
	assert.deepEqual(titles('week', sun), ['over', 'today', 'tomorrow', 'week']);
	assert.deepEqual(titles('tomorrow', sun), ['later']);
	assert.deepEqual(scopeCounts(list, sun), { all: 6, today: 4, tomorrow: 1, week: 4, attention: 3 });
	// Saturday: tomorrow (Sunday) is still this week.
	const sat = new Date(2026, 10, 28, 10, 0);
	assert.deepEqual(titles('week', sat), ['over', 'today', 'tomorrow', 'week']);
	assert.deepEqual(titles('tomorrow', sat), ['week']);
});

test('scope empty-state phrases land in their scope on every weekday, morning and night', () => {
	for (let day = 23; day <= 29; day++) {
		for (const hour of [9, 22]) {
			const now = new Date(2026, 10, day, hour, 0);
			for (const scope of ['today', 'tomorrow', 'week']) {
				const phrase = scopePhrase(scope, now);
				const plan = planQuickAdd(`Call ${phrase}`, now, [], parseReminder);
				assert.ok(plan.dueDate && inScope({ done: false, due_date: plan.dueDate }, scope, now), `${scope} “${phrase}” on ${now.toString()} → ${plan.dueDate}`);
			}
		}
	}
	assert.equal(scopePhrase('week', NOW), 'fri 14:00');
	assert.equal(scopePhrase('all', NOW), '');
});

test('scopes: the Today dot counts what needs attention in the Today scope', () => {
	const none = scopeCounts([task({ due_date: '2026-11-25', due_time: '14:00' }), task({ due_date: '2026-11-26' })], NOW);
	assert.equal(none.attention, 0);
	const pastTime = scopeCounts([task({ due_date: '2026-11-25', due_time: '10:00' })], NOW);
	assert.equal(pastTime.attention, 1, 'today with a time that has come');
	const sent = task({ due_date: '2026-11-25', reminders: [rem({ state: 'sent', fire_at: '2026-11-25T08:00:00.000' })] });
	assert.equal(scopeCounts([sent], NOW).attention, 1, 'a sent reminder');
	assert.equal(scopeCounts([], NOW).attention, 0);
});

test('schedule presets: today, tomorrow, this weekend, next week, no date', () => {
	const on = (d) => Object.fromEntries(['today', 'tomorrow', 'weekend', 'nextweek', 'none'].map((p) => [p, scheduleDate(p, d)]));
	assert.deepEqual(on(NOW), { today: '2026-11-25', tomorrow: '2026-11-26', weekend: '2026-11-28', nextweek: '2026-11-30', none: null });
	const sat = new Date(2026, 10, 28, 10, 0);
	assert.deepEqual(on(sat), { today: '2026-11-28', tomorrow: '2026-11-29', weekend: '2026-11-28', nextweek: '2026-11-30', none: null });
	const sun = new Date(2026, 10, 29, 10, 0);
	assert.deepEqual(on(sun), { today: '2026-11-29', tomorrow: '2026-11-30', weekend: '2026-11-29', nextweek: '2026-11-30', none: null });
	const mon = new Date(2026, 10, 30, 10, 0);
	assert.equal(scheduleDate('weekend', mon), '2026-12-05');
	assert.equal(scheduleDate('nextweek', mon), '2026-12-07');
	const fri = new Date(2026, 11, 31, 10, 0);
	assert.equal(scheduleDate('nextweek', fri), '2027-01-04', 'across the year');

	assert.deepEqual(
		schedulePresets(NOW).map((p) => [p.key, p.label, p.hint]),
		[
			['today', 'Today', 'Wed'],
			['tomorrow', 'Tomorrow', 'Thu 26 Nov'],
			['weekend', 'This weekend', 'Sat 28 Nov'],
			['nextweek', 'Next week', 'Mon 30 Nov'],
			['none', 'No date', '']
		]
	);
});

test('schedule input: keeps the time, moves only the date; No date clears time and repeat; same date is a no-op', () => {
	const t = task({ title: 'Call', notes: 'n', due_date: '2026-11-25', due_time: '15:30', repeat: 'weekly', weekdays: [3], issue_id: 7, note_id: 2 });
	assert.deepEqual(scheduleInput(t, 'tomorrow', NOW), {
		title: 'Call',
		notes: 'n',
		dueDate: '2026-11-26',
		dueTime: '15:30',
		repeat: 'weekly',
		weekdays: [3],
		monthDay: null,
		issueId: 7,
		noteId: 2
	});
	assert.equal(scheduleInput(t, 'today', NOW), null, 'already due today');
	const cleared = scheduleInput(t, 'none', NOW);
	assert.deepEqual([cleared.dueDate, cleared.dueTime, cleared.repeat, cleared.weekdays, cleared.monthDay], [null, null, 'none', [], null]);
	assert.equal(scheduleInput(task(), 'none', NOW), null, 'already without a date');
	const untimed = scheduleInput(task(), 'nextweek', NOW);
	assert.deepEqual([untimed.dueDate, untimed.dueTime], ['2026-11-30', null]);
});

test('task link is the note tag', () => {
	assert.equal(taskLink(42), '#task/42');
});

test('completed: newest first, split at this week’s Monday', () => {
	const mon = task({ title: 'mon', done: true, completed_at: '2026-11-23T08:00:00.000' });
	const wed = task({ title: 'wed', done: true, completed_at: '2026-11-25T08:00:00.000' });
	const tue = task({ title: 'tue', done: true, completed_at: '2026-11-24T08:00:00.000' });
	const sun = task({ title: 'sun', done: true, completed_at: '2026-11-22T20:00:00.000' });
	const open = task({ title: 'open' });
	const { thisWeek, older } = completedTasks([mon, wed, open, tue, sun], NOW);
	assert.deepEqual(thisWeek.map((t) => t.title), ['wed', 'tue', 'mon']);
	assert.deepEqual(older.map((t) => t.title), ['sun']);
});

test('moreDone: only when a limit is set and reached', () => {
	const list = [task({ done: true }), task({ done: true }), task()];
	assert.equal(moreDone(list, 2), true);
	assert.equal(moreDone(list, 3), false);
	assert.equal(moreDone(list, null), false);
});

test('Today card: overdue and due today, plus open tasks with a sent reminder', () => {
	const over = task({ title: 'over', due_date: '2026-11-24' });
	const today = task({ title: 'today', due_date: '2026-11-25' });
	const later = task({ title: 'later', due_date: '2026-11-26' });
	const pinged = task({ title: 'pinged', reminders: [rem({ state: 'sent', fire_at: '2026-11-25T08:00:00.000' })] });
	const done = task({ title: 'done', done: true, due_date: '2026-11-25' });
	assert.deepEqual(todayTasks([later, today, pinged, over, done], NOW).map((t) => t.title), ['over', 'today', 'pinged']);
});

test('labels: offsets, custom, repeat', () => {
	assert.deepEqual([0, 15, 60, 1440, 10080, 90, 120, 2880].map(offsetLabel), [
		'At due time',
		'15 min before',
		'1 hour before',
		'1 day before',
		'1 week before',
		'90 min before',
		'2 hours before',
		'2 days before'
	]);
	assert.equal(reminderLabel({ offset_minutes: null, at: '2026-11-25T15:30:00.000' }), 'Custom');
	assert.equal(reminderLabel({ offset_minutes: 60, at: null }), '1 hour before');
	const r = (repeat, weekdays = [], month_day = null) => repeatLabel({ repeat, weekdays, month_day });
	assert.equal(r('none'), '');
	assert.equal(r('daily'), 'Daily');
	assert.equal(r('weekdays'), 'Weekdays');
	assert.equal(r('weekly', [4, 1]), 'Weekly · Mon, Thu');
	assert.equal(r('weekly'), 'Weekly');
	assert.equal(r('monthly', [], 21), 'Monthly on the 21st');
	assert.equal(r('monthly'), 'Monthly');
});

test('chips: due tone per group, a reminder at the due is a bell after the due chip', () => {
	const kinds = (chips) => chips.map((c) => `${c.icon}:${c.tone}:${c.label || c.title}`);
	// Overdue, untimed, linked issue.
	assert.deepEqual(
		kinds(taskChips(task({ due_date: '2026-11-23', issue_title: 'Invoicing', project_name: 'Northwind', customer_name: 'NW' }), NOW)),
		['cal:red:Mon 23 Nov', 'link:violet:Northwind · Invoicing']
	);
	// Today 09:00 with "At due time", already past: red due, then a red ringing bell.
	const atDue = rem({ offset_minutes: 0, state: 'sent', fire_at: '2026-11-25T09:00:00.000' });
	assert.deepEqual(kinds(taskChips(task({ due_date: '2026-11-25', due_time: '09:00', reminders: [atDue] }), NOW)), ['due:red:09:00', 'ring:red:Reminder at due time']);
	// Today 14:00 with 1 h before: amber due, sky next reminder.
	const hourBefore = rem({ offset_minutes: 60, fire_at: '2026-11-25T13:00:00.000' });
	assert.deepEqual(kinds(taskChips(task({ due_date: '2026-11-25', due_time: '14:00', reminders: [hourBefore] }), NOW)), [
		'due:amber:14:00',
		'bell:sky:13:00'
	]);
	// Today untimed, a custom reminder later today.
	const custom = rem({ at: '2026-11-25T15:30:00.000', fire_at: '2026-11-25T15:30:00.000' });
	assert.deepEqual(kinds(taskChips(task({ due_date: '2026-11-25', reminders: [custom] }), NOW)), ['cal:amber:Today', 'bell:sky:15:30']);
	// Upcoming with an at-due bell and two more pending: +1.
	const two = [
		rem({ offset_minutes: 0, fire_at: '2026-11-27T10:00:00.000' }),
		rem({ offset_minutes: 1440, fire_at: '2026-11-26T10:00:00.000' }),
		rem({ offset_minutes: 10080, fire_at: '2026-11-20T10:00:00.000', state: 'dismissed' }),
		rem({ offset_minutes: 60, fire_at: '2026-11-27T09:00:00.000' })
	];
	assert.deepEqual(kinds(taskChips(task({ due_date: '2026-11-27', due_time: '10:00', reminders: two }), NOW)), [
		'due:slate:Fri 27 Nov · 10:00',
		'bell:sky:Reminder at due time',
		'bell:sky:Thu 26 Nov 10:00 +1'
	]);
	// A sent reminder (not at due) wins over pending ones.
	const mixed = [rem({ state: 'sent', fire_at: '2026-11-25T08:00:00.000' }), rem({ fire_at: '2026-11-26T08:00:00.000' })];
	assert.deepEqual(kinds(taskChips(task({ reminders: mixed }), NOW)), ['ring:red:08:00']);
	// Relative without a due: no chip. Repeat, note.
	const dormant = rem({ offset_minutes: 15, fire_at: null });
	const t = task({ reminders: [dormant], note_title: 'Architecture review', repeat: 'daily', due_date: '2026-11-25', due_time: '18:00' });
	assert.deepEqual(kinds(taskChips(t, NOW)), ['due:amber:18:00', 'repeat:slate:Daily', 'note:slate:Architecture review']);
	// Done: slate due, no reminder chip.
	assert.deepEqual(kinds(taskChips(task({ done: true, due_date: '2026-11-20', reminders: mixed }), NOW)), ['cal:slate:Fri 20 Nov']);
});

test('reminder math: relative to the due, untimed at 09:00, across months and DST', () => {
	assert.equal(relativeFireAt({ due_date: '2026-11-27', due_time: '10:00' }, 1440), '2026-11-26T10:00');
	assert.equal(relativeFireAt({ due_date: '2026-11-27', due_time: null }, 0), '2026-11-27T09:00');
	assert.equal(relativeFireAt({ due_date: '2026-12-01', due_time: '00:10' }, 15), '2026-11-30T23:55');
	assert.equal(relativeFireAt({ due_date: '2026-12-01', due_time: null }, 10080), '2026-11-24T09:00');
	assert.equal(relativeFireAt({ due_date: null, due_time: null }, 0), null);
	// Wall-clock math: a day before 09:00 is 09:00 the day before, also over a DST change.
	assert.equal(relativeFireAt({ due_date: '2026-03-30', due_time: '09:00' }, 1440), '2026-03-29T09:00');
});

test('reminder status: sent, done, snoozed, needs a due date', () => {
	const at = '2026-11-25T09:00:00.000';
	assert.deepEqual(reminderStatus(rem({ fire_at: at }), false, NOW), { when: 'Today 09:00', tone: 'pending' });
	assert.deepEqual(reminderStatus(rem({ fire_at: at, state: 'sent' }), false, NOW), { when: 'Today 09:00 · sent', tone: 'sent' });
	assert.deepEqual(reminderStatus(rem({ fire_at: at, state: 'sent' }), true, NOW), { when: 'Today 09:00 · done', tone: 'dismissed' });
	assert.deepEqual(reminderStatus(rem({ fire_at: at, state: 'dismissed' }), false, NOW), { when: 'Today 09:00 · done', tone: 'dismissed' });
	assert.deepEqual(reminderStatus(rem({ fire_at: '2026-11-25T12:00:00.000', snoozed_until: '2026-11-25T12:00:00.000' }), false, NOW), {
		when: 'Today 12:00 · snoozed',
		tone: 'pending'
	});
	assert.deepEqual(reminderStatus(rem({ offset_minutes: 15 }), false, NOW), { when: 'Needs a due date', tone: 'dormant' });
});

test('add reminder presets: hints, taken, no due, at most 10', () => {
	const t = task({ due_date: '2026-11-27', due_time: '10:00', reminders: [rem({ offset_minutes: 60 })] });
	assert.deepEqual(reminderPresets(t, NOW), [
		{ offset: 0, label: 'At due time', hint: 'Fri 27 Nov 10:00', disabled: false },
		{ offset: 15, label: '15 min before', hint: 'Fri 27 Nov 09:45', disabled: false },
		{ offset: 60, label: '1 hour before', hint: 'Added', disabled: true },
		{ offset: 1440, label: '1 day before', hint: 'Tomorrow 10:00', disabled: false },
		{ offset: 10080, label: '1 week before', hint: 'Fri 20 Nov 10:00', disabled: false }
	]);
	assert.ok(reminderPresets(task(), NOW).every((p) => p.disabled && p.hint === 'Needs a due date'));
	const full = task({ due_date: '2026-11-27', reminders: Array.from({ length: 10 }, (_, i) => rem({ at: `2026-11-26T1${i}:00` })) });
	assert.ok(reminderPresets(full, NOW).every((p) => p.disabled));
});

test('custom reminder starts at the due when ahead, else the next whole hour', () => {
	assert.equal(customReminderStart({ due_date: '2026-11-27', due_time: '10:00' }, NOW), '2026-11-27T10:00');
	assert.equal(customReminderStart({ due_date: '2026-11-27', due_time: null }, NOW), '2026-11-27T09:00');
	assert.equal(customReminderStart({ due_date: '2026-11-24', due_time: null }, NOW), '2026-11-25T12:00');
	assert.equal(customReminderStart({ due_date: null, due_time: null }, new Date(2026, 10, 25, 23, 30)), '2026-11-26T00:00');
});

test('update input keeps every field; due edits follow D4/D6', () => {
	const t = task({ id: 5, title: 'X', notes: 'n', due_date: '2026-11-27', due_time: '10:00', repeat: 'weekly', weekdays: [5], issue_id: 3, note_id: 4 });
	assert.deepEqual(taskInput(t, { title: 'Y' }), {
		title: 'Y',
		notes: 'n',
		dueDate: '2026-11-27',
		dueTime: '10:00',
		repeat: 'weekly',
		weekdays: [5],
		monthDay: null,
		issueId: 3,
		noteId: 4
	});
	assert.deepEqual(dueEdit('2026-11-28', null, NOW), { dueDate: '2026-11-28', dueTime: null });
	assert.deepEqual(dueEdit(null, '14:00', NOW), { dueDate: '2026-11-25', dueTime: '14:00' }, 'a time without a date sets today');
	assert.deepEqual(dueEdit(null, null, NOW), { dueDate: null, dueTime: null, repeat: 'none', weekdays: [], monthDay: null });
	assert.deepEqual(dueEdit('', '', NOW), { dueDate: null, dueTime: null, repeat: 'none', weekdays: [], monthDay: null });
});

const ISSUES = [
	{ id: 1, title: 'Invoicing', context: 'Northwind / Billing' },
	{ id: 2, title: 'Cloud sync', context: 'Badger / Desktop' },
	{ id: 3, title: 'Portal v2', context: 'Contoso / Web' }
];

test('matchIssue: by id, then title, then customer/project', () => {
	assert.equal(matchIssue('issue/2', ISSUES)?.id, 2);
	assert.equal(matchIssue('issue/9', ISSUES), null);
	assert.equal(matchIssue('portal', ISSUES)?.id, 3);
	assert.equal(matchIssue('Contoso', ISSUES)?.id, 3);
	assert.equal(matchIssue('cloud-sync', ISSUES)?.id, 2);
	assert.equal(matchIssue('nope', ISSUES), null);
});

test('quick add: parsed date → due date, typed time → due time + At due time, nothing → no due', () => {
	const plan = (s) => planQuickAdd(s, NOW, ISSUES, parseReminder);
	const p = plan('Send offer to Contoso tomorrow at 9 #Contoso');
	assert.equal(p.title, 'Send offer to Contoso');
	assert.equal(p.dueDate, '2026-11-26');
	assert.equal(p.dueTime, '09:00');
	assert.deepEqual(p.reminders, [{ offsetMinutes: 0 }]);
	assert.equal(p.issue?.id, 3);
	assert.equal(p.unmatchedTag, null);

	const dateOnly = plan('Prepare sprint demo friday');
	assert.deepEqual([dateOnly.title, dateOnly.dueDate, dateOnly.dueTime, dateOnly.reminders], ['Prepare sprint demo', '2026-11-27', null, []]);

	const none = plan('Try the new keyboard layout');
	assert.deepEqual([none.title, none.dueDate, none.dueTime, none.reminders, none.repeat], ['Try the new keyboard layout', null, null, [], 'none']);

	// A time without a date: today while ahead, else tomorrow.
	assert.deepEqual([plan('Call Anna 14:00').dueDate, plan('Call Anna 14:00').dueTime], ['2026-11-25', '14:00']);
	assert.equal(plan('Call Anna 10:00').dueDate, '2026-11-26');

	const rep = plan('Water the plants every day at 18');
	assert.deepEqual([rep.title, rep.repeat, rep.dueDate, rep.dueTime], ['Water the plants', 'daily', '2026-11-25', '18:00']);

	// ⌘K aliases: a leading remind / påminn is dropped.
	assert.equal(plan('remind me to call Anna').title, 'call Anna');
	assert.equal(plan('påminn mig att ringa Anna imorgon').dueDate, '2026-11-26');

	const miss = plan('Call #Fabrikam');
	assert.deepEqual([miss.title, miss.issue, miss.unmatchedTag], ['Call', null, 'Fabrikam']);
	assert.deepEqual(planChips(miss, NOW), [{ label: 'No issue matches #Fabrikam', tone: 'slate', icon: 'link' }]);

	assert.deepEqual(planChips(p, NOW).map((c) => c.label), ['Thu 26 Nov · 09:00', 'Reminder at due time', 'Portal v2']);
	assert.deepEqual(planInput(p), {
		input: { title: 'Send offer to Contoso', dueDate: '2026-11-26', dueTime: '09:00', repeat: 'none', weekdays: [], monthDay: null, issueId: 3 },
		reminders: [{ offsetMinutes: 0 }]
	});
});

test('quick add: empty and too-long titles are caught inline', () => {
	const plan = (s) => planQuickAdd(s, NOW, ISSUES, parseReminder);
	assert.equal(plan('tomorrow at 9').title, '');
	assert.equal(planError(plan('tomorrow at 9')), 'Type what the task is, not only when');
	assert.equal(planError(plan('   ')), 'Type what the task is, not only when');
	assert.equal(planError(plan('x'.repeat(501))), 'Title is too long (max 500 characters)');
	assert.equal(planError(plan('Call Anna')), '');
	// Counted in characters like Rust: 500 emoji fit, 501 don't.
	assert.equal(planError(plan('🎉'.repeat(500))), '');
	assert.equal(planError(plan('🎉'.repeat(501))), 'Title is too long (max 500 characters)');
});

test('quick add: highlights point into the text as typed, around the removed #tag', () => {
	const lit = (s) => quickAddHighlights(s, NOW, analyzeReminder).map(([a, b]) => s.slice(a, b));
	assert.deepEqual(lit('Call #Contoso on the 27th 15.00'), ['on the 27th', '15.00']);
	assert.deepEqual(lit('#Contoso fredag ring Anna kl 9'), ['fredag', 'kl 9']);
	assert.deepEqual(lit('ring Anna fredag #Contoso'), ['fredag']);
	// A phrase the tag splits lights up on both sides of it, never on the tag.
	assert.deepEqual(lit('ring kl #Contoso 15'), ['kl', '15']);
	// Only the first tag is taken out; a later one is a word, and never lit.
	assert.deepEqual(lit('#a #27e fredag'), ['fredag']);
	assert.deepEqual(lit('no date here #Contoso'), []);
});

test('quick add: a #tag inside quotes is still a tag and does not eat the closing quote', () => {
	const p = planQuickAdd('läs "27 dec #Contoso"', NOW, ISSUES, parseReminder);
	assert.deepEqual([p.title, p.dueDate, p.issue?.id], ['läs 27 dec', null, 3]);
});

test('quick add: new phrases and quotes reach the task (also ⌘K, which uses the same plan)', () => {
	const p = planQuickAdd('remind handla on the 27th 15.00', NOW, ISSUES, parseReminder);
	assert.deepEqual([p.title, p.dueDate, p.dueTime, p.reminders], ['handla', '2026-11-27', '15:00', [{ offsetMinutes: 0 }]]);
	const q = planQuickAdd('remind fix version "10.15"', NOW, ISSUES, parseReminder);
	assert.deepEqual([q.title, q.dueDate, q.dueTime], ['fix version 10.15', null, null]);
});

test('undo (D21): entry passes the snapshot back unchanged and expires after the window', () => {
	const snapshot = { task_id: 7, completed_updated_at: '2026-11-25T11:20:00.000', done: false, reminders: [{ id: 1, state: 'pending' }] };
	const done = task({ id: 7, title: 'Dentist', done: true, completed_at: '2026-11-25T11:20:00.000' });
	const u = undoEntry({ task: done, undo: snapshot }, { title: 'Dentist' }, NOW);
	assert.equal(u.undo, snapshot, 'the exact object goes back to undo_complete_task');
	assert.equal(u.taskId, 7);
	assert.equal(u.message, 'Completed “Dentist”');
	assert.equal(u.expires, NOW.getTime() + UNDO_MS);
	assert.equal(undoActive(u, NOW.getTime() + UNDO_MS - 1), true);
	assert.equal(undoActive(u, NOW.getTime() + UNDO_MS), false);
	assert.equal(undoActive(null, NOW.getTime()), false);
	assert.equal(undoEntry({ task: done, undo: null }, done, NOW), null, 'already done: nothing to undo');
	// A repeating task advances and stays open.
	const next = task({ title: 'Water', due_date: '2026-11-26', due_time: '18:00', repeat: 'daily' });
	assert.equal(completionMessage({ title: 'Water' }, next, NOW), '“Water” is next due Thu 26 Nov 18:00');
});

test('focus after completion: the next row, else the previous', () => {
	assert.equal(nextFocusId([1, 2, 3], 2), 3);
	assert.equal(nextFocusId([1, 2, 3], 3), 2);
	assert.equal(nextFocusId([1], 1), null);
	assert.equal(nextFocusId([1, 2], 9), null);
});

test('toasts: sent reminders on open tasks, oldest first, three then +N', () => {
	const mk = (fire, state = 'sent', done = false) => task({ done, reminders: [rem({ state, fire_at: fire })] });
	const list = [
		mk('2026-11-25T09:00:00.000'),
		mk('2026-11-25T08:00:00.000'),
		mk('2026-11-25T10:00:00.000'),
		mk('2026-11-25T11:00:00.000'),
		mk('2026-11-25T07:00:00.000', 'dismissed'),
		mk('2026-11-25T06:00:00.000', 'pending'),
		mk('2026-11-25T05:00:00.000', 'sent', true)
	];
	const s = toastStack(list);
	assert.deepEqual(s.shown.map((x) => x.reminder.fire_at.slice(11, 16)), ['08:00', '09:00', '10:00']);
	assert.equal(s.more, 1);
	assert.deepEqual(toastStack([]), { shown: [], more: 0 });
});

test('snooze pauses overdue badge/attention until SnoozedUntil passes; sent takes precedence', () => {
	const snoozed = task({
		due_date: '2026-11-24',
		reminders: [rem({ state: 'pending', snoozed_until: '2026-11-25T11:20:00.001', fire_at: '2026-11-25T11:20:00.001' })]
	});
	const expired = task({
		due_date: '2026-11-24',
		reminders: [rem({ state: 'pending', snoozed_until: '2026-11-25T11:20:00.000', fire_at: '2026-11-25T11:20:00.000' })]
	});
	const dismissed = task({
		due_date: '2026-11-24',
		reminders: [rem({ state: 'dismissed', snoozed_until: '2026-11-25T15:00:00.000', fire_at: '2026-11-25T15:00:00.000' })]
	});
	const mixed = task({
		due_date: '2026-11-24',
		reminders: [
			rem({ state: 'pending', snoozed_until: '2026-11-25T15:00:00.000', fire_at: '2026-11-25T15:00:00.000' }),
			rem({ state: 'sent', fire_at: '2026-11-25T11:00:00.000' })
		]
	});
	const doneSnoozed = task({
		done: true,
		due_date: '2026-11-24',
		reminders: [rem({ state: 'pending', snoozed_until: '2026-11-25T15:00:00.000' })]
	});

	assert.equal(isPastDue(snoozed, NOW), true, 'remains past due in the Overdue group');
	assert.equal(taskGroup(snoozed, NOW), 'overdue');
	assert.equal(hasActiveSnooze(snoozed, NOW), true);
	assert.equal(needsAttention(snoozed, NOW), false, 'excluded from badge and attention ring');
	assert.equal(hasActiveSnooze(expired, NOW), false, 'SnoozedUntil <= now expires');
	assert.equal(needsAttention(expired, NOW), true);
	assert.equal(hasActiveSnooze(dismissed, NOW), false, 'only pending reminders pause');
	assert.equal(needsAttention(dismissed, NOW), true);
	assert.equal(needsAttention(mixed, NOW), true, 'sent reminder takes precedence over active snooze');
	assert.equal(hasActiveSnooze(doneSnoozed, NOW), false);

	const list = [snoozed, expired, dismissed, mixed, doneSnoozed];
	assert.equal(overdueCount(list, NOW), 3);
	assert.equal(scopeCounts(list, NOW).attention, 3);
});

test('canRescheduleReminder: dated at-due and overdue only; omits early and undated reminders', () => {
	const atDueToday = task({ due_date: '2026-11-25' }); // untimed, due all day
	const early = task({ due_date: '2026-12-02', due_time: '09:00' });
	const overdueCustom = task({ due_date: '2026-11-24', due_time: '10:00' });
	const undated = task({ due_date: null });
	const doneOverdue = task({ done: true, due_date: '2026-11-20' });

	assert.equal(canRescheduleReminder(atDueToday, rem({ offset_minutes: 0 }), NOW), true);
	assert.equal(canRescheduleReminder(early, rem({ offset_minutes: 10080 }), NOW), false);
	assert.equal(canRescheduleReminder(overdueCustom, rem({ offset_minutes: null }), NOW), true);
	assert.equal(canRescheduleReminder(undated, rem({ offset_minutes: null }), NOW), false);
	assert.equal(canRescheduleReminder(undated, rem({ offset_minutes: 0 }), NOW), false);
	assert.equal(canRescheduleReminder(doneOverdue, rem({ offset_minutes: 0 }), NOW), false);
});

test('rescheduleTarget & reschedulePresets: +1h rollover, untimed overdue, omits weekend on Sat/Sun', () => {
	// Normal minute-floored +1 hour.
	const lateSec = new Date(2026, 10, 25, 11, 20, 45, 900);
	assert.deepEqual(rescheduleTarget('1h', { due_time: null }, lateSec), { dueDate: '2026-11-25', dueTime: '12:20' });
	// Midnight rollover from 23:30.
	const lateNight = new Date(2026, 10, 25, 23, 30, 12);
	assert.deepEqual(rescheduleTarget('1h', { due_time: '09:00' }, lateNight), { dueDate: '2026-11-26', dueTime: '00:30' });
	// Preserves existing due_time on date presets.
	assert.deepEqual(rescheduleTarget('tomorrow', { due_time: '14:30' }, NOW), { dueDate: '2026-11-26', dueTime: '14:30' });
	assert.deepEqual(rescheduleTarget('weekend', { due_time: null }, NOW), { dueDate: '2026-11-28', dueTime: null });
	assert.deepEqual(rescheduleTarget('nextweek', { due_time: '08:00' }, NOW), { dueDate: '2026-11-30', dueTime: '08:00' });

	// Weekday includes This weekend.
	assert.deepEqual(
		reschedulePresets(NOW).map((p) => [p.key, p.label, p.hint]),
		[
			['1h', '+1 hour', '12:20'],
			['tomorrow', 'Tomorrow', 'Thu 26 Nov'],
			['weekend', 'This weekend', 'Sat 28 Nov'],
			['nextweek', 'Next week', 'Mon 30 Nov']
		]
	);
	assert.equal(reschedulePresets(lateNight)[0].hint, 'Thu 26 Nov 00:30');

	// Saturday and Sunday omit This weekend so every option moves strictly forward.
	const sat = new Date(2026, 10, 28, 10, 0);
	const sun = new Date(2026, 10, 29, 10, 0);
	assert.deepEqual(reschedulePresets(sat).map((p) => p.key), ['1h', 'tomorrow', 'nextweek']);
	assert.deepEqual(reschedulePresets(sun).map((p) => p.key), ['1h', 'tomorrow', 'nextweek']);
});
