<script lang="ts">
	// The notes list while searching: matches, or why there are none.
	import { flip } from 'svelte/animate';
	import { fade } from 'svelte/transition';
	import { resolve } from '$app/paths';
	import CircleAlert from '@lucide/svelte/icons/circle-exclamation-point';
	import FolderIcon from '@lucide/svelte/icons/folder';
	import Pin from '@lucide/svelte/icons/pin';
	import PinOff from '@lucide/svelte/icons/pin-off';
	import Search from '@lucide/svelte/icons/search';
	import Sparkles from '@lucide/svelte/icons/sparkles';
	import { folderPath, type FolderTree } from '#lib/folders.js';
	import type { Segment } from '#lib/notes.js';
	import type { NoteSearch } from '#lib/notes-page-state.svelte.js';
	import type { NoteSummary } from '#lib/types.js';

	let {
		search,
		tree,
		selectedId,
		onselect,
		onpin,
		onrowkeydown
	}: {
		search: NoteSearch;
		tree: FolderTree;
		selectedId: number | null;
		onselect: (id: number) => void;
		onpin: (note: NoteSummary) => void;
		onrowkeydown: (e: KeyboardEvent, id: number) => void;
	} = $props();
</script>

{#snippet marked(segments: Segment[])}
	{#each segments as seg, i (i)}{#if seg.hit}<mark class="search-hit">{seg.text}</mark>{:else}{seg.text}{/if}{/each}
{/snippet}

{#if search.error}
	<div class="notes-inline-error mx-1" role="alert">
		<CircleAlert size={14} class="mt-0.5 shrink-0" />
		<span class="min-w-0 flex-1">Search failed: {search.error}</span>
	</div>
{:else if search.visible.length === 0 && !search.searching}
	<div class="notes-empty" in:fade={{ duration: 150 }}>
		<Search size={20} class="text-slate-300 dark:text-neutral-600" />
		<p class="font-medium text-slate-600 dark:text-neutral-300">No matches</p>
		{#if search.tagFilter.tags.length && !search.tagFilter.text}
			<p class="text-xs">No notes are tagged {search.tagFilter.tags.map((t) => `#${t}`).join(' and ')}.</p>
		{:else}
			<p class="text-xs">Nothing matches “{search.term}”.</p>
		{/if}
	</div>
{:else if search.tagFilter.tags.length && search.visible.length}
	<p class="notes-filter-hint" in:fade={{ duration: 150 }}>
		<span>{search.visible.length} {search.visible.length === 1 ? 'note' : 'notes'} tagged</span>
		{#each search.tagFilter.tags as tag (tag)}<span class="note-tag">#{tag}</span>{/each}
		{#if search.tagFilter.text}<span>with “{search.tagFilter.text}”</span>{/if}
	</p>
{/if}
<div role="list" aria-label="Search results">
	{#each search.visible as { note: n, title, snippet, related } (n.id)}
		{@const path = folderPath(tree.byId, n.folder_id)}
		<div role="listitem" class="group relative" animate:flip={{ duration: 180 }}>
			<div
				role="button"
				tabindex="0"
				class="note-row"
				class:note-row-active={n.id === selectedId}
				aria-current={n.id === selectedId ? 'true' : undefined}
				data-row
				onclick={() => onselect(n.id)}
				onkeydown={(e) => onrowkeydown(e, n.id)}
			>
				<p class="note-row-title note-row-title-line pr-6">
					<span class="min-w-0 truncate">{@render marked(title)}</span>
					{#if n.kind === 'json'}<span class="note-kind-badge">JSON</span>{/if}
				</p>
				{#if related}
					<p class="note-related" title="Found by meaning: no exact word match"><Sparkles size={11} class="shrink-0" />Related</p>
				{/if}
				{#if path}
					<p class="note-row-path"><FolderIcon size={11} class="shrink-0" /><span class="truncate">{path}</span></p>
				{/if}
				{#if snippet}
					<p class="note-row-snippet">{@render marked(snippet)}</p>
				{:else if n.excerpt}
					<p class="note-row-excerpt">{n.excerpt}</p>
				{/if}
			</div>
			<button
				type="button"
				class="note-row-pin"
				class:note-row-pin-on={n.pinned}
				title={n.pinned ? 'Unpin' : 'Pin to top'}
				aria-label={n.pinned ? `Unpin ${n.title}` : `Pin ${n.title}`}
				onclick={() => onpin(n)}
			>
				{#if n.pinned}
					<!-- Pinned: a filled pin; hovering the row offers unpin. -->
					<Pin size={13} class="fill-current group-hover:hidden" />
					<PinOff size={13} class="hidden group-hover:block" />
				{:else}
					<Pin size={13} />
				{/if}
			</button>
		</div>
	{/each}
</div>
{#if search.showSemanticHint && !search.error && !search.searching}
	<p class="semantic-hint" in:fade={{ duration: 150 }}>
		<Sparkles size={12} class="shrink-0" />
		<span>Find notes by meaning too: <a href="{resolve('/settings')}?tab=preferences">turn on semantic search</a></span>
	</p>
{/if}
