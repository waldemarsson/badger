// Keyboard triage on /tasks: which keys act, where j/k go, and what a typed date in the
// reschedule popover means. Pure, so node:test covers it (tests/task-triage.test.mjs).
import type { Task } from '#lib/types.js';
import { parseReminder } from '#lib/time-phrases.js';

export type TriageAction = 'next' | 'previous' | 'complete' | 'schedule' | 'edit';

const KEYS: Record<string, TriageAction> = {
	j: 'next',
	arrowdown: 'next',
	k: 'previous',
	arrowup: 'previous',
	c: 'complete',
	s: 'schedule',
	e: 'edit'
};

type Key = Pick<KeyboardEvent, 'key' | 'keyCode' | 'metaKey' | 'ctrlKey' | 'altKey' | 'shiftKey' | 'repeat' | 'isComposing'>;

/**
 * What a key does to the focused task, or null. Only plain keys count (Caps Lock is fine).
 * Holding j/k keeps moving; the others act once, or a held `c` would complete the whole list.
 */
export function triageAction(e: Key): TriageAction | null {
	// WebKit reports the key that ends a composition as 229, after `isComposing` is false again.
	if (e.isComposing || e.keyCode === 229 || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return null;
	const key = e.key.toLowerCase();
	const action = Object.hasOwn(KEYS, key) ? KEYS[key] : null;
	return e.repeat && action !== 'next' && action !== 'previous' ? null : action;
}

/**
 * The row j/k moves to in `ids` (visible order), stopping at the ends. With no row focused it
 * is the last focused one if it is still shown, else the first. Null when there are no rows.
 */
export function moveTarget(ids: readonly number[], focused: number | null, last: number | null, step: 1 | -1): number | null {
	const at = focused === null ? -1 : ids.indexOf(focused);
	if (at !== -1) return ids[at + step] ?? ids[at];
	return (last !== null && ids.includes(last) ? last : ids[0]) ?? null;
}

export type TypedDue = { dueDate: string; dueTime: string | null } | { error: string };

/** Stands in for the title the phrase parser expects; whatever else is left over wasn't read. */
const TITLE = 'x';

/**
 * The due a typed phrase moves a task to, read by the quick-add parser. A date without a time
 * keeps the task's time. Null for empty text; an error unless all of it is one date and time.
 */
export function typedDue(input: string, task: Pick<Task, 'due_time'>, now: Date): TypedDue | null {
	if (!input.trim()) return null;
	const parsed = parseReminder(`${TITLE} ${input}`, now);
	if ('error' in parsed) return { error: "Can't read that as a date or time" };
	if (parsed.repeat !== 'none') return { error: "Set a repeat in the task's details" };
	if (parsed.text !== TITLE) return { error: "Can't read all of that as a date" };
	return { dueDate: parsed.remindAt.slice(0, 10), dueTime: parsed.hasTime ? parsed.remindAt.slice(11, 16) : task.due_time };
}
