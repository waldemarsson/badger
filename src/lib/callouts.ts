// Callouts (Obsidian and GitHub style): a quote whose first line starts with `[!type]`.
// Text after the marker is the title. Needs no DOM (testable under node:test). The read
// view's twin is src-tauri/src/callouts.rs; both pass tests/fixtures/callout-cases.json.
import type { Text } from '@codemirror/state';
import type { SyntaxNode } from '@lezer/common';

// Types with a style of their own; any other uses `note`. The class names are written out
// so Tailwind keeps their rules in app.css.
const styleClasses: Record<string, string> = {
	note: 'callout-note',
	tip: 'callout-tip',
	important: 'callout-important',
	warning: 'callout-warning',
	caution: 'callout-caution'
};

export interface Callout {
	/** The type's color and icon class (app.css). */
	className: string;
	/** The type's name, shown when there is no title. */
	label: string;
	/** `[!type]`, a fold sign and the spaces after it. */
	from: number;
	to: number;
	/** The rest of the marker line, as written. */
	title: string;
}

// `>`, one optional space and up to 3 more (4 are indented code), then the marker.
const marker = /^(>[ \t]? {0,3})(\[!([\p{Alphabetic}\p{N}_-]+)\][+-]?(?=[ \t]|$)[ \t]*)(.*)$/u;

/** The callout a `Blockquote` node opens, if its first line has a marker. */
export function calloutOf(doc: Text, quote: SyntaxNode): Callout | null {
	const match = marker.exec(doc.sliceString(quote.from, doc.lineAt(quote.from).to));
	if (!match) return null;
	// The marker starts a paragraph, or a setext heading (a `-` typed below it). Anything
	// else (a table) stays a quote.
	const block = quote.firstChild?.nextSibling?.name;
	if (!block || !(block === 'Paragraph' || block.startsWith('SetextHeading'))) return null;
	const [, prefix, written, type, title] = match;
	const name = type.toLowerCase();
	const from = quote.from + prefix.length;
	return {
		className: Object.hasOwn(styleClasses, name) ? styleClasses[name] : styleClasses.note,
		label: name.charAt(0).toUpperCase() + name.slice(1),
		from,
		to: from + written.length,
		title
	};
}
