<script lang="ts">
	// A dismissible error above the note or the list.
	import { fade } from 'svelte/transition';
	import CircleAlert from '@lucide/svelte/icons/circle-exclamation-point';
	import X from '@lucide/svelte/icons/x';

	let { message, ondismiss }: { message: string; ondismiss: () => void } = $props();
</script>

<div class="notes-inline-error" role="alert" transition:fade={{ duration: 150 }}>
	<CircleAlert size={14} class="mt-0.5 shrink-0" />
	<span class="min-w-0 flex-1">{message}</span>
	<button type="button" class="shrink-0" onclick={ondismiss} title="Dismiss" aria-label="Dismiss"><X size={14} /></button>
</div>
