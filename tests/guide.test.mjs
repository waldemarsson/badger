import './helpers/lib-resolve.mjs';
import assert from 'node:assert/strict';
import test from 'node:test';
import { Text } from '@codemirror/state';
import { GFM, parser } from '@lezer/markdown';

const { guideSections } = await import('../src/lib/guide.ts');
const { planInsert, sectionAt } = await import('../src/lib/guide-insert.ts');
const { evaluateBlocks, calcBlocks } = await import('../src/lib/calc.ts');

const md = parser.configure(GFM);
const sections = guideSections(new Date(2026, 0, 5, 23, 59));
const section = (id) => sections.find((s) => s.id === id);
const example = (input) => sections.flatMap((s) => s.examples).find((e) => e.input === input);
const nbsp = (s) => s.replaceAll(' ', '\u00a0');

/** `^` marks the cursor. */
function at(marked) {
	const pos = marked.indexOf('^');
	const src = marked.slice(0, pos) + marked.slice(pos + 1);
	return { src, pos, doc: Text.of(src.split('\n')), tree: md.parse(src) };
}

/** The note after inserting `input`'s example at the `^`, with `^` where the cursor lands. */
function insert(marked, input) {
	const { src, pos, doc, tree } = at(marked);
	const plan = planInsert(doc, tree, pos, example(input).insert);
	const out = src.slice(0, plan.from) + plan.insert + src.slice(plan.from);
	return out.slice(0, plan.cursor) + '^' + out.slice(plan.cursor);
}

/** Every calc result of a note, in order, without comments and blanks. */
function results(marked) {
	const src = marked.replace('^', '');
	const blocks = calcBlocks(md.parse(src), Text.of(src.split('\n')));
	return evaluateBlocks(blocks.map((b) => b.lines.map((l) => l.text)))
		.flat()
		.filter((r) => r.text)
		.map((r) => r.text);
}

test('sections come in order, with at most six examples each', () => {
	assert.deepEqual(
		sections.map((s) => s.title),
		['Calculations', 'Links and tags', 'Tables, tasks and dates', 'Text formatting', 'Code and JSON', 'Shortcuts']
	);
	for (const s of sections) assert.ok(s.examples.length >= 1 && s.examples.length <= 6, s.id);
});

test('calc examples show what the evaluator gives', () => {
	assert.deepEqual(
		section('calc').examples.map((e) => [e.input, e.result.text]),
		[
			['rent = 8 500', nbsp('8 500')],
			['25% of rent', nbsp('2 125')],
			['rent + 10%', nbsp('9 350')],
			['sum', nbsp('19 975')],
			['$5 * 3 // coffee', '15'],
			['unknown: rnt', 'unknown: rnt']
		]
	);
});

test('every insertable calc example shows its result in an empty note', () => {
	for (const e of section('calc').examples.filter((e) => e.insert)) {
		assert.equal(results(insert('^', e.input)).at(-1), e.result.text, e.input);
	}
});

test('the unknown-name row and the shortcuts cannot be inserted', () => {
	assert.equal(example('unknown: rnt').insert, undefined);
	assert.ok(section('shortcuts').examples.every((e) => !e.insert));
});

test('the section under the cursor', () => {
	const cases = {
		'^': 'text',
		'plain ^words': 'text',
		'## Head^ing': 'text',
		'```calc\n1 +^ 1\n```': 'calc',
		'```calc^\n```': 'calc',
		'> ```calc\n> 1\n> ^```': 'calc',
		'```js\nlet ^a\n```': 'code',
		'    indented^ code': 'code',
		'run `npm ^test` now': 'code',
		'| a |\n| - |\n| ^1 |': 'blocks',
		'- [ ] call^': 'blocks',
		'^- [x] done': 'blocks',
		'due 2026-01-^05': 'blocks',
		'see [[Elec^tricity]]': 'links',
		'a #ho^me tag': 'links',
		'a [site](https://exa^mple.com)': 'links',
		'at https://exa^mple.com now': 'links',
		'- [ ] see [[No^te]]': 'links',
		'just [brack^ets]': 'text'
	};
	for (const [marked, want] of Object.entries(cases)) {
		const { doc, tree, pos } = at(marked);
		assert.equal(sectionAt(doc, tree, pos), want, JSON.stringify(marked));
	}
});

