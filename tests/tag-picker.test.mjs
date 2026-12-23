import './helpers/lib-resolve.mjs';
import assert from 'node:assert/strict';
import test from 'node:test';
import { EditorState } from '@codemirror/state';

const { setTagPicker, tagMenu, tagMenuOptions, tagPickerField } = await import('../src/lib/tag-picker.ts');

const suggestion = (kind, tag, label) => ({ kind, tag, label, detail: null, status: null });
const all = [
	suggestion('tag', 'home', 'home'),
	suggestion('customer', 'acme', 'Acme'),
	suggestion('issue', 'issue/4', 'Grid fees'),
	suggestion('task', 'task/9', 'Call about home')
];

/** A note holding `doc`, the cursor at its end, with the `#` menu's rules. */
function editor(doc, suggestions = all) {
	let state = EditorState.create({ doc, selection: { anchor: doc.length }, extensions: [tagPickerField] });
	const head = () => state.selection.main.head;
	const dispatch = (spec) => (state = state.update(spec).state);
	return {
		text: () => state.doc.toString(),
		/** What the notes guide does after inserting the `#`. */
		start: (entities) => dispatch({ effects: setTagPicker.of({ from: head() - 1, entities }) }),
		type: (text) => dispatch({ changes: { from: head(), insert: text }, selection: { anchor: head() + text.length } }),
		erase: () => dispatch({ changes: { from: head() - 1, to: head() }, selection: { anchor: head() - 1 } }),
		/** The menu's rows at the cursor, or null when no menu opens. */
		menu() {
			const menu = tagMenu(state, head());
			const rows = menu ? tagMenuOptions(suggestions, menu.query, menu.entities).map((o) => o.tag) : [];
			return rows.length ? rows : null;
		}
	};
}

test('a bare # typed by hand opens nothing', () => {
	const view = editor('');
	view.type('#');
	assert.equal(view.menu(), null);
	view.type(' Heading');
	assert.equal(view.menu(), null);
});

test('the tag picker opens on a bare # with every suggestion', () => {
	const view = editor('see #');
	view.start(false);
	assert.deepEqual(view.menu(), ['home', 'acme', 'issue/4', 'task/9']);
});

test('the issue and task picker offers only those, also while filtering', () => {
	const view = editor('#');
	view.start(true);
	assert.deepEqual(view.menu(), ['issue/4', 'task/9']);
	view.type('home'); // the tag `#home` matches too, but is no issue or task
	assert.deepEqual(view.menu(), ['task/9']);
	for (let i = 0; i < 4; i++) view.erase();
	assert.deepEqual(view.menu(), ['issue/4', 'task/9']);
});

test('with nothing to offer the # stays and no menu opens', () => {
	const view = editor('#', [suggestion('tag', 'home', 'home')]);
	view.start(true);
	assert.equal(view.menu(), null);
	assert.equal(view.text(), '#');
});

test('the picker ends when the cursor leaves the tag or the # goes', () => {
	const left = editor('#');
	left.start(true);
	left.type(' ');
	left.erase();
	assert.equal(left.menu(), null);

	const retyped = editor('a #');
	retyped.start(false);
	retyped.erase();
	retyped.type('#');
	assert.equal(retyped.menu(), null);
});
