// The note editor's `/` snippet menu, minus the UI: when `/` opens it, the snippets it
// offers (CodeMirror snippet syntax: `${name}` is a tab stop) and how they are inserted.
// Needs no DOM (testable under node:test); the menu itself is src/lib/editor/slash.ts.
import { snippet, type Completion } from '@codemirror/autocomplete';
import type { EditorState, Transaction } from '@codemirror/state';
import type { SyntaxNode, Tree } from '@lezer/common';
import type { PickerKind } from '#lib/guide.js';
import { isTagChar } from '#lib/note-links.js';

export interface SlashTrigger {
	/** Offset of the `/` in the text before the cursor. */
	from: number;
	/** What was typed after the `/` (filters the menu). */
	query: string;
}

export interface SlashItem {
	id: 'table' | 'code' | 'calc' | 'task' | 'callout' | 'date' | 'note' | 'tag' | 'entity';
	label: string;
	/** Short preview shown next to the label. */
	detail: string;
	/** Starts its own line (and a table also needs a blank line before it). */
	block: boolean;
	/** Opened on the `[[` or `#` once it is inserted. */
	picker?: PickerKind;
	template: (now: Date) => string;
}

/** True when `text` ends inside an inline code span (open backtick run, maybe unclosed). */
export function insideInlineCode(text: string): boolean {
	let open = 0;
	for (let i = 0; i < text.length; ) {
		const ch = text[i];
		if (ch === '\\' && !open) {
			i += 2; // escaped character, e.g. \`
			continue;
		}
		if (ch !== '`') {
			i++;
			continue;
		}
		let run = 0;
		while (text[i] === '`') {
			run++;
			i++;
		}
		if (!open) open = run;
		else if (run === open) open = 0;
	}
	return open > 0;
}

/**
 * Should the menu open for the text before the cursor on its line? Only for a `/` at the
 * line start or after whitespace, followed by letters/digits, outside inline code — so
 * never inside words, URLs or paths like `a/b`.
 */
export function slashTrigger(lineBefore: string): SlashTrigger | null {
	const match = /(^|\s)\/([\p{L}\p{N}]*)$/u.exec(lineBefore);
	if (!match) return null;
	const from = match.index + match[1].length;
	if (insideInlineCode(lineBefore.slice(0, from))) return null;
	return { from, query: match[2] };
}

const codeNodes = new Set(['FencedCode', 'CodeBlock', 'InlineCode', 'CodeText', 'CodeInfo', 'CodeMark']);

/** True when the markdown syntax tree has code (fenced, indented or inline) at `pos`. */
export function isCodeAt(tree: Tree, pos: number): boolean {
	for (let node: SyntaxNode | null = tree.resolve(pos, 1); node; node = node.parent) {
		if (codeNodes.has(node.name)) return true;
	}
	return false;
}

const tableRowNodes = new Set(['TableHeader', 'TableRow', 'TableDelimiter']);

/** Items offered at `pos`: in a raw table row only inline ones, since a block breaks the row. */
export function slashItemsAt(tree: Tree, pos: number): SlashItem[] {
	for (let node: SyntaxNode | null = tree.resolve(pos, 1); node; node = node.parent) {
		if (tableRowNodes.has(node.name)) return SLASH_ITEMS.filter((item) => !item.block);
	}
	return SLASH_ITEMS;
}

/** `YYYY-MM-DD` in local time. */
export function formatLocalDate(date: Date): string {
	const pad = (n: number, width = 2) => String(n).padStart(width, '0');
	return `${pad(date.getFullYear(), 4)}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

const tableTemplate = [
	'| ${Column 1} | ${Column 2} | ${Column 3} |',
	'| --- | --- | --- |',
	'| ${} | ${} | ${} |',
	'| ${} | ${} | ${} |',
	'',
	'${}'
].join('\n');

export const SLASH_ITEMS: SlashItem[] = [
	{ id: 'table', label: 'Table', detail: '3 × 3', block: true, template: () => tableTemplate },
	{ id: 'code', label: 'Code block', detail: '```', block: true, template: () => '```${}\n${}\n```' },
	{ id: 'calc', label: 'Calculation', detail: '```calc', block: true, template: () => '```calc\n${}\n```' },
	{ id: 'task', label: 'Task list', detail: '- [ ]', block: true, template: () => '- [ ] ${}' },
	{ id: 'callout', label: 'Callout', detail: '> [!note]', block: true, template: () => '> [!note]\n> ${}' },
	{
		id: 'date',
		label: "Today's date",
		detail: 'YYYY-MM-DD',
		block: false,
		template: (now) => `${formatLocalDate(now)}\${}`
	},
	{ id: 'note', label: 'Link to a note', detail: '[[', block: false, picker: 'note', template: () => '[[${}' },
	{ id: 'tag', label: 'Tag', detail: '#', block: false, picker: 'tag', template: () => '#${}' },
	{ id: 'entity', label: 'Link an issue or task', detail: '#', block: false, picker: 'entity', template: () => '#${}' }
];