test('a calc example in an empty note gets a block with the lines it needs', () => {
	assert.equal(insert('^', '25% of rent'), '```calc\nrent = 8 500\n25% of rent^\n```');
	assert.equal(insert('^', 'sum'), '```calc\nrent = 8 500\n25% of rent\nrent + 10%\nsum^\n```');
	assert.equal(insert('^', '$5 * 3 // coffee'), '```calc\n$5 * 3 // coffee^\n```');
});

test('calc lines outside a calc block get a new one, apart from the text around', () => {
	assert.equal(insert('Rough^ numbers.\nMore.', 'rent = 8 500'), 'Rough numbers.\n\n```calc\nrent = 8 500^\n```\n\nMore.');
	assert.equal(insert('a\n\n^\n\nb', 'rent = 8 500'), 'a\n\n```calc\nrent = 8 500^\n```\n\nb');
});

test('a name defined above is not brought again; one defined only below is', () => {
	assert.equal(
		insert('```calc\nrent = 100\n```\n\n^', '25% of rent'),
		'```calc\nrent = 100\n```\n\n```calc\n25% of rent^\n```'
	);
	const below = insert('^\n\n```calc\nrent = 100\n```', '25% of rent');
	assert.equal(below, '```calc\nrent = 8 500\n25% of rent^\n```\n\n```calc\nrent = 100\n```');
	assert.deepEqual(results(below), [nbsp('8 500'), nbsp('2 125'), '100']);
});

test('calc lines join the block the cursor is in, on their own line', () => {
	// After the cursor's line, even mid-line.
	assert.equal(insert('```calc\nrent = ^100\n1\n```', '25% of rent'), '```calc\nrent = 100\n25% of rent^\n1\n```');
	// On the cursor's line when it is empty.
	assert.equal(insert('```calc\n^\n```', 'rent = 8 500'), '```calc\nrent = 8 500^\n```');
	// From either fence.
	assert.equal(insert('```calc^\n1\n```', '$5 * 3 // coffee'), '```calc\n$5 * 3 // coffee^\n1\n```');
	assert.equal(insert('```calc\n1\n```^', '$5 * 3 // coffee'), '```calc\n1\n$5 * 3 // coffee^\n```');
	// Defined only below the cursor in the same block.
	assert.equal(
		insert('```calc\n^\nrent = 1\n```', '25% of rent'),
		'```calc\nrent = 8 500\n25% of rent^\nrent = 1\n```'
	);
});

test('calc lines keep the quote or list markers of their block', () => {
	assert.equal(insert('> ```calc\n> 1^\n> ```', '25% of rent'), '> ```calc\n> 1\n> rent = 8 500\n> 25% of rent^\n> ```');
	assert.equal(insert('> ```calc\n>^\n> ```', 'rent = 8 500'), '> ```calc\n> rent = 8 500^\n> ```');
	assert.equal(insert('- ```calc\n  1^\n  ```', 'rent = 8 500'), '- ```calc\n  1\n  rent = 8 500^\n  ```');
});

test('sum brings its lines only with nothing above to add up', () => {
	assert.equal(insert('```calc\n5\n// note^\n```', 'sum'), '```calc\n5\n// note\nsum^\n```');
	const lines = 'rent = 8 500\n25% of rent\nrent + 10%\nsum';
	// After a blank line or a previous sum there is nothing to add up.
	assert.equal(insert('```calc\n5\n\n^\n```', 'sum'), `\`\`\`calc\n5\n\n${lines}^\n\`\`\``);
	assert.equal(
		insert('```calc\nrent = 1\nsum^\n```', 'sum'),
		'```calc\nrent = 1\nsum\n25% of rent\nrent + 10%\nsum^\n```'
	);
});

