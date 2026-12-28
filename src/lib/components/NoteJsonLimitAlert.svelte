<script lang="ts">
	// The open JSON note is over the size limit, so it can't be saved as JSON.
	import { fade } from 'svelte/transition';
	import CircleAlert from '@lucide/svelte/icons/circle-exclamation-point';
	import { JSON_TOO_LARGE } from '#lib/notes.js';

	let { onswitch }: { onswitch: () => void } = $props();
</script>

<div class="notes-inline-error" role="alert" transition:fade={{ duration: 150 }}>
	<CircleAlert size={14} class="mt-0.5 shrink-0" />
	<span class="min-w-0 flex-1">{JSON_TOO_LARGE}, so changes to this note aren't saved. Shorten it, or switch it to Markdown, which has no limit.</span>
	<button type="button" class="shrink-0 font-semibold underline-offset-2 hover:underline" onclick={onswitch}>Switch to Markdown</button>
</div>
