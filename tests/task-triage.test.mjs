import './helpers/lib-resolve.mjs';
import assert from 'node:assert/strict';
import test from 'node:test';

const { moveTarget, triageAction, typedDue } = await import('../src/lib/task-triage.ts');

const key = (k, mods = {}) => ({ key: k, keyCode: 0, metaKey: false, ctrlKey: false, altKey: false, shiftKey: false, repeat: false, isComposing: false, ...mods });

test('triageAction: the plain keys, Caps Lock included', () => {
	const actions = { j: 'next', ArrowDown: 'next', k: 'previous', ArrowUp: 'previous', c: 'complete', s: 'schedule', e: 'edit', J: 'next', C: 'complete' };
	for (const [k, action] of Object.entries(actions)) assert.equal(triageAction(key(k)), action, k);
	for (const k of ['x', 'Enter', ' ', 'Escape', 'Tab', 'ArrowLeft', 'constructor']) assert.equal(triageAction(key(k)), null, k);
});

test('triageAction: nothing with a modifier or during text composition', () => {
	for (const k of ['j', 'ArrowDown', 'k', 'ArrowUp', 'c', 's', 'e']) {
		for (const mod of ['metaKey', 'ctrlKey', 'altKey', 'shiftKey', 'isComposing']) assert.equal(triageAction(key(k, { [mod]: true })), null, `${mod} ${k}`);
		assert.equal(triageAction(key(k, { keyCode: 229 })), null, `composition end ${k}`);
	}
});

test('triageAction: holding a key repeats moves only', () => {
	assert.equal(triageAction(key('j', { repeat: true })), 'next');
	assert.equal(triageAction(key('ArrowUp', { repeat: true })), 'previous');
	for (const k of ['c', 's', 'e']) assert.equal(triageAction(key(k, { repeat: true })), null, k);
});

test('moveTarget: next and previous, stopping at the ends', () => {
	const ids = [7, 3, 9];
	assert.equal(moveTarget(ids, 7, 7, 1), 3);
	assert.equal(moveTarget(ids, 9, 9, -1), 3);
	assert.equal(moveTarget(ids, 9, 9, 1), 9);
	assert.equal(moveTarget(ids, 7, 7, -1), 7);
});

test('moveTarget: without a focused row, the last focused one if shown, else the first', () => {
	const ids = [7, 3, 9];
	for (const step of [1, -1]) {
		assert.equal(moveTarget(ids, null, 3, step), 3);
		assert.equal(moveTarget(ids, null, 42, step), 7);
		assert.equal(moveTarget(ids, null, null, step), 7);
		assert.equal(moveTarget([], null, 3, step), null);
	}
});

// Wed 25 Nov 2026, 10:00
const NOW = new Date(2026, 10, 25, 10, 0);
const due = (input, due_time = null) => typedDue(input, { due_time }, NOW);

test('typedDue: the quick-add phrases, in English and Swedish', () => {
	const cases = {
		'fri 14:00': ['2026-11-27', '14:00'],
		'14:00 fri': ['2026-11-27', '14:00'],
		'in 2 days': ['2026-11-27', null],
		'om 2 dagar': ['2026-11-27', null],
		'in 20 min': ['2026-11-25', '10:20'],
		fri: ['2026-11-27', null],
		' Tomorrow ': ['2026-11-26', null],
		'imorgon kl 9': ['2026-11-26', '09:00'],
		'27th': ['2026-11-27', null],
		'dec 24 4pm': ['2026-12-24', '16:00'],
		'2027-01-15': ['2027-01-15', null],
		'next week': ['2026-11-30', null],
		'15:30': ['2026-11-25', '15:30']
	};
	for (const [input, [dueDate, dueTime]] of Object.entries(cases)) assert.deepEqual(due(input), { dueDate, dueTime }, input);
});

test("typedDue: a date without a time keeps the task's time; a typed time replaces it", () => {
	assert.deepEqual(due('fri', '08:15'), { dueDate: '2026-11-27', dueTime: '08:15' });
	assert.deepEqual(due('in 2 days', '08:15'), { dueDate: '2026-11-27', dueTime: '08:15' });
	assert.deepEqual(due('fri 14:00', '08:15'), { dueDate: '2026-11-27', dueTime: '14:00' });
});

test('typedDue: text it reads only in part, or not at all, is an error', () => {
	for (const input of ['soon', 'x', 'fri maybe', 'call Anna fri', 'fri mon', 'fri 14:00 15:00', '"fri"', 'fri #acme', 'remind me fri', '31 nov', '25:00']) {
		assert.match(due(input).error ?? '', /^Can't read/, input);
	}
});

test('typedDue: a repeat phrase is an error, empty text is nothing yet', () => {
	for (const input of ['every friday', 'daily', 'varje dag kl 9', 'fri every month']) assert.match(due(input).error ?? '', /repeat/, input);
	assert.equal(due(''), null);
	assert.equal(due('  '), null);
});