test('inline examples go at the cursor', () => {
	assert.equal(insert('an ^ word', '**important**'), 'an **important**^ word');
	assert.equal(insert('^', '*maybe*'), '*maybe*^');
	assert.equal(insert('due^', '2026-01-05'), 'due 2026-01-05^');
	assert.equal(insert('due ^', '2026-01-05'), 'due 2026-01-05^');
	assert.equal(insert('| a |\n| - |\n| 1^ |', '`npm test`'), '| a |\n| - |\n| 1`npm test`^ |');
});

test('link examples insert the marker that starts the picker', () => {
	assert.equal(insert('see ^', '[['), 'see [[^');
	assert.equal(insert('see^', '#'), 'see #^');
	assert.equal(insert('^word', '#home'), '#^ word');
	assert.equal(insert('!^', '[['), '! [[^');
	const pickerOf = (input) => {
		const { doc, tree, pos } = at('a ^');
		return planInsert(doc, tree, pos, example(input).insert).picker;
	};
	assert.deepEqual(['[[', '#home', '#'].map(pickerOf), ['note', 'tag', 'entity']);
});

test('markdown never goes into the frontmatter', () => {
	const note = '---\ntags: [a]\n---\nBody';
	assert.equal(insert('^' + note, '**important**'), '---\ntags: [a]\n---\n\n**important**^\n\nBody');
	assert.equal(insert('---\nta^gs: [a]\n---\n', '- Milk'), '---\ntags: [a]\n---\n\n- Milk^\n');
});

test('other blocks start on their own line', () => {
	assert.equal(insert('^', '## January'), '## January^');
	assert.equal(insert('Te^xt', '## January'), 'Text\n\n## January^');
	assert.equal(insert('Text\n^', '> [!note]\n> Worth knowing'), 'Text\n\n> [!note]\n> Worth knowing^');
	// A quote above would take the marker in as its own text.
	assert.equal(insert('> quo^ted', '> [!note]\n> Worth knowing'), '> quoted\n\n> [!note]\n> Worth knowing^');
	assert.equal(insert('a^\n\nb', '```js\nconst vat = 0.25\n```'), 'a\n\n```js\nconst vat = 0.25^\n```\n\nb');
});

test('list items stack with the list around them', () => {
	assert.equal(insert('- one^\n- two', '- Milk'), '- one\n- Milk^\n- two');
	assert.equal(insert('- one\n  - sub^', '- [ ] Call the landlord'), '- one\n  - sub\n  - [ ] Call the landlord^');
	assert.equal(insert('- one\n^', '- [x] Pay the rent'), '- one\n- [x] Pay the rent^');
});

test('a block goes after the table, code block or quote the cursor is in', () => {
	const table = '| Item | Cost |\n| --- | --- |\n| Rent | 8 500 |';
	assert.equal(insert('| a |\n| ^- |\n| 1 |\nafter', '## January'), '| a |\n| - |\n| 1 |\nafter\n\n## January^');
	assert.equal(insert('| a^ |\n| - |\n| 1 |\n\nafter', '- Milk'), '| a |\n| - |\n| 1 |\n\n- Milk^\n\nafter');
	assert.equal(insert('```\nco^de\n```\nafter', table), '```\ncode\n```\n\n' + table + '^\n\nafter');
	assert.equal(insert('> qu^ote\n> more', '- Milk'), '> quote\n> more\n\n- Milk^');
	// An unclosed fence is closed first, or the example would be code.
	assert.equal(insert('```js\nco^de', '## January'), '```js\ncode\n```\n\n## January^');
});

test('text formatting shows a callout, still within six examples', () => {
	const text = section('text').examples;
	assert.equal(text.length, 6);
	assert.deepEqual(
		text.filter((e) => e.result.kind === 'callout').map((e) => e.input),
		['> [!note]\n> Worth knowing']
	);
});
