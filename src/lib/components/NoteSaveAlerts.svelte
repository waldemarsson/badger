<script lang="ts">
	// Notes that couldn't be saved, and a navigation stopped because of it.
	import { fade } from 'svelte/transition';
	import CircleAlert from '@lucide/svelte/icons/circle-exclamation-point';
	import NoteInlineError from '#lib/components/NoteInlineError.svelte';

	let {
		navError = $bindable(),
		failed,
		selectedId,
		titleOf,
		onretry
	}: {
		navError: string;
		failed: { id: number; error: string }[];
		selectedId: number | null;
		titleOf: (id: number) => string;
		onretry: () => void;
	} = $props();
</script>

{#if navError}
	<div class="mt-2"><NoteInlineError message={navError} ondismiss={() => (navError = '')} /></div>
{/if}
{#each failed as failure (failure.id)}
	<div class="notes-inline-error mt-2" role="alert" transition:fade={{ duration: 150 }}>
		<CircleAlert size={14} class="mt-0.5 shrink-0" />
		<span class="min-w-0 flex-1">
			Couldn't save {failure.id === selectedId ? 'this note' : `“${titleOf(failure.id)}”`}: {failure.error}. Your text is kept and saving retries as you type.
		</span>
		<button type="button" class="shrink-0 font-semibold underline-offset-2 hover:underline" onclick={onretry}>Retry</button>
	</div>
{/each}
