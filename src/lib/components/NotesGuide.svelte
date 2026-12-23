<script lang="ts">
	// The notes guide panel: worked examples by section (src/lib/guide.ts). The page decides
	// which section is open and what inserting does; clicks never take focus from the editor.
	import type { GuideExample, GuideInsert, GuideResult, GuideSection, GuideSectionId } from '#lib/guide.js';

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

{#snippet rendered(result: GuideResult)}
	{#if result.kind === 'table'}
		<span class="guide-table" style="grid-template-columns: repeat({result.rows[0].length}, auto)">
			{#each result.rows as row, r (r)}
				{#each row as cell, c (c)}<span class={r === 0 ? 'guide-th' : 'guide-td'}>{cell}</span>{/each}
			{/each}
		</span>
	{:else if result.kind === 'value'}
		<code class="text-slate-500 tabular-nums dark:text-neutral-400">{result.text}</code>
	{:else if result.kind === 'note' || result.kind === 'weblink'}
		<span class="note-wikilink">{result.text}</span>
	{:else if result.kind === 'tag'}
		<span class="note-tag">{result.text}</span>
	{:else if result.kind === 'chip'}
		<span class="note-chip note-chip-issue">{result.text}</span>
	{:else if result.kind === 'bold'}
		<strong class="font-semibold">{result.text}</strong>
	{:else if result.kind === 'italic'}
		<em>{result.text}</em>
	{:else if result.kind === 'strike'}
		<s class="text-slate-500 dark:text-neutral-400">{result.text}</s>
	{:else if result.kind === 'code' || result.kind === 'codeblock'}
		<code class={result.kind === 'code' ? 'guide-code' : 'guide-code block px-2 py-1'}>{result.text}</code>
	{:else if result.kind === 'heading'}
		<span class="text-base font-semibold text-slate-950 dark:text-neutral-50">{result.text}</span>
	{:else if result.kind === 'bullet'}
		<span><span aria-hidden="true" class="mr-1.5 font-bold text-slate-400 dark:text-neutral-500">•</span>{result.text}</span>
	{:else if result.kind === 'quote'}
		<span class="border-l-[3px] border-slate-300 pl-2 text-slate-600 dark:border-neutral-600 dark:text-neutral-300">{result.text}</span>
	{:else if result.kind === 'todo' || result.kind === 'done'}
		<span class="inline-flex items-center gap-1.5">
			<span aria-hidden="true" class={result.kind === 'done' ? 'guide-box guide-box-done' : 'guide-box'}>{result.kind === 'done' ? '✓' : ''}</span>
			<span class={result.kind === 'done' ? 'text-slate-400 line-through dark:text-neutral-500' : ''}>{result.text}</span>
		</span>
	{:else if result.kind === 'plain'}
		<span class="text-slate-500 dark:text-neutral-400">{result.text}</span>
	{/if}
{/snippet}

{#snippet body(example: GuideExample, insertable: boolean)}
	<!-- An error row is its own result: the message, in red. -->
	<code class={example.result.kind === 'error' ? 'guide-input text-red-600 dark:text-red-400' : 'guide-input'}>{example.input}</code>
	<!-- The result and "Insert" share a cell, so hovering never moves anything. -->
	<span class="grid justify-items-end">
		{#if example.result.kind !== 'error'}
			<span class={insertable ? 'col-start-1 row-start-1 group-hover:invisible group-focus-visible:invisible' : ''}>
				{@render rendered(example.result)}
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
