// State behind parts of the Notes page: search, the folders left open, linked mentions, the
// read view and the guide. The page creates one of each during its init (some use effects)
// and keeps what they share: the open note, the save queue and the selection order.
/* eslint-disable svelte/prefer-svelte-reactivity -- it flags every Set and Date in an exported class; none here is mutated */
import { tick } from 'svelte';
import { invoke } from '@tauri-apps/api/core';
import { linkData, type LinkData } from '#lib/editor/links.js';
import type { FolderTree } from '#lib/folders.js';
import { sameIds } from '#lib/folders.js';
import { guideSections, type GuideSectionId } from '#lib/guide.js';
import { splitSearchQuery } from '#lib/note-links.js';
import { plainRows, searchRows } from '#lib/notes.js';
import { HYBRID_DEBOUNCE_MS, qualifiesForSemantic, semanticHintVisible, semanticReady, shouldApply, type SearchResponse } from '#lib/semantic.js';
import { semantic } from '#lib/semantic-state.svelte.js';
import { clock } from '#lib/tasks-state.svelte.js';
import type { Backlink, LinkTargets, NoteHit, NoteKind, NoteSummary, RenderMode, TagSuggestion } from '#lib/types.js';

// ── Search ────────────────────────────────────────────────────────────────────

/**
 * Search runs in Rust on query change only, so editing a note never drops it from the
 * results. Hits are resolved against `notes`, which edits keep current. Keyword results
 * show at once; with semantic search ready, hybrid results (keyword + related notes)
 * replace them after a pause in typing.
 */
export class NoteSearch {
	query = $state('');
	error = $state('');
	#hits = $state<NoteHit[]>([]);
	#hitsFor = $state(''); // the query `#hits` answer; differs while a search is in flight
	#seq = 0;
	#shown: SearchResponse | null = null;
	readonly #notes: () => NoteSummary[];

