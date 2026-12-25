// The notes guide's examples: what you can type, what it shows and how Insert adds it. One
// list for the guide panel and other help surfaces; where an insert lands is decided in
// src/lib/guide-insert.ts. Needs no DOM (testable under node:test). Calc results come from
// the real evaluator, so they can't drift.
import { evaluateBlocks } from '#lib/calc.js';
import { formatLocalDate, type SlashItem } from '#lib/slash-menu.js';

export type GuideSectionId = 'calc' | 'links' | 'blocks' | 'text' | 'code' | 'shortcuts';

/** How an example looks once rendered. */
export type GuideResult =
	| { kind: 'table'; rows: string[][] }
	| { kind: 'calc'; rows: { source: string; text: string; sum: boolean }[] }
	| {
			kind:
				| 'value'
				| 'error'
				| 'note'
				| 'tag'
				| 'chip'
				| 'weblink'
				| 'bold'
				| 'italic'
				| 'strike'
				| 'code'
				| 'codeblock'
				| 'heading'
				| 'bullet'
				| 'callout'
				| 'todo'
				| 'done'
				| 'plain';
			text: string;
	  };

/** Which menu opens after `[[` or `#`: notes, every `#` suggestion, or only issues and tasks. */
export type PickerKind = 'note' | 'tag' | 'entity';

/** A variable a calc example uses, and the line that defines it when the note doesn't. */
export interface CalcNeed {
	name: string;
	line: string;
}

export type GuideInsert =
	/** At the cursor; `spaced`: not glued to the word before. */
	| { type: 'inline'; text: string; spaced?: boolean }
	| { type: 'picker'; picker: PickerKind }
	/** Into a calc block; `addends` come along when there is nothing above to add up. */
	| { type: 'calc'; line: string; needs: CalcNeed[]; addends: string[] }
	/** On its own lines; `list` items stack with the ones around them. */
	| { type: 'block'; text: string; list?: boolean };

export interface GuideExample {
	/** The source as typed. */
	input: string;
	result: GuideResult;
	help?: string;
	/** Absent: explains something, can't be inserted. */
	insert?: GuideInsert;
}

export interface GuideSection {
	id: GuideSectionId;
	title: string;
	/** The syntax or keys it covers, beside the closed section. */
	hint: string;
	examples: GuideExample[];
}

function calcExamples(): GuideExample[] {
	const rows = ['rent = 8 500', '25% of rent', 'rent + 10%', 'sum', '$5 * 3 // coffee', 'rnt * 2'];
	const [results] = evaluateBlocks([rows]);
	const rent: CalcNeed = { name: 'rent', line: rows[0] };
	const example = (i: number, help?: string, needs: CalcNeed[] = [], addends: string[] = []): GuideExample => ({
		input: rows[i],
		result: { kind: 'value', text: results[i].text },
		help,
		insert: { type: 'calc', line: rows[i], needs, addends }
	});
	return [
		example(0, 'Name a value, use it anywhere below'),
		example(1, undefined, [rent]),
		example(2, 'Adds 10% on top', [rent]),
		example(3, 'Adds the lines above, up to a blank line', [rent], [rows[1], rows[2]]),
		example(4, 'Currency is ignored, // is a comment'),
		// The last row's error explains itself; there is nothing to insert.
		{
			input: results[5].text,
			result: { kind: 'error', text: results[5].text },
			help: 'That name isn’t defined above. Check the spelling.'
		}
	];
}

const inline = (input: string, result: GuideResult, help?: string, spaced?: boolean): GuideExample => ({
	input,
	result,
	help,
	insert: { type: 'inline', text: input, spaced }
});

const block = (input: string, result: GuideResult, help?: string, list?: boolean): GuideExample => ({
	input,
	result,
	help,
	insert: { type: 'block', text: input, list }
});

const picker = (input: string, kind: PickerKind, result: GuideResult, help: string): GuideExample => ({
	input,
	result,
	help,
	insert: { type: 'picker', picker: kind }
});

const shortcut = (keys: string, does: string): GuideExample => ({ input: keys, result: { kind: 'plain', text: does } });

