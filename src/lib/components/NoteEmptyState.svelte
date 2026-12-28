<script lang="ts">
	// The Notes page's right side with no note open.
	import { fade } from 'svelte/transition';
	import NotebookPen from '@lucide/svelte/icons/notebook-pen';
	import Plus from '@lucide/svelte/icons/plus';

	let { hasNotes, oncreate }: { hasNotes: boolean; oncreate: () => void } = $props();
</script>

<div class="flex flex-1 flex-col items-center justify-center gap-3 p-8 text-center" in:fade={{ duration: 150 }}>
	<div class="rounded-2xl bg-slate-100 p-4 text-slate-400 ring-1 ring-slate-200 dark:bg-neutral-800 dark:text-neutral-500 dark:ring-neutral-700">
		<NotebookPen size={28} />
	</div>
	<div>
		<p class="text-base font-semibold text-slate-800 dark:text-neutral-200">
			{hasNotes ? 'Select a note' : 'Write your first note'}
		</p>
		<p class="mt-1 text-sm">
			{hasNotes ? 'Pick one from the list, or start a new one.' : 'Notes are markdown and save as you type.'}
		</p>
	</div>
	<button type="button" class="btn-primary gap-2" onclick={oncreate}>
		<Plus size={16} /> New note <kbd class="notes-btn-kbd">⌘N</kbd>
	</button>
</div>
