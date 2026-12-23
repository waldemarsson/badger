// The `/` snippet menu with a preview beside the selected item, plus the `#` tag and `[[`
// wikilink sources from links.ts. Only these
// sources run (`override`), so there is no word or language completion anywhere. The menu's own keys (arrows, Enter, Esc) outrank the
// markdown keymap while it is open; snippet Tab/Shift-Tab outrank indentWithTab only while
// a snippet is active. The rules and insertion live in src/lib/slash-menu.ts.
import {
	autocompletion,
	completionStatus,
	currentCompletions,
	selectedCompletionIndex,
	setSelectedCompletion,
	type Completion,
	type CompletionContext,
	type CompletionResult
} from '@codemirror/autocomplete';
import { syntaxTree } from '@codemirror/language';
import { ViewPlugin, type EditorView, type Rect, type ViewUpdate } from '@codemirror/view';
import { mount, unmount } from 'svelte';
import SlashPreviewCard from '#lib/components/SlashPreview.svelte';
import { linkCompletionSources, linkKindBadge, openPicker } from '#lib/editor/links.js';
import { slashPreviews, type SlashPreview } from '#lib/guide.js';
import { tagPreselect, tagTrigger, wikilinkTrigger } from '#lib/note-links.js';
import { applySlashItem, isCodeAt, slashItemsAt, slashTrigger } from '#lib/slash-menu.js';
import { tagPickerField } from '#lib/tag-picker.js';

/** CodeMirror's side panel for the selected item, built only when one is selected. */
function previewInfo(name: string, preview: SlashPreview) {
	const dom = document.createElement('div');
	dom.className = 'flex min-h-0 flex-col';
	const card = mount(SlashPreviewCard, { target: dom, props: { name, preview } });
	return { dom, destroy: () => void unmount(card) };
}

/**
 * Where the preview goes: beside the menu on the side with room, else over the menu below or
 * above the selected row. CodeMirror's own placement does the same, but can push the latter
 * out of a short window; here it takes the roomier side and scrolls if that is still too low.
 */
function placePreview(view: EditorView, list: Rect, option: Rect, info: Rect, space: Rect) {
	const width = info.right - info.left;
	// The card's full height, also while it is capped.
	const height = view.dom.querySelector('.slash-preview')?.scrollHeight ?? info.bottom - info.top;
	const spaceLeft = list.left - space.left;
	const spaceRight = space.right - list.right;
	const left = spaceRight < Math.min(width, spaceLeft);
	const beside = left ? spaceLeft : spaceRight;
	if (width <= beside) {
		const top = Math.max(space.top, Math.min(option.top, space.bottom - height)) - list.top;
		return { style: `top: ${top}px; max-width: ${beside}px`, class: `cm-completionInfo-${left ? 'left' : 'right'}` };
	}
	const roomBelow = space.bottom - option.bottom;
	const roomAbove = option.top - space.top;
	const below = roomBelow >= height || roomBelow >= roomAbove;
	const edge = below ? `top: ${option.bottom - list.top}px` : `bottom: ${list.bottom - option.top}px`;
	const size = `max-width: ${space.right - list.left - 30}px; max-height: ${below ? roomBelow : roomAbove}px`;
	return { style: `${edge}; ${size}`, class: 'cm-completionInfo-right-narrow' };
}

function slashSource(context: CompletionContext): CompletionResult | null {
	const { state, pos } = context;
	const line = state.doc.lineAt(pos);
	const trigger = slashTrigger(line.text.slice(0, pos - line.from));
	if (!trigger) return null;
	const slash = line.from + trigger.from;
	const tree = syntaxTree(state);
	if (isCodeAt(tree, slash)) return null;

	const now = new Date();
	const previews = slashPreviews(now);
	const options: Completion[] = slashItemsAt(tree, slash).map((item, i) => ({
		label: item.label,
		detail: item.detail,
		boost: -i, // keep the menu order for an empty query
		info: () => previewInfo(item.label, previews[item.id]),
		// `from` is just after the `/`: the `/` is replaced too.
		apply: (view: EditorView, completion: Completion, from: number, to: number) => {
			applySlashItem(view, item, from - 1, to, new Date(), completion);
			if (item.picker) openPicker(view, item.picker);
		}
	}));
	return { from: slash + 1, options, validFor: /^[\p{L}\p{N}]*$/u };
}

/**
 * Nothing is preselected for a bare `/`, so Enter keeps its normal meaning (new line, list
 * continuation) and a line ending in ` /` stays as typed; arrows still select. Once a filter
 * is typed, the first match is preselected so Enter picks it. `#tag` and `[[` menus
 * preselect the first match (they only open on something that is clearly a tag or link),
 * except a `#tag` typed out exactly as the first match: Enter then ends the line.
 */
const preselect = ViewPlugin.define((view) => ({
	update(update: ViewUpdate) {
		const { state } = update;
		if (completionStatus(state) !== 'active') return;
		const options = currentCompletions(state);
		// Neither the text nor the options changed (e.g. arrow keys): leave the selection.
		if (!options.length || (!update.docChanged && options === currentCompletions(update.startState))) return;
		const head = state.selection.main.head;
		const line = state.doc.lineAt(head);
		const before = line.text.slice(0, head - line.from);
		const trigger = slashTrigger(before);
		const tag = trigger ? null : tagTrigger(before);
		// A picker started on a bare `#` preselects too.
		if (!trigger && !tag && !wikilinkTrigger(before) && !state.field(tagPickerField, false)) return;
		// Tag completion labels are the full `#tag`.
		const want = trigger
			? trigger.query
				? 0
				: -1
			: tag
				? tagPreselect(tag.query, options[0].label.slice(1))
				: 0;
		if ((selectedCompletionIndex(state) ?? -1) === want) return;
		// No dispatching inside an update.
		queueMicrotask(() => {
			if (view.state === state) view.dispatch({ effects: setSelectedCompletion(want) });
		});
	}
}));

export const slashMenu = [
	autocompletion({
		override: [slashSource, ...linkCompletionSources],
		icons: false,
		addToOptions: [linkKindBadge],
		closeOnBlur: true,
		selectOnOpen: false,
		positionInfo: placePreview
	}),
	preselect
];
