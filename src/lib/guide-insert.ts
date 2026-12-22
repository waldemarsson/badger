// Where the cursor is, as a notes guide section, and where an example from
// src/lib/guide.ts lands in the note. An insert is always one added span: nothing is ever
// replaced. Needs no DOM (testable under node:test).
import type { Text } from '@codemirror/state';
import type { SyntaxNode, Tree } from '@lezer/common';
import { calcBlocks, evaluateBlocks, type CalcBlock } from '#lib/calc.js';
import { parseFrontmatter } from '#lib/frontmatter.js';
import type { GuideInsert, GuideSectionId, PickerKind } from '#lib/guide.js';
import { extractRefs, isTagChar } from '#lib/note-links.js';

type CalcInsert = Extract<GuideInsert, { type: 'calc' }>;

/** The calc block whose lines, fences included, hold `pos`. */
function calcBlockAt(blocks: CalcBlock[], doc: Text, pos: number): CalcBlock | undefined {
	const n = doc.lineAt(pos).number;
	return blocks.find((b) => doc.lineAt(b.from).number <= n && n <= doc.lineAt(b.to).number);
}

/** The outermost of `names` among the nodes covering `pos`'s line. */
function nodeOnLine(doc: Text, tree: Tree, pos: number, names: ReadonlySet<string>): SyntaxNode | null {
	const line = doc.lineAt(pos);
	let found: SyntaxNode | null = null;
	tree.iterate({
		from: line.from,
		to: line.to,
		enter(ref) {
			if (found) return false;
			if (!names.has(ref.name)) return;
			if (doc.lineAt(ref.from).number <= line.number && line.number <= doc.lineAt(ref.to).number) found = ref.node;
			return false;
		}
	});
	return found;
}

// ── Section ───────────────────────────────────────────────────────────────────

const codeBlockNodes = new Set(['FencedCode', 'CodeBlock']);
const tableNodes = new Set(['Table', 'Task']);
const linkNodes = new Set(['Link', 'Autolink', 'URL']);
const DATE = /\d{4}-\d{2}-\d{2}/g;

/** The guide section that explains what `pos` is in; plain text is text formatting. */
export function sectionAt(doc: Text, tree: Tree, pos: number): GuideSectionId {
	if (calcBlockAt(calcBlocks(tree, doc), doc, pos)) return 'calc';
	if (nodeOnLine(doc, tree, pos, codeBlockNodes)) return 'code';

	const line = doc.lineAt(pos);
	const refs = extractRefs(doc.toString(), tree, [{ from: line.from, to: line.to }]);
	if (refs.some((r) => r.from <= pos && pos <= r.to)) return 'links';
	for (const side of [-1, 1] as const) {
		for (let node: SyntaxNode | null = tree.resolve(pos, side); node; node = node.parent) {
			if (node.name === 'InlineCode') return 'code';
			if (linkNodes.has(node.name) && (node.name !== 'Link' || node.getChild('URL'))) return 'links';
		}
	}

	if (nodeOnLine(doc, tree, pos, tableNodes)) return 'blocks';
	const col = pos - line.from;
	if ([...line.text.matchAll(DATE)].some((m) => m.index <= col && col <= m.index + m[0].length)) return 'blocks';
	return 'text';
}

// ── Insertion ─────────────────────────────────────────────────────────────────

export interface GuidePlan {
	/** Where the new text goes. */
	from: number;
	insert: string;
	/** The cursor afterwards. */
	cursor: number;
	/** Open this menu on the `[[` or `#` before the cursor. */
	picker?: PickerKind;
}

/** Nothing can be put inside these: an own-line insert goes after them. */
const closedBlocks = new Set(['FencedCode', 'CodeBlock', 'Table', 'Blockquote', 'HTMLBlock', 'CommentBlock']);
const LIST_ITEM = /^\s*(?:[-*+]|\d+[.)])(?:\s|$)/;

/** The closing fence an unterminated top-level code block needs before anything follows it. */
function missingFence(doc: Text, node: SyntaxNode | null): string {
	if (node?.name !== 'FencedCode' || doc.sliceString(node.to).trim()) return '';
	const marks = node.getChildren('CodeMark');
	const open = doc.lineAt(marks[0].from);
	if (marks.length > 1 && doc.lineAt(marks[marks.length - 1].from).number > open.number) return '';
	const indent = doc.sliceString(open.from, marks[0].from);
	return indent.trim() ? '' : indent + doc.sliceString(marks[0].from, marks[0].to) + '\n';
}

/**
 * The frame for text on its own lines at `pos`: it goes on the cursor's line when that is
 * empty, else after it (after the whole table, code block, quote or frontmatter it is in),
 * with a blank line to neighbouring text so neither swallows the other.
 */
function ownLines(doc: Text, tree: Tree, pos: number, list = false) {
	const line = doc.lineAt(pos);
	const frontmatter = parseFrontmatter(doc.toString());
	const inFrontmatter = !!frontmatter && pos <= frontmatter.closeTo;
	const block = inFrontmatter ? null : nodeOnLine(doc, tree, pos, closedBlocks);
	const gap = (neighbour: string) => (neighbour.trim() && !(list && LIST_ITEM.test(neighbour)) ? '\n' : '');

	let after = line;
	let from = line.from;
	let head = '';
	let indent = '';
	if (!inFrontmatter && !block && !line.text.trim()) {
		if (line.number > 1) head = gap(doc.line(line.number - 1).text);
	} else {
		if (inFrontmatter) after = doc.lineAt(frontmatter.closeTo);
		else if (block) after = doc.lineAt(block.to);
		from = after.to;
		head = '\n' + missingFence(doc, block) + gap(after.text);
		// A list item after a nested one stays at its level.
		if (list && !block && LIST_ITEM.test(after.text)) indent = /^\s*/.exec(after.text)![0];
	}
	const tail = after.number < doc.lines ? gap(doc.line(after.number + 1).text) : '';
	return { from, head, tail, indent };
}

