// The `#` menu's trigger, typed or started by the app. Typing opens it from the first tag
// character, so headings are never in the way; a `#` the app inserted to start the picker
// (notes guide) opens at once, optionally for issues and tasks only. Needs no DOM.
import { MapMode, StateEffect, StateField, type EditorState } from '@codemirror/state';
import { filterTagOptions, isTagChar, tagTrigger, type TagOption } from '#lib/note-links.js';

interface TagPicker {
	/** Offset of the `#`. */
	from: number;
	/** Offer only issues and tasks. */
	entities: boolean;
}

export const setTagPicker = StateEffect.define<TagPicker>();

/** Lives while the cursor stays in the tag being typed; a bare `#` typed by hand never has one. */
export const tagPickerField = StateField.define<TagPicker | null>({
	create: () => null,
	update(value, tr) {
		for (const effect of tr.effects) if (effect.is(setTagPicker)) return effect.value;
		if (!value || (!tr.docChanged && !tr.selection)) return value;
		const from = tr.changes.mapPos(value.from, 1, MapMode.TrackAfter);
		if (from === null) return null; // the `#` was deleted
		const typed = tr.state.sliceDoc(from, tr.state.selection.main.head);
		return typed.startsWith('#') && [...typed.slice(1)].every(isTagChar) ? { ...value, from } : null;
	}
});

/** Where the `#` menu's tag starts (a document offset) and what it offers; null: no menu. */
export function tagMenu(state: EditorState, pos: number): (TagPicker & { query: string }) | null {
	const line = state.doc.lineAt(pos);
	const started = state.field(tagPickerField, false);
	if (started && started.from >= line.from && started.from < pos) {
		return { ...started, query: state.sliceDoc(started.from + 1, pos) };
	}
	const typed = tagTrigger(line.text.slice(0, pos - line.from));
	return typed && { from: line.from + typed.from, query: typed.query, entities: false };
}

/** The menu's rows, best match first. */
export function tagMenuOptions<T extends TagOption>(options: T[], query: string, entities: boolean): T[] {
	return filterTagOptions(entities ? options.filter((o) => o.kind === 'issue' || o.kind === 'task') : options, query);
}