// The examples the `/` menu previews show too.
const noteLink = picker('[[', 'note', { kind: 'note', text: 'Electricity contract' }, 'Link a note: pick it by title');
const tag = picker('#home', 'tag', { kind: 'tag', text: '#home' }, 'Tag a note, then search #home to find it');
const issueLink = picker('#', 'entity', { kind: 'chip', text: 'Compare grid fees' }, 'Link an issue or task by its title');
const table = block('| Item | Cost |\n| --- | --- |\n| Rent | 8 500 |', {
	kind: 'table',
	rows: [
		['Item', 'Cost'],
		['Rent', '8 500']
	]
});
const todo = block('- [ ] Call the landlord', { kind: 'todo', text: 'Call the landlord' }, 'Click the box to tick it off', true);
const done = block('- [x] Pay the rent', { kind: 'done', text: 'Pay the rent' }, undefined, true);
const callout = block(
	'> [!note]\n> Worth knowing',
	{ kind: 'callout', text: 'Worth knowing' },
	'Also tip, warning and more. Without [!note] it is a quote'
);
const jsBlock = block('```js\nconst vat = 0.25\n```', { kind: 'codeblock', text: 'const vat = 0.25' }, 'Name the language to color it');
const todayDate = (today: string) => inline(today, { kind: 'plain', text: today }, 'Today’s date', true);

/** Every section, in panel order. `now` dates the "today" example. */
export function guideSections(now: Date): GuideSection[] {
	const today = formatLocalDate(now);
	return [
		{ id: 'calc', title: 'Calculations', hint: '```calc', examples: calcExamples() },
		{
			id: 'links',
			title: 'Links and tags',
			hint: '[[  #',
			examples: [
				noteLink,
				tag,
				issueLink,
				inline('[site](https://example.com)', { kind: 'weblink', text: 'site' }, 'A web link, opened from the read view')
			]
		},
		{
			id: 'blocks',
			title: 'Tables, tasks and dates',
			hint: '/',
			examples: [table, todo, done, todayDate(today)]
		},
		{
			id: 'text',
			title: 'Text formatting',
			hint: '**  #  >',
			examples: [
				inline('**important**', { kind: 'bold', text: 'important' }),
				inline('*maybe*', { kind: 'italic', text: 'maybe' }),
				inline('~~old price~~', { kind: 'strike', text: 'old price' }),
				block('## January', { kind: 'heading', text: 'January' }, 'One # to six, biggest first'),
				block('- Milk', { kind: 'bullet', text: 'Milk' }, 'Enter continues the list', true),
				callout
			]
		},
		{
			id: 'code',
			title: 'Code and JSON',
			hint: '```',
			examples: [
				inline('`npm test`', { kind: 'code', text: 'npm test' }),
				jsBlock,
				block(
					'```json\n{"vat": 0.25}\n```',
					{ kind: 'codeblock', text: '{"vat": 0.25}' },
					'Comments are fine. With the cursor inside: Format and Minify'
				)
			]
		},
		{
			id: 'shortcuts',
			title: 'Shortcuts',
			hint: '⌘E  ⌘N  ⌘F',
			examples: [
				shortcut('⌘N', 'New note'),
				shortcut('⌘F', 'Search notes'),
				shortcut('⌘E', 'Read or edit'),
				shortcut('⇧⌘H', 'Show or hide this guide'),
				shortcut('⌘-click', 'Follow a link or tag'),
				shortcut('⇧⌥F', 'Format JSON')
			]
		}
	];
}

/** What the `/` menu shows beside the selected item. */
export interface SlashPreview {
	/** One line on what it does. */
	about: string;
	/** The rendered example. */
	results: GuideResult[];
	/** A line under the example. */
	footer?: string;
}

function calcResult(): GuideResult {
	const sources = ['rent = 8 500', 'power = 640,50', 'food = 4 200 kr', 'sum'];
	const [results] = evaluateBlocks([sources]);
	return {
		kind: 'calc',
		rows: sources.map((source, i) => ({ source, text: results[i].text, sum: results[i].kind === 'sum' }))
	};
}

/** Every `/` item's preview. `now` dates the "today" example. */
export function slashPreviews(now: Date): Record<SlashItem['id'], SlashPreview> {
	return {
		table: { about: 'Rows and columns. Tab jumps to the next cell as you fill it in.', results: [table.result] },
		code: { about: 'Text kept as typed. Name the language after ``` to color it.', results: [jsBlock.result] },
		calc: {
			about: 'Type sums, see results on the right. Names work across the whole note.',
			results: [calcResult()],
			footer: 'Click a result to copy it.'
		},
		task: { about: 'Checkboxes you can tick off. Enter adds the next one.', results: [todo.result, done.result] },
		callout: {
			about: 'A box that stands out. Also tip, important, warning and caution.',
			results: [callout.result]
		},
		date: { about: 'Writes today’s date.', results: [todayDate(formatLocalDate(now)).result] },
		note: { about: 'Pick a note by its title, or create one. ⌘-click follows the link.', results: [noteLink.result] },
		tag: { about: 'Tag the note, then search for the tag to find it.', results: [tag.result] },
		entity: { about: 'Pick an issue or task by its title. It shows as a chip.', results: [issueLink.result] }
	};
}
