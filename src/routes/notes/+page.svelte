<script module lang="ts">
	/** The note open when the page was last left; reopened on return (this session only). */
	let lastOpenId: number | null = null;
</script>

<script lang="ts">
	import { invoke } from '@tauri-apps/api/core';
	import { beforeNavigate, goto } from '$app/navigation';
	import { page } from '$app/state';
	import { onMount, tick, untrack } from 'svelte';
	import { JSON_TOO_LARGE, moveNoteLocally, neighborAfterRemoval, noteSummary, overJsonLimit, sortNotes, upsertNote } from '#lib/notes.js';
	import type { JsonFormatMode } from '#lib/json-format.js';
	import { NoteSaveQueue } from '#lib/note-save-queue.js';
	import { registerFlushHandler } from '#lib/flush-guard.js';
	import type { LinkFollow } from '#lib/note-links.js';
	import { DialogState, ExpandedFolders, GUIDE_WIDTH, NoteBacklinksState, NoteLinkTargets, NoteReadView, NoteSearch, NotesGuideState } from '#lib/notes-page-state.svelte.js';
	import { canReloadBuffer } from '#lib/cloud-sync.js';
	import { inbound } from '#lib/cloud-sync-state.svelte.js';
	import {
		buildTree,
		folderChain,
		moveFolderLocally,
		noteNeighbour,
		type DragItem,
		type MovePlan
	} from '#lib/folders.js';
	import type { Folder, Note, NoteKind, NoteSummary, RenamedNote } from '#lib/types.js';
	import NoteBacklinks from '#lib/components/NoteBacklinks.svelte';
	import NoteEditor from '#lib/components/NoteEditor.svelte';
	import NoteEmptyState from '#lib/components/NoteEmptyState.svelte';
	import NoteHeader from '#lib/components/NoteHeader.svelte';
	import NoteInlineError from '#lib/components/NoteInlineError.svelte';
	import NoteJsonLimitAlert from '#lib/components/NoteJsonLimitAlert.svelte';
	import NoteListPane from '#lib/components/NoteListPane.svelte';
	import NoteMoveDialog from '#lib/components/NoteMoveDialog.svelte';
	import NoteReader from '#lib/components/NoteReader.svelte';
	import NoteSaveAlerts from '#lib/components/NoteSaveAlerts.svelte';
	import NoteTree from '#lib/components/NoteTree.svelte';
	import NotesGuide from '#lib/components/NotesGuide.svelte';
	import TaskRemindDialog from '#lib/components/TaskRemindDialog.svelte';
	import { formatWhen } from '#lib/tasks.js';
	import { showToast } from '#lib/palette-state.svelte.js';

	const NOT_FOUND = 'Note not found';

	let notes = $state<NoteSummary[]>([]);
	let folders = $state<Folder[]>([]);
	let loaded = $state(false);
	let loadError = $state('');
	let loadSeq = 0;

	let selectedId = $state<number | null>(null);
	let current = $state<Note | null>(null);
	let selectSeq = 0;

	let titleDraft = $state('');
	let titleError = $state('');
	let renaming: { id: number; title: string; done: Promise<boolean> } | null = null; // rename in flight
	let lastFailedTitle: string | null = null; // skip blur-retry of a title just rejected

	let confirmingDelete = $state(false); // the editor header's delete confirm (open note)
	let treeConfirmNoteId = $state<number | null>(null); // a tree row's delete confirm
	let actionError = $state('');
	let navError = $state('');

	let editor = $state<ReturnType<typeof NoteEditor>>();
	let reader = $state<ReturnType<typeof NoteReader>>();
	let header = $state<ReturnType<typeof NoteHeader>>();
	let listPane = $state<ReturnType<typeof NoteListPane>>();
	let layout = $state<HTMLElement>();
	let paneHeight = $state(560);

	// ── Autosave ──────────────────────────────────────────────────────────────────

	let queueVersion = $state(0);
	const queue = new NoteSaveQueue<NoteSummary>({
		save: (id, body) => invoke<NoteSummary>('update_note_body', { id, body }),
		onSaved: (id, summary) => {
			if (id === current?.id) openedOverLimit = false;
			applySummary(summary);
		},
		onChange: () => queueVersion++,
		// Over the JSON limit: resending the same text can't work; the next edit is tried.
		isPermanent: (e) => String(e) === JSON_TOO_LARGE
	});

	const saveStatus = $derived.by(() => {
		void queueVersion;
		return selectedId === null ? 'saved' : queue.status(selectedId);
	});
	const failedSaves = $derived.by(() => {
		void queueVersion;
		// The open note's JSON limit error shows with its own action (capError).
		return queue.failed().filter((f) => !(f.id === current?.id && current.kind === 'json' && f.error === JSON_TOO_LARGE));
	});

	function onBodyChange(id: number, body: string): void {
		navError = '';
		formatError = '';
		queue.edit(id, body);
	}

	function retrySaves(): void {
		navError = '';
		void queue.flush();
	}

	function titleOf(id: number): string {
		return notes.find((n) => n.id === id)?.title ?? 'a note';
	}

	// ── JSON notes: mode switch, Format / Minify, size limit ──────────────────────

	let formatError = $state(''); // "Invalid JSON: …" from Format, Minify or ⇧⌥F
	let kindError = $state(''); // a failed switch of the open note
	let openedOverLimit = $state(false); // the open JSON note was already over the limit (a restore)

	/** The open JSON note can't be saved: over the limit (shown with "Switch to Markdown"). */
	const capError = $derived.by(() => {
		void queueVersion;
		if (current?.kind !== 'json') return false;
		return openedOverLimit || queue.error(current.id) === JSON_TOO_LARGE;
	});

	/**
	 * Switches a note between markdown and JSON. The open note's text (unsaved edits too) is
	 * stored with the switch, so it can't fail on a separate save (a JSON note over the limit
	 * can always become markdown). The text itself never changes.
	 */
	async function setKind(id: number, kind: NoteKind): Promise<void> {
		const isOpen = current?.id === id;
		actionError = '';
		kindError = '';
		try {
			await queue.flush(); // a save in flight lands first; a failed one is carried below
			const body = current?.id === id ? (editor?.text() ?? null) : null;
			const summary = await invoke<NoteSummary>('set_note_kind', { id, kind, body });
			if (body !== null) queue.markSaved(id, body);
			applySummary(summary);
			if (current?.id === id) {
				editor?.setKind(summary.kind);
				formatError = '';
				if (summary.kind === 'markdown') openedOverLimit = false;
				if (view.reading && summary.kind === 'markdown') void renderCurrent();
			}
			void refreshLinks(); // its tags left the index or came back
		} catch (e) {
			if (isOpen) kindError = String(e);
			else actionError = String(e);
		}
	}

	function formatCurrent(mode: JsonFormatMode): void {
		formatError = editor?.format(mode) ?? '';
	}

	// ── Read view (⌘E) and copy as HTML ───────────────────────────────────────────

	const view = new NoteReadView();
	/** JSON notes have no read view: the editor shows while `reading` stays on for markdown notes. */
	const readView = $derived(view.reading && current?.kind === 'markdown');

	function renderCurrent(): Promise<void> {
		return current ? view.render(current.id, editor?.text() ?? '') : Promise.resolve();
	}

	async function toggleReading(): Promise<void> {
		if (!current || current.kind === 'json') return; // ⌘E does nothing in JSON notes
		if (header?.titleFocused()) await commitTitle(true);
		view.reading = !view.reading;
		if (view.reading) {
			await renderCurrent();
			await tick();
			if (view.reading) reader?.focus();
		} else {
			view.clear();
			await tick();
			editor?.focus();
		}
	}

	async function copyHtml(): Promise<void> {
		if (current) await view.copyHtml(editor?.text() ?? '');
	}

	// ── Notes guide (⇧⌘H) ─────────────────────────────────────────────────────────

	const guide = new NotesGuideState(
		() => current?.kind,
		() => (current && !readView ? (editor?.section() ?? null) : null)
	);

	/** Focus goes back to the note when it was in the panel. */
	async function closeGuide(): Promise<void> {
		const hadFocus = !!document.activeElement?.closest('.guide-panel');
		guide.open = false;
		if (!hadFocus) return;
		await tick();
		(readView ? reader : editor)?.focus();
	}

	function toggleGuide(): void {
		if (guide.open) void closeGuide();
		else guide.show();
	}

	/**
	 * Esc closes the panel unless something used it first: menus, snippet fields and inputs
	 * prevent the default. An open delete confirmation is cancelled first.
	 */
	function onGuideEscape(e: KeyboardEvent): void {
		if (!guide.open || e.defaultPrevented || e.isComposing || moveDialog.target || remindDialog.target) return;
		e.preventDefault();
		if (confirmingDelete || treeConfirmNoteId !== null) {
			confirmingDelete = false;
			treeConfirmNoteId = null;
			return;
		}
		void closeGuide();
	}

	// ── Links: tags, wikilinks, backlinks ─────────────────────────────────────────

	const linkTargets = new NoteLinkTargets();

	/** Refetches what wikilinks/chips resolve to and the `#` suggestions (redraws the editor). */
	function refreshLinks(): Promise<void> {
		return linkTargets.load((data) => editor?.setLinks(data));
	}

	const backlinks = new NoteBacklinksState();

	/** ⌘-click in the editor, click in the read view. */
	function follow(link: LinkFollow): void {
		if (link.kind === 'tag') {
			search.query = `#${link.tag}`;
			listPane?.scrollToTop();
			return;
		}
		const wanted = link.title.trim().toLowerCase();
		const id = notes.find((n) => n.title.toLowerCase() === wanted)?.id ?? link.id;
		if (id !== null) void select(id);
		else createChain = createChain.then(() => createTitled(link.title.trim()));
	}

	/** An unresolved wikilink was followed: create the note with that title and open it. */
	async function createTitled(title: string): Promise<void> {
		actionError = '';
		const folderId = current?.folder_id ?? null; // the linking note's folder
		try {
			const seq = ++selectSeq;
			await commitTitle(true);
			await queue.flush();
			const note = await invoke<Note>('create_note_titled', { title, folderId });
			notes = upsertNote(notes, noteSummary(note));
			if (seq !== selectSeq) return;
			view.reading = false; // a new note is for writing
			show(note);
			await tick();
			editor?.focus();
		} catch (e) {
			actionError = String(e);
		}
	}

	/**
	 * After a rename rewrote `[[Old]]` in these notes: drop their cached editor state and
	 * queue entries, so nothing restores the old text, and reload the open one if affected.
	 * The queue was flushed before the rename, so nothing unsaved is dropped.
	 */
	async function reloadRewritten(ids: number[]): Promise<void> {
		const openId = current && ids.includes(current.id) ? current.id : null;
		let fresh: Note | null = null;
		if (openId !== null) {
			try {
				fresh = await invoke<Note>('get_note', { id: openId });
			} catch (e) {
				actionError = `Couldn't reload this note after the rename: ${String(e)}`;
			}
		}
		for (const id of ids) {
			queue.forget(id);
			editor?.forget(id);
		}
		void load(); // their excerpts changed
		if (openId === null || current?.id !== openId) return;
		if (fresh) show(fresh);
		else showNothing();
	}

	// iCloud Sync changed notes or folders on another device.
	let seenSync = inbound.notes;
	$effect(() => {
		if (inbound.notes === seenSync) return;
		seenSync = inbound.notes;
		untrack(() => void reloadFromSync());
	});

	/**
	 * Reloads the list, and the open note unless its text or title has unsaved edits: those
	 * are kept, and their save (newer) then wins on every device.
	 */
	async function reloadFromSync(): Promise<void> {
		void load();
		const open = current;
		const untouched = () => current?.id === open?.id && canReloadBuffer(queue.status(open!.id)) && titleDraft === open!.title;
		if (!open || !untouched()) return;
		try {
			const fresh = await invoke<Note>('get_note', { id: open.id });
			if (!untouched()) return;
			if (fresh.body === editor?.text() && fresh.title === open.title && fresh.kind === open.kind) return;
			editor?.forget(open.id);
			show(fresh);
		} catch (e) {
			if (String(e) === NOT_FOUND && untouched()) showNothing();
		}
	}

	// ── List ──────────────────────────────────────────────────────────────────────

	const search = new NoteSearch(() => notes);
	const tree = $derived(buildTree(folders, notes));

	async function load(): Promise<void> {
		const seq = ++loadSeq;
		try {
			const [rows, folderRows] = await Promise.all([invoke<NoteSummary[]>('list_notes'), invoke<Folder[]>('list_folders')]);
			if (seq !== loadSeq) return;
			notes = sortNotes(rows);
			folders = folderRows;
			// A move or folder delete may have changed the open note's folder.
			const open = current && rows.find((n) => n.id === current?.id);
			if (current && open && open.folder_id !== current.folder_id) current = { ...current, folder_id: open.folder_id };
			loadError = '';
			loaded = true;
		} catch (e) {
			if (seq !== loadSeq) return;
			loadError = String(e);
		}
	}

	/** A save, rename or pin result: update the row, and the open note when it is this one. */
	function applySummary(result: NoteSummary): void {
		// While moves are queued, the list is ahead of Rust: a save or rename that finishes
		// meanwhile keeps the row's local place (the reload after the moves syncs it).
		const local = movesPending > 0 ? notes.find((n) => n.id === result.id) : undefined;
		const summary = local ? { ...result, folder_id: local.folder_id, position: local.position } : result;
		notes = upsertNote(notes, summary);
		if (current?.id === summary.id) {
			const { title, pinned, updated_at, folder_id, kind } = summary;
			current = { ...current, title, pinned, updated_at, folder_id, kind };
		}
	}

	// ── Folders ───────────────────────────────────────────────────────────────────

	const expandedFolders = new ExpandedFolders(() => (loaded ? tree : null));
	let currentFolderId = $state<number | null>(null); // new notes and folders go here (root: null)
	let renamingFolderId = $state<number | null>(null);

	/** The current folder, or root once it no longer exists. */
	const currentFolder = $derived(currentFolderId !== null && tree.byId.has(currentFolderId) ? currentFolderId : null);
	const currentFolderName = $derived(currentFolder === null ? null : (tree.byId.get(currentFolder)?.name ?? null));

	// The open note's ancestors always expand (once per note and folder chain, so collapsing
	// them by hand sticks until the note or its place changes).
	let revealed = '';
	$effect(() => {
		const chain = current ? folderChain(tree.byId, current.folder_id) : [];
		const key = `${current?.id}:${chain.join(',')}`;
		if (key === revealed) return;
		revealed = key;
		if (chain.length) untrack(() => expandedFolders.set(chain, true));
	});

	function toggleFolder(id: number): void {
		currentFolderId = id;
		expandedFolders.set([id], !expandedFolders.ids.has(id));
	}

	/** Creates "New folder" (Rust picks a free name) and opens it in rename mode. */
	async function createFolder(parentId: number | null): Promise<void> {
		actionError = '';
		search.query = ''; // the tree, not search hits, shows the new folder
		try {
			const folder = await invoke<Folder>('create_folder', { name: null, parentId });
			folders = [...folders.filter((f) => f.id !== folder.id), folder];
			if (parentId !== null) expandedFolders.set(folderChain(tree.byId, parentId), true);
			renamingFolderId = folder.id;
		} catch (e) {
			actionError = String(e);
		}
	}

	async function renameFolder(id: number, name: string): Promise<void> {
		const folder = await invoke<Folder>('rename_folder', { id, name });
		folders = folders.map((f) => (f.id === id ? folder : f));
	}

	/** Deletes a folder; Rust moves its notes and folders to its parent. */
	async function deleteFolder(id: number): Promise<void> {
		const parent = tree.byId.get(id)?.parent_id ?? null;
		actionError = '';
		try {
			await queue.flush(); // no save in flight can report a note's old folder afterwards
			await invoke('delete_folder', { id });
		} catch (e) {
			actionError = String(e);
			await load();
			return;
		}
		if (currentFolderId === id) currentFolderId = parent;
		expandedFolders.drop(id);
		await load();
	}

	// Moves persist one at a time (held ⌥↓ repeats faster than a round trip): each is
	// applied locally at once, so the next plan is computed from the moved tree, and its
	// command waits for the previous one. The reload runs once the queue is empty, so it
	// never undoes steps that are still queued.
	let moveChain: Promise<void> = Promise.resolve();
	let movesPending = 0;

	/**
	 * Drag and drop, ⌥↑/⌥↓ or Move to…: moves (and reorders) locally at once, then persists
	 * and reloads. `index` null is the default place: a note at the top of its pin group, a
	 * folder at the end. A failure shows above the tree; the reload restores the order.
	 */
	function moveItem(item: DragItem, { folderId, index }: MovePlan): Promise<void> {
		actionError = '';
		if (item.kind === 'note') {
			notes = moveNoteLocally(notes, item.id, folderId, index);
			if (current?.id === item.id && current.folder_id !== folderId) {
				current = { ...current, folder_id: folderId };
				currentFolderId = folderId;
			}
		} else {
			folders = moveFolderLocally(folders, item.id, folderId, index);
		}
		movesPending++;
		moveChain = moveChain.then(async () => {
			try {
				await queue.flush(); // a save in flight would report the note's old folder
				// The result isn't applied: queued steps already moved the list further; the
				// reload below brings the server's order.
				if (item.kind === 'note') await invoke<NoteSummary>('move_note', { id: item.id, folderId, index });
				else await invoke<Folder>('move_folder', { id: item.id, parentId: folderId, index });
			} catch (e) {
				actionError = String(e);
			}
			if (--movesPending === 0) await load();
		});
		return moveChain;
	}

	// "Move to…" picker (editor header for the open note, folder row actions for folders).
	const moveDialog = new DialogState<{ item: DragItem; name: string }>();
	// "Remind me…" (note row context menu).
	const remindDialog = new DialogState<{ id: number; title: string }>();

	function openMove(item: DragItem, name: string): void {
		moveDialog.open({ item, name });
	}

	function pickMove(folderId: number | null): void {
		const item = moveDialog.target?.item;
		void moveDialog.close();
		if (item) void moveItem(item, { folderId, index: null });
	}

	// ── Selection (lives in ?id=) ─────────────────────────────────────────────────

	function setUrl(id: number | null): void {
		const url = new URL(window.location.href);
		url.searchParams.delete('new');
		if (id === null) url.searchParams.delete('id');
		else url.searchParams.set('id', String(id));
		if (url.href === window.location.href) return;
		// Shallow + replace (replaceState): the URL tracks the selection without history entries.
		// eslint-disable-next-line svelte/no-navigation-without-resolve -- the current URL with another ?id=
		void goto(url, { replace: true, shallow: true }).catch(() => {});
	}

	function show(note: Note): void {
		queue.track(note.id, note.body);
		selectedId = note.id;
		lastOpenId = note.id;
		current = note;
		currentFolderId = note.folder_id; // opening a note makes its folder current
		titleDraft = note.title;
		titleError = ''; // switching away discards an invalid title
		lastFailedTitle = null;
		confirmingDelete = false;
		view.error = '';
		formatError = '';
		kindError = '';
		openedOverLimit = overJsonLimit(note.kind, note.body);
		editor?.open(note.id, note.body, note.kind);
		setUrl(note.id);
		if (view.reading && note.kind === 'markdown') void renderCurrent();
		void backlinks.load(note.id);
		void refreshLinks(); // other notes' tags and titles may have changed since
	}

	function showNothing(): void {
		selectedId = null;
		lastOpenId = null;
		current = null;
		titleDraft = '';
		titleError = '';
		confirmingDelete = false;
		view.error = '';
		formatError = '';
		kindError = '';
		openedOverLimit = false;
		view.clear();
		backlinks.clear();
		editor?.close();
		setUrl(null);
	}

	/** Flushes pending saves, then opens `id` (null: nothing). A missing note selects nothing. */
	async function select(id: number | null): Promise<void> {
		if (id === selectedId) return;
		const seq = ++selectSeq;
		await commitTitle(true); // an invalid title is discarded by the switch
		if (seq !== selectSeq) return;
		await queue.flush(); // failures stay dirty and keep retrying
		if (seq !== selectSeq) return;
		if (id === null) return showNothing();
		try {
			const note = await invoke<Note>('get_note', { id });
			if (seq !== selectSeq) return;
			show(note);
		} catch (e) {
			if (seq !== selectSeq) return;
			if (String(e) === NOT_FOUND) {
				notes = notes.filter((n) => n.id !== id);
				showNothing();
			} else {
				actionError = String(e);
			}
		}
	}

	// React to ?id= set from outside (palette "New note", deep links, scratchpad "Save as
	// note") while mounted. A note the list doesn't have yet was just created: reload it.
	let seenUrlId: string | null | undefined;
	$effect(() => {
		const raw = page.url.searchParams.get('id');
		if (raw === seenUrlId) return;
		seenUrlId = raw;
		const id = Number(raw);
		if (raw === null || !Number.isInteger(id) || id <= 0) return;
		untrack(() => {
			if (loaded && !notes.some((n) => n.id === id)) void load();
			void select(id);
		});
	});

	// ── Create ────────────────────────────────────────────────────────────────────

	// The palette's "New note" navigates to ?new=1; create here so the title gets focus.
	$effect(() => {
		if (page.url.searchParams.get('new') !== null) untrack(() => requestCreate());
	});

	let createChain: Promise<void> = Promise.resolve();

	/**
	 * Creates are serialized: each request makes exactly one note, in order. The folder is
	 * taken at request time, so a later folder switch doesn't redirect a queued create.
	 */
	function requestCreate(folderId: number | null = currentFolder): void {
		createChain = createChain.then(() => createNote(folderId));
	}

	/** Tree menu "New note here" (null: root): the folder becomes current, then a create. */
	function newNoteIn(folderId: number | null): void {
		currentFolderId = folderId;
		requestCreate(folderId);
	}

	async function createNote(folderId: number | null): Promise<void> {
		actionError = '';
		try {
			const seq = ++selectSeq;
			await commitTitle(true); // ⌘N while renaming keeps the rename; an invalid title is discarded
			await queue.flush();
			const note = await invoke<Note>('create_note', { folderId });
			notes = upsertNote(notes, noteSummary(note));
			search.query = '';
			if (seq === selectSeq) {
				view.reading = false; // a new note is for writing
				show(note);
			}
			await tick();
			header?.focusTitle();
		} catch (e) {
			actionError = String(e);
		}
	}

	function onWindowKeydown(e: KeyboardEvent): void {
		if (e.key === 'Escape' && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey) return onGuideEscape(e);
		if (e.metaKey && e.shiftKey && !e.ctrlKey && !e.altKey && e.code === 'KeyH') {
			e.preventDefault();
			if (!e.repeat) toggleGuide();
			return;
		}
		if (!e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
		if (e.code === 'KeyF') {
			e.preventDefault();
			listPane?.focusSearch();
			listPane?.selectSearch();
			return;
		}
		if (e.code === 'KeyE') {
			e.preventDefault();
			if (!e.repeat) void toggleReading();
			return;
		}
		if (e.code !== 'KeyN') return;
		e.preventDefault();
		if (e.repeat) return; // held down: one note per press
		requestCreate();
	}

	// ── Title ─────────────────────────────────────────────────────────────────────

	/** Renames the open note to the draft; true when the stored title now matches it. */
	async function commitTitle(fromBlur = false): Promise<boolean> {
		if (!current) return true;
		const id = current.id;
		const title = titleDraft.trim();
		if (title === current.title) {
			titleDraft = current.title;
			titleError = '';
			return true;
		}
		// The same rename already in flight (a row click blurs the title first): wait for it, so
		// callers (switching, quitting) don't move on before the write settles.
		if (renaming && renaming.id === id && renaming.title === title) return renaming.done;
		if (fromBlur && title === lastFailedTitle) return false;
		const done = rename(id, title);
		renaming = { id, title, done };
		void done.finally(() => {
			if (renaming?.done === done) renaming = null;
		});
		return done;
	}

	async function rename(id: number, title: string): Promise<boolean> {
		try {
			// The rename rewrites [[links]] in stored bodies: store every edit first.
			if (!(await queue.flush())) throw new Error("Your notes couldn't be saved, so the title wasn't changed");
			const { note: summary, rewritten_ids } = await invoke<RenamedNote>('rename_note', { id, title });
			applySummary(summary);
			if (current?.id === id) {
				titleDraft = summary.title;
				titleError = '';
				lastFailedTitle = null;
			}
			if (rewritten_ids.length) await reloadRewritten(rewritten_ids);
			void refreshLinks();
			if (current) void backlinks.load(current.id);
			return true;
		} catch (e) {
			if (current?.id === id) {
				titleError = e instanceof Error ? e.message : String(e);
				lastFailedTitle = title;
			}
			return false;
		}
	}

	async function onTitleKeydown(e: KeyboardEvent): Promise<void> {
		if (e.isComposing) return;
		if (e.key === 'Enter') {
			e.preventDefault();
			if (await commitTitle()) (readView ? reader : editor)?.focus();
		} else if (e.key === 'Escape' && current) {
			e.preventDefault();
			titleDraft = current.title;
			titleError = '';
			lastFailedTitle = null;
		}
	}

	// ── Pin / delete ──────────────────────────────────────────────────────────────

	async function togglePin(note: { id: number; pinned: boolean }): Promise<void> {
		actionError = '';
		try {
			applySummary(await invoke<NoteSummary>('set_note_pinned', { id: note.id, pinned: !note.pinned }));
		} catch (e) {
			actionError = String(e);
		}
	}

	async function deleteCurrent(): Promise<void> {
		if (!current) return;
		const id = current.id;
		const next = search.term ? neighborAfterRemoval(search.visible.map((r) => r.note.id), id) : noteNeighbour(tree, id);
		confirmingDelete = false;
		if (treeConfirmNoteId === id) treeConfirmNoteId = null;
		actionError = '';
		queue.pause(); // no autosave races the delete; the body stays dirty in case it fails
		try {
			await invoke('delete_note', { id });
		} catch (e) {
			if (String(e) !== NOT_FOUND) {
				actionError = String(e);
				void queue.flush(); // the note still exists: save what was pending
				void load();
				return;
			}
		}
		queue.forget(id); // a late save response is ignored
		editor?.forget(id);
		notes = notes.filter((n) => n.id !== id);
		void refreshLinks(); // links to it are unresolved now
		selectedId = null;
		current = null;
		if (next === null) showNothing();
		else await select(next);
	}

	/**
	 * Tree delete: the open note goes through `deleteCurrent`; any other note is deleted
	 * and dropped everywhere it is cached, so no save, banner or link points at it after.
	 */
	async function deleteNote(id: number): Promise<void> {
		if (current?.id === id) return deleteCurrent();
		if (treeConfirmNoteId === id) treeConfirmNoteId = null;
		actionError = '';
		try {
			await invoke('delete_note', { id });
		} catch (e) {
			if (String(e) !== NOT_FOUND) {
				actionError = String(e);
				void load();
				return;
			}
		}
		queue.forget(id); // stops retries of a failed save and clears its banner
		editor?.forget(id);
		notes = notes.filter((n) => n.id !== id);
		void refreshLinks(); // links to it are unresolved now
		if (current) void backlinks.load(current.id);
	}

	/** One delete confirm per note: the editor header's replaces a tree row's, and back. */
	function confirmDeleteCurrent(): void {
		confirmingDelete = true;
		if (treeConfirmNoteId === current?.id) treeConfirmNoteId = null;
	}

	function setTreeConfirm(id: number | null): void {
		treeConfirmNoteId = id;
		if (id !== null && id === current?.id) confirmingDelete = false;
	}

	// ── Leaving ───────────────────────────────────────────────────────────────────

	let leaving = false;
	beforeNavigate((nav) => {
		if (leaving || nav.to?.route.id === '/notes' || !queue.busy) return;
		if (nav.type === 'leave') {
			void queue.flush(); // can't wait here; the quit/close guard covers app exit
			return;
		}
		nav.cancel();
		const target = nav.to?.url;
		void queue.flush().then((ok) => {
			if (!ok) {
				navError = "Your notes couldn't be saved, so you're still here. Fix the problem and try again.";
				return;
			}
			if (!target) return;
			leaving = true;
			// eslint-disable-next-line svelte/no-navigation-without-resolve -- resuming the navigation SvelteKit resolved
			void goto(target).finally(() => (leaving = false));
		});
	});

	function flushOnHide(): void {
		if (document.visibilityState === 'hidden') void queue.flush();
	}

	// ── Layout ────────────────────────────────────────────────────────────────────

	/** Panes fill the window below the hero and scroll on their own. */
	function measure(): void {
		if (!layout) return;
		const top = layout.getBoundingClientRect().top + window.scrollY;
		paneHeight = Math.max(420, window.innerHeight - top);
	}

	// Re-measure when the load error banner above the panes comes or goes.
	$effect(() => {
		void loadError;
		measure();
	});

	onMount(() => {
		void load();
		const params = page.url.searchParams;
		if (lastOpenId !== null && params.get('id') === null && params.get('new') === null) void select(lastOpenId);
		void expandedFolders.load();
		void refreshLinks();
		// Title and body are written concurrently so a slow rename can't eat the quit budget.
		const unregister = registerFlushHandler(async () => {
			const [, saved] = await Promise.all([commitTitle(true), queue.flush()]);
			return saved;
		});
		return () => {
			unregister();
			view.destroy();
			expandedFolders.flush();
			void queue.flush();
		};
	});
</script>

<svelte:window onkeydown={onWindowKeydown} onblur={() => void queue.flush()} onresize={measure} />
<svelte:document onvisibilitychange={flushOnHide} />

<div class="page-shell">
	<div class="page-view">
		{#if loadError}
			<div class="alert-panel alert-error">
				<p class="alert-error-title">Could not load notes</p>
				<p class="alert-error-copy">{loadError}</p>
			</div>
		{/if}

		<div bind:this={layout} class="-mx-3 -mb-4 grid grid-cols-[18rem_minmax(0,1fr)] first:-mt-4 sm:-mx-4 lg:-mx-6" style="height: {paneHeight}px">
			<!-- List -->
			<NoteListPane
				bind:this={listPane}
				bind:actionError
				{search}
				{tree}
				expanded={expandedFolders.ids}
				{selectedId}
				{currentFolderName}
				loading={!loaded && !loadError}
				empty={notes.length === 0 && folders.length === 0}
				onselect={(id) => void select(id)}
				onpin={(n) => void togglePin(n)}
				oncreatefolder={() => void createFolder(currentFolder)}
				oncreatenote={() => requestCreate()}
			>
				{#snippet treeView(scrollEl)}
					<NoteTree
						{tree}
						expanded={expandedFolders.ids}
						{selectedId}
						currentFolderId={currentFolder}
						bind:renamingId={renamingFolderId}
						bind:confirmingNoteId={() => treeConfirmNoteId, setTreeConfirm}
						{scrollEl}
						onopen={(id) => void select(id)}
						ontoggle={toggleFolder}
						onexpand={(ids, open) => expandedFolders.set(ids, open)}
						oncurrent={(id) => (currentFolderId = id)}
						onpin={(n) => void togglePin(n)}
						onnewfolder={(id) => void createFolder(id)}
						onnewnote={newNoteIn}
						onrename={renameFolder}
						ondelete={deleteFolder}
						ondeletenote={deleteNote}
						onmoveto={openMove}
						onremind={(n) => remindDialog.open({ id: n.id, title: n.title })}
						onkind={(n, kind) => void setKind(n.id, kind)}
						onmove={(item, plan) => void moveItem(item, plan)}
						onexit={() => listPane?.focusSearch()}
					/>
				{/snippet}
			</NoteListPane>

			<!-- Editor, and the notes guide beside it (over it when narrow). -->
			<section
				class="notes-pane relative"
				bind:clientWidth={guide.paneWidth}
				style:padding-right={guide.open && !guide.overlay ? `${GUIDE_WIDTH}rem` : null}
			>
				{#if current}
					<NoteHeader
						bind:this={header}
						bind:titleDraft
						bind:confirmingDelete
						note={current}
						{tree}
						{view}
						{guide}
						{saveStatus}
						{titleError}
						ontitlekeydown={onTitleKeydown}
						oncommit={() => void commitTitle(true)}
						onkind={(kind) => current && void setKind(current.id, kind)}
						onformat={formatCurrent}
						oncopy={copyHtml}
						onread={() => void toggleReading()}
						onguide={toggleGuide}
						onmove={() => current && openMove({ kind: 'note', id: current.id, folderId: current.folder_id }, current.title)}
						onpin={() => current && void togglePin(current)}
						onconfirmdelete={confirmDeleteCurrent}
						ondelete={deleteCurrent}
					>
						{#snippet alerts()}
							{#if capError}
								<div class="pb-3"><NoteJsonLimitAlert onswitch={() => current && void setKind(current.id, 'markdown')} /></div>
							{/if}
							{#if kindError}
								<div class="pb-3"><NoteInlineError message={kindError} ondismiss={() => (kindError = '')} /></div>
							{/if}
							{#if formatError}
								<div class="pb-3"><NoteInlineError message={formatError} ondismiss={() => (formatError = '')} /></div>
							{/if}
							{#if navError || failedSaves.length}
								<div class="pb-3"><NoteSaveAlerts bind:navError failed={failedSaves} {selectedId} {titleOf} onretry={retrySaves} /></div>
							{/if}
							{#if view.error}
								<div class="pb-3"><NoteInlineError message={view.error} ondismiss={() => (view.error = '')} /></div>
							{/if}
						{/snippet}
					</NoteHeader>
				{:else}
					{#if navError || failedSaves.length}
						<div class="px-6 pt-4"><NoteSaveAlerts bind:navError failed={failedSaves} {selectedId} {titleOf} onretry={retrySaves} /></div>
					{/if}
					<NoteEmptyState hasNotes={notes.length > 0} oncreate={() => requestCreate()} />
				{/if}
				<!-- Before the editor in the DOM: Tab from the header reaches it, the editor keeps Tab. -->
				{#if guide.open}
					<NotesGuide
						sections={guide.sections}
						expanded={guide.openSection}
						cursor={guide.cursor}
						canInsert={current?.kind === 'markdown' && !readView}
						ontoggle={(id) => guide.toggleSection(id)}
						oninsert={(insert) => editor?.insertExample(insert)}
						onclose={() => void closeGuide()}
						class={guide.overlay ? 'shadow-xl' : ''}
					/>
				{/if}
				{#if current && readView}
					{#if view.renderError}
						<div class="px-6 pt-4"><NoteInlineError message={`Couldn't show the read view: ${view.renderError}`} ondismiss={() => void toggleReading()} /></div>
					{:else if view.rendered?.id === current.id}
						<NoteReader bind:this={reader} html={view.rendered.html} onerror={(m) => (view.error = m)} onfollow={follow} class="min-h-0 flex-1" />
					{/if}
				{/if}
				<!-- Hidden, not unmounted, while reading: it keeps each note's state and mounts the code colors. -->
				<NoteEditor
					bind:this={editor}
					onchange={onBodyChange}
					onfollow={follow}
					onformat={(error) => (formatError = error ?? '')}
					oncursor={() => guide.cursorMoves++}
					class={current && !readView ? 'min-h-0 flex-1' : 'hidden'}
				/>
				{#if current}
					<NoteBacklinks {backlinks} noteId={current.id} title={current.title} onselect={(id) => void select(id)} />
				{/if}
			</section>
		</div>
	</div>
</div>

{#if remindDialog.target}
	<TaskRemindDialog
		noteId={remindDialog.target.id}
		title={remindDialog.target.title}
		onsaved={(t) => {
			const at = t.reminders[0]?.fire_at;
			showToast(at ? `Reminder set for ${formatWhen(at, new Date())}` : 'Task added');
			void remindDialog.close();
		}}
		onclose={() => void remindDialog.close()}
	/>
{/if}

{#if moveDialog.target}
	<NoteMoveDialog
		item={moveDialog.target.item}
		name={moveDialog.target.name}
		{tree}
		onpick={pickMove}
		onclose={() => void moveDialog.close()}
	/>
{/if}
