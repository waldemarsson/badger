<script lang="ts">
	// The notes guide panel: worked examples by section (src/lib/guide.ts). The page decides
	// which section is open and what inserting does; clicks never take focus from the editor.
	import GuideResultView from '#lib/components/GuideResult.svelte';
	import type { GuideExample, GuideInsert, GuideSection, GuideSectionId } from '#lib/guide.js';

	let {
		sections,
		expanded,
		cursor,
		canInsert,
		ontoggle,
		oninsert,
		onclose,
		class: className = ''
	}: {
		sections: GuideSection[];
		expanded: GuideSectionId | null;
		/** The section the cursor is in; null without a cursor (read view, no note). */
		cursor: GuideSectionId | null;
		canInsert: boolean;
		ontoggle: (id: GuideSectionId) => void;
		oninsert: (insert: GuideInsert) => void;
		onclose: () => void;
		class?: string;
	} = $props();

	const keepFocus = (e: MouseEvent) => e.preventDefault();
</script>

{#snippet body(example: GuideExample, insertable: boolean)}
	<!-- An error row is its own result: the message, in red. -->
	<code class={example.result.kind === 'error' ? 'guide-input text-red-600 dark:text-red-400' : 'guide-input'}>{example.input}</code>
	<!-- The result and "Insert" share a cell, so hovering never moves anything. -->
	<span class="grid justify-items-end">
		{#if example.result.kind !== 'error'}
			<span class={insertable ? 'col-start-1 row-start-1 group-hover:invisible group-focus-visible:invisible' : ''}>
				<GuideResultView result={example.result} />
			</span>
		{/if}
		{#if insertable}
			<span class="invisible col-start-1 row-start-1 text-xs font-semibold text-sky-700 group-hover:visible group-focus-visible:visible dark:text-sky-300">Insert</span>
		{/if}
	</span>
	{#if example.help}
		<small class="col-span-2 text-xs leading-snug text-slate-500 dark:text-neutral-400">{example.help}</small>
	{/if}
{/snippet}

<aside class="guide-panel {className}" aria-label="Notes guide">
	<div class="notes-bar justify-between pl-4 pr-3">
		<h2 class="text-sm font-bold">Notes guide</h2>
		<button type="button" class="guide-esc" title="Close (Esc)" aria-label="Close notes guide" onmousedown={keepFocus} onclick={onclose}>esc</button>
	</div>
	<div class="min-h-0 flex-1 overflow-y-auto">
		{#each sections as section (section.id)}
			<section class="border-b border-slate-100 dark:border-neutral-800">
				<h3>
					<button
						type="button"
						class="guide-section"
						aria-expanded={section.id === expanded}
						onmousedown={keepFocus}
						onclick={() => ontoggle(section.id)}
					>
						<span>{section.title}</span>
						<span class="shrink-0 whitespace-pre text-xs font-normal text-slate-400 dark:text-neutral-500">
							{section.id === cursor ? 'cursor is here' : section.hint}
						</span>
					</button>
				</h3>
				{#if section.id === expanded}
					<ul class="px-1.5 pb-2.5">
						{#each section.examples as example (example.input)}
							<li>
								{#if canInsert && example.insert}
									<button
										type="button"
										class="group guide-example guide-example-insert"
										title="Insert"
										onmousedown={keepFocus}
										onclick={() => example.insert && oninsert(example.insert)}
									>
										{@render body(example, true)}
									</button>
								{:else}
									<div class="guide-example">{@render body(example, false)}</div>
								{/if}
							</li>
						{/each}
					</ul>
				{/if}
			</section>
		{/each}
	</div>
</aside>
