<script lang="ts">
	// The Notes page's left pane: the search box, and the folder tree or the search results.
	import type { Snippet } from 'svelte';
	import { fade } from 'svelte/transition';
	import FolderPlus from '@lucide/svelte/icons/folder-plus';
	import NotebookPen from '@lucide/svelte/icons/notebook-pen';
	import Plus from '@lucide/svelte/icons/plus';
	import Search from '@lucide/svelte/icons/search';
	import X from '@lucide/svelte/icons/x';
	import NoteInlineError from '#lib/components/NoteInlineError.svelte';
	import NoteSearchResults from '#lib/components/NoteSearchResults.svelte';
	import { visibleRows, type FolderTree } from '#lib/folders.js';
	import type { NoteSearch } from '#lib/notes-page-state.svelte.js';
	import type { NoteSummary } from '#lib/types.js';

	let {
		search,
		tree,
		expanded,
		selectedId,
		currentFolderName,
		loading,
		empty,
		actionError = $bindable(),
		treeView,
		onselect,
		onpin,
		oncreatefolder,
		oncreatenote
	}: {
		search: NoteSearch;
		tree: FolderTree;
		expanded: ReadonlySet<number>;
		selectedId: number | null;
		/** Where the buttons create; null for root. */
		currentFolderName: string | null;
		loading: boolean;
		/** No notes and no folders. */
		empty: boolean;
		actionError: string;
		/** The folder tree, given the element it scrolls in. */
		treeView: Snippet<[HTMLElement | undefined]>;
		onselect: (id: number) => void;
		onpin: (note: NoteSummary) => void;
		oncreatefolder: () => void;
		oncreatenote: () => void;
	} = $props();

	let searchInput = $state<HTMLInputElement>();
	let listEl = $state<HTMLElement>();

	export function focusSearch(): void {
		searchInput?.focus();
	}

	export function selectSearch(): void {
		searchInput?.select();
	}

	export function scrollToTop(): void {
		listEl?.scrollTo({ top: 0 });
	}

	/** Focusable list rows: search hits, or the tree's visible rows. */
	function rowElements(): HTMLElement[] {
		return [...(listEl?.querySelectorAll<HTMLElement>('[data-row]') ?? [])];
	}

	function onRowKeydown(e: KeyboardEvent, id: number): void {
		if (e.target !== e.currentTarget) return; // keys on the row's own buttons
		if (e.key === 'Enter' || e.key === ' ') {
			e.preventDefault();
			onselect(id);
		} else if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
			e.preventDefault();
			const rows = rowElements();
			const index = rows.indexOf(e.currentTarget as HTMLElement);
			const next = e.key === 'ArrowDown' ? rows[index + 1] : rows[index - 1];
			// ↑ on the first row goes back to the search box.
			(next ?? (e.key === 'ArrowUp' ? searchInput : undefined))?.focus();
		}
	}

	function onSearchKeydown(e: KeyboardEvent): void {
		if (e.key === 'Escape') {
			if (search.query) e.preventDefault(); // used here: the notes guide stays
			search.query = '';
		} else if (e.key === 'ArrowDown') {
			e.preventDefault();
			rowElements()[0]?.focus();
		} else if (e.key === 'Enter' && !search.searching) {
			// Open the top match, or the first visible note of the tree.
			const first = search.term ? search.visible[0]?.note.id : visibleRows(tree, expanded).find((r) => r.kind === 'note')?.note.id;
			if (first === undefined) return;
			e.preventDefault();
			onselect(first);
		}
	}
</script>

<aside class="notes-pane border-r border-slate-200 dark:border-neutral-800">
	<div class="notes-bar gap-2 px-3">
		<label class="relative min-w-0 flex-1">
			<Search size={15} class="pointer-events-none absolute left-2.5 top-1/2 -translate-y-1/2 text-slate-400 dark:text-neutral-500" />
			<input
				bind:this={searchInput}
				bind:value={search.query}
				class="form-input py-1.5 pl-8 pr-8"
				placeholder="Search notes"
				aria-label="Search notes"
				autocomplete="off"
				spellcheck="false"
				onkeydown={onSearchKeydown}
			/>
			{#if search.query}
				<button
					type="button"
					class="absolute right-1.5 top-1/2 -translate-y-1/2 rounded-md p-1 text-slate-400 transition-colors hover:bg-slate-100 hover:text-slate-600 dark:text-neutral-500 dark:hover:bg-neutral-800 dark:hover:text-neutral-300"
					title="Clear search"
					aria-label="Clear search"
					onclick={() => {
						search.query = '';
						searchInput?.focus();
					}}
					transition:fade={{ duration: 150 }}
				>
					<X size={14} />
				</button>
			{/if}
		</label>
		<button
			type="button"
			class="btn-icon-secondary"
			title={currentFolderName ? `New folder in “${currentFolderName}”` : 'New folder'}
			aria-label="New folder"
			onclick={() => oncreatefolder()}
		>
			<FolderPlus size={16} />
		</button>
		<button
			type="button"
			class="btn-icon-secondary"
			title={currentFolderName ? `New note in “${currentFolderName}” (⌘N)` : 'New note (⌘N)'}
			aria-label="New note"
			onclick={() => oncreatenote()}
		>
			<Plus size={16} />
		</button>
	</div>

	{#if actionError}
		<div class="px-3 pt-3"><NoteInlineError message={actionError} ondismiss={() => (actionError = '')} /></div>
	{/if}

	<div bind:this={listEl} class="min-h-0 flex-1 overflow-y-auto p-2">
		{#if loading}
			<p class="px-3 py-6 text-center text-sm text-slate-400 dark:text-neutral-500">Loading…</p>
		{:else if empty}
			<div class="notes-empty" in:fade={{ duration: 150 }}>
				<NotebookPen size={22} class="text-slate-300 dark:text-neutral-600" />
				<p class="font-medium text-slate-600 dark:text-neutral-300">No notes yet</p>
				<p class="text-xs">Create one to start writing.</p>
			</div>
		{:else if !search.term}
			{@render treeView(listEl)}
		{:else}
			<NoteSearchResults {search} {tree} {selectedId} {onselect} {onpin} onrowkeydown={onRowKeydown} />
		{/if}
	</div>
</aside>