/** A line's leading indentation and list, task and quote markers (`- `, `1. `, `- [ ] `, `> `). */
const containerLead = /^\s*(?:(?:[-*+]|\d+[.)])\s+(?:\[[ xX]\]\s+)?|>\s?)*/;
/** Text that is only those. */
const containerPrefix = new RegExp(`${containerLead.source}$`);

const quoteDepth = (line: string) => (containerLead.exec(line)?.[0].split('>').length ?? 1) - 1;

/**
 * A callout is two quote lines, and only a quote's first line can hold the marker. The
 * second line repeats the containers of the first (quote markers, list markers as spaces;
 * snippet() adds the line's own indentation), and a quote just above, which would take
 * the marker in as its own text, is closed with an empty line.
 */
function calloutInsertion(template: string, before: string, prevLine: string | null) {
	const lead = containerLead.exec(before)?.[0] ?? '';
	const markersOnly = lead === before;
	// A checkbox is item text, where `>` can't start a quote: drop it, keep the list item.
	const checkbox = markersOnly ? (/\[[ xX]\]\s+$/.exec(lead)?.[0].length ?? 0) : 0;
	const containers = lead.replace(/\[[ xX]\]\s+/g, '');
	const indent = before.length - before.trimStart().length;
	const next = containers.replace(/[-*+]|\d+[.)]/g, (m) => ' '.repeat(m.length)).slice(indent);
	const startsList = /[-*+]|\d/.test(containers); // a new item ends the quote above
	const newLine = !markersOnly || (!startsList && quoteDepth(prevLine ?? '') > quoteDepth(before));
	const lines = template.replace('\n', `\n${next}`);
	return {
		deleteBefore: markersOnly ? checkbox : before.length - before.trimEnd().length,
		template: newLine ? `\n${next}${lines}` : lines
	};
}

/**
 * The snippet that replaces `/query`, and how many characters before the `/` to remove.
 * `before` is the line's text before the `/`; `prevLine` the previous line (null on the first).
 * After list/quote markers only, one-line items stay in that list item or quote (a task
 * replaces the bullet); a table or code block replaces the empty item's markers, keeping
 * its indentation, since snippet() gives every following line the line's indentation.
 * Block items after other text start on a new line; a table also needs a blank line
 * before it, or markdown reads it as part of the paragraph above. For a callout, see
 * calloutInsertion.
 */
export function slashInsertion(
	item: SlashItem,
	before: string,
	prevLine: string | null,
	now: Date
): { deleteBefore: number; template: string } {
	const template = item.template(now);
	if (!item.block) return { deleteBefore: 0, template };
	if (item.id === 'callout') return calloutInsertion(template, before, prevLine);
	const multiline = item.id === 'table' || item.id === 'code' || item.id === 'calc';
	if (before.trim() && containerPrefix.test(before)) {
		// Only list/quote markers before the `/`. A one-line item stays in that list item or
		// quote; a table or code block can't, so it replaces the (empty) item.
		// Keep the indentation: snippet() indents every following line with it.
		if (multiline) {
			const blank = item.id === 'table' && !!prevLine?.trim();
			const indent = before.length - before.trimStart().length;
			return { deleteBefore: before.length - indent, template: (blank ? '\n' : '') + template };
		}
		if (item.id !== 'task') return { deleteBefore: 0, template };
		const bullet = /[-*+]\s+(?:\[[ xX]\]\s+)?$/.exec(before);
		if (bullet) return { deleteBefore: bullet[0].length, template }; // replace the bullet
		const task = /\d+[.)]\s+(\[[ xX]\]\s+)?$/.exec(before);
		if (task) return { deleteBefore: task[1]?.length ?? 0, template: '[ ] ${}' }; // keep the number
		return { deleteBefore: 0, template };
	}
	if (before.trim()) {
		const trailing = before.length - before.trimEnd().length;
		return { deleteBefore: trailing, template: (item.id === 'table' ? '\n\n' : '\n') + template };
	}
	if (item.id === 'table' && prevLine?.trim()) return { deleteBefore: 0, template: '\n' + template };
	return { deleteBefore: 0, template };
}

/** What snippet() needs: an EditorView, or a test stand-in. */
export interface SnippetTarget {
	state: EditorState;
	dispatch: (tr: Transaction) => void;
}

/** Replaces `/query` (the `/` at `slash`, the query ending at `to`) with `item`'s snippet. */
export function applySlashItem(
	target: SnippetTarget,
	item: SlashItem,
	slash: number,
	to: number,
	now: Date,
	completion: Completion | null = null
): void {
	const { doc } = target.state;
	const line = doc.lineAt(slash);
	const before = doc.sliceString(line.from, slash);
	const prevLine = line.number > 1 ? doc.line(line.number - 1).text : null;
	const { deleteBefore, template } = slashInsertion(item, before, prevLine, now);
	// A `#` typed before a word would take it as the tag: keep them apart.
	const after = String.fromCodePoint(doc.sliceString(to, to + 2).codePointAt(0) ?? 10);
	const apart = template.startsWith('#') && isTagChar(after) ? ' ' : '';
	snippet(template + apart)(target, completion, slash - deleteBefore, to);
}
