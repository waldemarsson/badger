<script lang="ts">
	// A guide example's result as the note shows it, in the guide panel and the `/` previews.
	import { highlightCalc } from '#lib/editor/highlight-code.js';
	import type { GuideResult } from '#lib/guide.js';

	let { result }: { result: GuideResult } = $props();
</script>

{#if result.kind === 'table'}
	<span class="guide-table" style="grid-template-columns: repeat({result.rows[0].length}, auto)">
		{#each result.rows as row, r (r)}
			{#each row as cell, c (c)}<span class={r === 0 ? 'guide-th' : 'guide-td'}>{cell}</span>{/each}
		{/each}
	</span>
{:else if result.kind === 'calc'}
	<!-- Highlighted and laid out like a ```calc block: source left, result right. -->
	<span class="block rounded-lg bg-slate-100 px-3 py-2 font-mono text-[13px] leading-relaxed dark:bg-neutral-800">
		{#each result.rows as row, i (i)}
			<span class="flex justify-between gap-4 whitespace-nowrap">
				<span class="text-slate-800 dark:text-neutral-200" {@attach (node) => node.replaceChildren(highlightCalc(row.source))}></span>
				<span class={row.sum ? 'font-semibold text-slate-800 tabular-nums dark:text-neutral-100' : 'text-slate-400 tabular-nums dark:text-neutral-500'}>{row.text}</span>
			</span>
		{/each}
	</span>
{:else if result.kind === 'callout'}
	<!-- The editor's callout look (SWF-150): colors and icon from app.css. -->
	<span class="callout-note block rounded-r-lg border-l-[3px] border-[color:var(--callout-accent)] bg-[var(--callout-bg)] px-3 py-1.5">
		<span class="callout-title block">Note</span>
		<span class="block">{result.text}</span>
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
{:else if result.kind === 'todo' || result.kind === 'done'}
	<span class="inline-flex items-center gap-1.5">
		<span aria-hidden="true" class={result.kind === 'done' ? 'guide-box guide-box-done' : 'guide-box'}>{result.kind === 'done' ? '✓' : ''}</span>
		<span class={result.kind === 'done' ? 'text-slate-400 line-through dark:text-neutral-500' : ''}>{result.text}</span>
	</span>
{:else if result.kind === 'plain'}
	<span class="text-slate-500 dark:text-neutral-400">{result.text}</span>
{/if}