/** Is there a result above, in this block, that a `sum` added here would count? */
function hasAddend(earlier: string[][], above: string[]): boolean {
	const results = evaluateBlocks([...earlier, above]).at(-1)!;
	for (let i = above.length - 1; i >= 0; i--) {
		const { kind } = results[i];
		if (kind === 'value') return true;
		if (kind === 'blank' || kind === 'sum' || (kind === 'error' && /\bsum\b/.test(above[i]))) return false;
	}
	return false;
}

/**
 * The lines a calc example adds below `above` (this block's lines) and `earlier` (the
 * blocks before): its own, with whatever it needs to show its result.
 */
function calcLines(insert: CalcInsert, earlier: string[][], above: string[]): string[] {
	if (insert.addends.length && hasAddend(earlier, above)) return [insert.line];
	const defined = (name: string) => evaluateBlocks([...earlier, [...above, name]]).at(-1)!.at(-1)!.kind === 'value';
	const missing = insert.needs.filter((need) => !defined(need.name)).map((need) => need.line);
	return [...missing, ...insert.addends, insert.line];
}

const sources = (block: CalcBlock) => block.lines.map((l) => l.text);

/** Calc lines join the calc block the cursor is in; anywhere else they get a new one. */
function planCalc(doc: Text, tree: Tree, pos: number, insert: CalcInsert): GuidePlan {
	const blocks = calcBlocks(tree, doc);
	const block = calcBlockAt(blocks, doc, pos);
	if (!block) {
		const { from, head, tail } = ownLines(doc, tree, pos);
		const lines = calcLines(insert, blocks.filter((b) => b.from < from).map(sources), []);
		const body = '```calc\n' + lines.join('\n');
		return { from, insert: `${head}${body}\n\`\`\`${tail}`, cursor: from + head.length + body.length };
	}

	const line = doc.lineAt(pos);
	const open = doc.lineAt(block.from);
	// The fence's quote and list markers, as a following line writes them.
	const prefix = doc.sliceString(open.from, block.from).replace(/[^>\s]/g, ' ');
	// The content line under the cursor; on a fence, the block's start or end.
	let at = block.lines.findIndex((l) => l.from === line.from);
	const onBlank = at >= 0 && !block.lines[at].text.trim();
	if (at < 0 && line.number !== open.number) at = block.lines.length - 1;
	const above = block.lines.slice(0, onBlank ? at : at + 1).map((l) => l.text);
	const lines = calcLines(insert, blocks.slice(0, blocks.indexOf(block)).map(sources), above);

	const target = at < 0 ? open : doc.lineAt(block.lines[at].from);
	const text = onBlank
		? prefix.slice(target.length) + lines.join('\n' + prefix)
		: lines.map((l) => '\n' + prefix + l).join('');
	return { from: target.to, insert: text, cursor: target.to + text.length };
}

/** Where `insert` goes with the cursor at `pos`. */
export function planInsert(doc: Text, tree: Tree, pos: number, insert: GuideInsert): GuidePlan {
	if (insert.type === 'calc') return planCalc(doc, tree, pos, insert);
	if (insert.type === 'block') {
		const { from, head, tail, indent } = ownLines(doc, tree, pos, insert.list);
		const text = insert.text.replace(/^/gm, indent);
		// The cursor stays inside a fenced block: typing after the fence would break it.
		const end = text.length - (text.endsWith('\n```') ? 4 : 0);
		return { from, insert: head + text + tail, cursor: from + head.length + end };
	}

	const picker = insert.type === 'picker' ? insert.picker : undefined;
	const text = insert.type === 'inline' ? insert.text : picker === 'note' ? '[[' : '#';
	// Frontmatter is YAML: markdown goes below it.
	const frontmatter = parseFrontmatter(doc.toString());
	if (frontmatter && pos <= frontmatter.closeTo) {
		const { from, head, tail } = ownLines(doc, tree, pos);
		return { from, insert: head + text + tail, cursor: from + head.length + text.length, picker };
	}

	const before = doc.sliceString(Math.max(doc.lineAt(pos).from, pos - 1), pos);
	const after = String.fromCodePoint(doc.sliceString(pos, pos + 2).codePointAt(0) ?? 10);
	const hash = picker === 'tag' || picker === 'entity';
	// A date or `#` glued to a word doesn't read (or tag); `![[` and `\[[` aren't links.
	const spaced = hash || (insert.type === 'inline' && !!insert.spaced);
	const lead = (spaced ? !/^[\s(]?$/u.test(before) : picker === 'note' && /^[!\\[]$/.test(before)) ? ' ' : '';
	const trail = hash && isTagChar(after) ? ' ' : '';
	return { from: pos, insert: lead + text + trail, cursor: pos + lead.length + text.length, picker };
}
