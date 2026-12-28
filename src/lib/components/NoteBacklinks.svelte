<script lang="ts">
	// The bar under a note: the notes that link to it.
	import { fade } from 'svelte/transition';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import type { NoteBacklinksState } from '#lib/notes-page-state.svelte.js';

	let { backlinks, noteId, title, onselect }: {
		backlinks: NoteBacklinksState;
		noteId: number;
		title: string;
		onselect: (id: number) => void;
	} = $props();

	const items = $derived(backlinks.of(noteId));
</script>

<!-- Notes linking here ([[this title]]); collapsed to a one-line bar by default. -->
<div class="notes-backlinks">
	<button
		type="button"
		class="notes-backlinks-toggle"
		aria-expanded={backlinks.open}
		aria-controls="notes-backlinks-list"
		onclick={() => (backlinks.open = !backlinks.open)}
	>
		<ChevronRight size={14} class="shrink-0 transition-transform duration-150 {backlinks.open ? 'rotate-90' : ''}" />
		Linked mentions
		{#if items}
			<span class="notes-backlinks-count" in:fade={{ duration: 150 }}>{items.length}</span>
		{/if}
	</button>
	{#if backlinks.open}
		<div id="notes-backlinks-list" class="notes-backlinks-list" transition:fade={{ duration: 150 }}>
			{#if backlinks.error}
				<p class="form-error px-2 pb-2">Couldn't load linked mentions: {backlinks.error}</p>
			{:else if items?.length === 0}
				<p class="notes-backlinks-empty">No notes link to “{title}” yet. Link one with [[{title}]].</p>
			{:else if items}
				<ul>
					{#each items as link (link.id)}
						<li>
							<button type="button" class="notes-backlink" onclick={() => onselect(link.id)}>
								<span class="notes-backlink-title">{link.title}</span>
								{#if link.snippet.trim()}
									<span class="notes-backlink-snippet">{link.snippet.trim()}</span>
								{/if}
							</button>
						</li>
					{/each}
				</ul>
			{/if}
		</div>
	{/if}
</div>
