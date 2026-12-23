import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { Text } from '@codemirror/state';
import { GFM, parser } from '@lezer/markdown';

const { calloutOf } = await import('../src/lib/callouts.ts');

// Shared with the Rust renderer (src-tauri/src/commands/markdown.rs).
const { cases } = JSON.parse(readFileSync(new URL('./fixtures/callout-cases.json', import.meta.url), 'utf8'));
const md = parser.configure(GFM);

/** The callouts in `source`, in order. */
function callouts(source) {
	const doc = Text.of(source.split('\n'));
	const found = [];
	md.parse(source).iterate({
		enter: (n) => {
			const callout = n.name === 'Blockquote' && calloutOf(doc, n.node);
			if (callout) found.push({ ...callout, written: source.slice(callout.from, callout.to) });
		}
	});
	return found;
}

for (const c of cases) {
	test(`calloutOf: ${c.name}`, () => {
		assert.deepEqual(
			callouts(c.md).map((f) => ({ className: f.className, title: f.title, label: f.label })),
			c.callouts.map((e) => ({ className: `callout-${e.style}`, title: e.title, label: e.label }))
		);
	});
}

test('the marker range covers the fold sign and the spaces before the title', () => {
	assert.equal(callouts('> [!Note]-  Title')[0].written, '[!Note]-  ');
	assert.equal(callouts('>[!tip]\n> a')[0].written, '[!tip]');
});

test('type names that are object keys are just unknown types', () => {
	assert.equal(callouts('> [!constructor]')[0].className, 'callout-note');
});
