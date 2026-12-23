<script lang="ts">
	// What the `/` menu shows beside the selected item (mounted by src/lib/editor/slash.ts).
	import GuideResultView from '#lib/components/GuideResult.svelte';
	import type { SlashPreview } from '#lib/guide.js';

	let { name, preview }: { name: string; preview: SlashPreview } = $props();
</script>

<!-- A click on the preview must not take focus, which would close the menu. -->
<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="slash-preview" onmousedown={(e) => e.preventDefault()}>
	<p class="font-semibold text-slate-950 dark:text-neutral-50">{name}</p>
	<p class="text-[13px] leading-snug">{preview.about}</p>
	<div class="mt-2.5 flex flex-col gap-1">
		{#each preview.results as result, i (i)}
			<div><GuideResultView {result} /></div>
		{/each}
	</div>
	{#if preview.footer}<p class="mt-2.5 text-[13px]">{preview.footer}</p>{/if}
</div>