	readonly term = $derived(this.query.trim());
	readonly #hybrid = $derived(semanticReady(semantic.status));
	/** Offer semantic search under results when it is off (or broken) and would apply. */
	readonly showSemanticHint = $derived(
		semanticHintVisible(semantic.status) && qualifiesForSemantic(splitSearchQuery(this.term).text)
	);
	readonly visible = $derived.by(() => (this.term ? searchRows(this.#notes(), this.#hits) : plainRows(this.#notes())));
	/** The `#tag` terms of the search, shown above the results. */
	readonly tagFilter = $derived(splitSearchQuery(this.term));
	readonly searching = $derived(this.term !== '' && this.#hitsFor !== this.term && !this.error);

	constructor(notes: () => NoteSummary[]) {
		this.#notes = notes;
		$effect(() => this.#run(this.term, this.#hybrid));
	}

	#run(term: string, hybrid: boolean): (() => void) | undefined {
		const seq = ++this.#seq;
		if (!term) {
			this.error = '';
			return;
		}
		const apply = (rows: NoteHit[], response: SearchResponse) => {
			if (!shouldApply(this.#seq, this.#shown, response)) return;
			this.#shown = response;
			this.#hits = rows;
			this.#hitsFor = term;
			this.error = '';
		};
		invoke<NoteHit[]>('search_notes', { query: term, limit: null })
			.then((rows) => apply(rows, { seq, hybrid: false }))
			.catch((e) => {
				if (seq !== this.#seq) return;
				this.#hits = []; // don't show the previous query's rows under the error
				this.error = String(e);
			});
		if (!hybrid || !qualifiesForSemantic(splitSearchQuery(term).text)) return;
		const timer = setTimeout(() => {
			invoke<NoteHit[]>('search_notes', { query: term, limit: null, hybrid: true })
				.then((rows) => apply(rows, { seq, hybrid: true }))
				.catch(() => {}); // the keyword results stay
		}, HYBRID_DEBOUNCE_MS);
		return () => clearTimeout(timer);
	}
}

// ── Open folders ──────────────────────────────────────────────────────────────

const EXPANDED_SAVE_MS = 500;

/** Which folders are open in the tree, stored in app_settings shortly after a change. */
export class ExpandedFolders {
	ids = $state<ReadonlySet<number>>(new Set());
	#stored: number[] = []; // what app_settings holds; writes are skipped when unchanged
	#ready = false; // get_expanded_folders settled: no write may clobber the stored set before
	#timer: ReturnType<typeof setTimeout> | undefined;
	/** The loaded tree, or null before the first load (nothing is written then). */
	readonly #tree: () => FolderTree | null;

	constructor(tree: () => FolderTree | null) {
		this.#tree = tree;
	}

	async load(): Promise<void> {
		try {
			const ids = await invoke<number[]>('get_expanded_folders');
			this.#stored = ids;
			this.ids = new Set([...ids, ...this.ids]); // keep folders opened meanwhile
		} catch {
			// Starts collapsed; the next toggle writes the set again.
		}
		this.#ready = true;
		if (!sameIds(this.ids, this.#stored)) this.#scheduleSave(); // folders opened meanwhile
	}

	#scheduleSave(): void {
		clearTimeout(this.#timer);
		this.#timer = setTimeout(() => void this.#save(), EXPANDED_SAVE_MS);
	}

	set(ids: number[], open: boolean): void {
		const next = new Set(open ? [...this.ids, ...ids] : [...this.ids].filter((id) => !ids.includes(id)));
		if (sameIds(next, this.ids)) return;
		this.ids = next;
		this.#scheduleSave();
	}

	/** Rust deleted this folder and dropped it from the stored set. */
	drop(id: number): void {
		this.#stored = this.#stored.filter((x) => x !== id);
		this.set([id], false);
	}

	async #save(): Promise<void> {
		clearTimeout(this.#timer);
		this.#timer = undefined;
		const tree = this.#tree();
		if (!tree || !this.#ready) return; // load() schedules the write once it settles
		const ids = [...this.ids].filter((id) => tree.byId.has(id)).sort((a, b) => a - b);
		if (sameIds(ids, this.#stored)) return;
		const previous = this.#stored;
		this.#stored = ids;
		try {
			this.#stored = await invoke<number[]>('set_expanded_folders', { ids });
		} catch {
			this.#stored = previous; // best effort: the next change retries
		}
	}

	/** Leaving the page: writes a change still waiting for the timer. */
	flush(): void {
		if (this.#timer !== undefined) void this.#save();
	}
}

// ── Link targets ──────────────────────────────────────────────────────────────

export class NoteLinkTargets {
	#seq = 0;

	/** Fetches what links resolve to and the `#` suggestions; only the latest call applies. */
	async load(apply: (data: LinkData) => void): Promise<void> {
		const seq = ++this.#seq;
		try {
			const [targets, suggestions] = await Promise.all([
				invoke<LinkTargets>('get_link_targets'),
				invoke<TagSuggestion[]>('list_tag_suggestions')
			]);
			if (seq === this.#seq) apply(linkData(targets, suggestions));
		} catch {
			// Links keep their last resolution; the next note switch retries.
		}
	}
}

// ── Linked mentions ───────────────────────────────────────────────────────────

export class NoteBacklinksState {
	open = $state(false); // survives note switches, not page loads
	error = $state('');
	#loaded = $state<{ id: number; items: Backlink[] } | null>(null);
	#seq = 0;

	async load(id: number): Promise<void> {
		const seq = ++this.#seq;
		try {
			const items = await invoke<Backlink[]>('list_backlinks', { id });
			if (seq !== this.#seq) return;
			this.#loaded = { id, items };
			this.error = '';
		} catch (e) {
			if (seq !== this.#seq) return;
			this.#loaded = { id, items: [] };
			this.error = String(e);
		}
	}

	clear(): void {
		this.#seq++;
		this.#loaded = null;
	}

	/** The notes linking to `id`; null until they are loaded. */
	of(id: number): Backlink[] | null {
		return this.#loaded?.id === id ? this.#loaded.items : null;
	}
}

// ── Read view (⌘E) and copy as HTML ───────────────────────────────────────────

export class NoteReadView {
	reading = $state(false); // survives note switches, not page loads
	rendered = $state<{ id: number; html: string } | null>(null);
	renderError = $state('');
	error = $state(''); // copy or open-link failures
	copied = $state(false);
	#seq = 0;
	#copiedTimer: ReturnType<typeof setTimeout> | undefined;

	/** Renders a note's live text (unsaved edits included) for the read view. */
	async render(id: number, markdown: string): Promise<void> {
		const seq = ++this.#seq;
		this.renderError = '';
		try {
			const html = await invoke<string>('render_markdown', { markdown, mode: 'read' satisfies RenderMode });
			if (seq !== this.#seq) return; // switched notes or toggled meanwhile
			this.rendered = { id, html };
		} catch (e) {
			if (seq !== this.#seq) return;
			this.renderError = String(e);
		}
	}

	/** Drops the rendered note and any render in flight. */
	clear(): void {
		this.#seq++;
		this.rendered = null;
		this.renderError = '';
	}

	async copyHtml(markdown: string): Promise<void> {
		this.error = '';
		const html = invoke<string>('render_markdown', { markdown, mode: 'copy' satisfies RenderMode });
		html.catch(() => {}); // a failure surfaces through clipboard.write below
		try {
			// Promise-valued items keep WebKit's user-gesture check satisfied across the invoke.
			await navigator.clipboard.write([
				new ClipboardItem({
					'text/html': html.then((h) => new Blob([h], { type: 'text/html' })),
					'text/plain': new Blob([markdown], { type: 'text/plain' })
				})
			]);
		} catch {
			this.error = 'Copy failed.';
			return;
		}
		this.copied = true;
		clearTimeout(this.#copiedTimer);
		this.#copiedTimer = setTimeout(() => (this.copied = false), 2000);
	}

	destroy(): void {
		clearTimeout(this.#copiedTimer);
	}
}

// ── Notes guide (⇧⌘H) ─────────────────────────────────────────────────────────

/** Below this editor width the panel overlays the editor instead of pushing it (rem). */
const GUIDE_EDITOR_MIN = 30;
export const GUIDE_WIDTH = 21.875; // `.guide-panel` in app.css

export class NotesGuideState {
	open = $state(false); // survives note switches, not page loads
	paneWidth = $state(0);
	/** Bumped as the cursor moves, so `cursor` is read again. */
	cursorMoves = $state(0);
	/** The section last opened or clicked; it never follows the cursor. */
	#expanded = $state<GuideSectionId | null>(null);
	readonly #kind: () => NoteKind | undefined;
	readonly #cursorSection: () => GuideSectionId | null;

	readonly overlay = $derived(this.paneWidth < (GUIDE_WIDTH + GUIDE_EDITOR_MIN) * 16);
	/** With the panel beside a narrower editor, the header's dates would squeeze out the title. */
	readonly hidesDates = $derived(this.open && this.paneWidth < (GUIDE_WIDTH + 60) * 16);
	/** Rebuilt as the shared clock ticks: "today" stays today while the app runs for days. */
	readonly #all = $derived(this.open ? guideSections(new Date(clock.ms)) : []);
	/** JSON notes: only what works in them. */
	readonly sections = $derived.by(() =>
		this.#kind() === 'json' ? this.#all.filter((s) => s.id === 'code' || s.id === 'shortcuts') : this.#all
	);
	readonly cursor = $derived.by(() => {
		void this.cursorMoves;
		return this.open ? this.#cursorSection() : null;
	});
	/** A section a JSON note hides stays remembered; "Code and JSON" shows meanwhile. */
	readonly openSection = $derived(
		this.#expanded === null || this.sections.some((s) => s.id === this.#expanded) ? this.#expanded : 'code'
	);

	/** `cursorSection`: what the cursor is in; null while no note is being edited. */
	constructor(kind: () => NoteKind | undefined, cursorSection: () => GuideSectionId | null) {
		this.#kind = kind;
		this.#cursorSection = cursorSection;
	}

	show(): void {
		this.open = true;
		this.#expanded = this.cursor ?? 'calc';
	}

	toggleSection(id: GuideSectionId): void {
		this.#expanded = this.openSection === id ? null : id;
	}
}

// ── Dialogs ───────────────────────────────────────────────────────────────────

/** A dialog about `target` (null: closed); closing gives focus back to where it was. */
export class DialogState<T> {
	target = $state<T | null>(null);
	#returnFocus: HTMLElement | null = null;

	open(target: T): void {
		this.#returnFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null;
		this.target = target;
	}

	async close(): Promise<void> {
		this.target = null;
		await tick();
		if (this.#returnFocus?.isConnected) this.#returnFocus.focus();
		this.#returnFocus = null;
	}
}
