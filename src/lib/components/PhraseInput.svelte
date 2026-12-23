<script lang="ts">
	import { tick } from 'svelte';
	import type { HTMLInputAttributes } from 'svelte/elements';

	// A plain text input that lights up recognised phrases; a plain click on one quotes it.
	// The marks are two copies of the text, never painted as text: a tint behind the input
	// and, above it, a blend layer that recolors the input's own glyphs (app.css).
	type Props = HTMLInputAttributes & {
		value: string;
		element?: HTMLInputElement;
		/** `[start, end)` in `value`, in order, not overlapping. */
		phrases: [number, number][];
		/** A click put quotes around a phrase. */
		onquote?: () => void;
	};
	let { value = $bindable(), element = $bindable(), phrases, onquote, ...rest }: Props = $props();

	const TIP_WIDTH = 160;

	let tint = $state<HTMLElement>();
	let scroll = $state(0);
	let hovered = $state(-1);
	let tipLeft = $state(0);
	let composing = false;
	/** Where a plain press on a phrase started. */
	let press: { phrase: number; x: number; y: number } | null = null;

	const segments = $derived.by(() => {
		const out: { text: string; phrase: number }[] = [];
		let at = 0;
		phrases.forEach(([start, end], phrase) => {
			out.push({ text: value.slice(at, start), phrase: -1 }, { text: value.slice(start, end), phrase });
			at = end;
		});
		out.push({ text: value.slice(at), phrase: -1 });
		return out;
	});

	function sync(): void {
		scroll = element?.scrollLeft ?? 0;
	}

	/** Now, and again once the engine has scrolled the caret into view. */
	function follow(): void {
		sync();
		requestAnimationFrame(sync);
	}

	$effect(() => {
		void value;
		hovered = -1;
	});

	$effect(() => {
		void segments;
		void tick().then(follow);
	});

	$effect(() => {
		if (!element) return;
		const events = ['scroll', 'input', 'keyup', 'focus', 'blur', 'pointerup', 'selectionchange'];
		const input = element;
		for (const type of events) input.addEventListener(type, follow);
		const resize = new ResizeObserver(follow);
		resize.observe(input);
		return () => {
			for (const type of events) input.removeEventListener(type, follow);
			resize.disconnect();
		};
	});

	function markAt(x: number, y: number): HTMLElement | null {
		const box = element?.getBoundingClientRect();
		if (!box || x < box.left || x > box.right || y < box.top || y > box.bottom) return null;
		for (const mark of tint?.querySelectorAll('mark') ?? []) {
			const r = mark.getBoundingClientRect();
			if (x >= r.left && x <= r.right) return mark;
		}
		return null;
	}

	function hover(e: PointerEvent): void {
		const mark = e.buttons === 0 ? markAt(e.clientX, e.clientY) : null;
		hovered = mark ? Number(mark.dataset.phrase) : -1;
		if (!mark || !element) return;
		const box = element.getBoundingClientRect();
		tipLeft = Math.max(0, Math.min(mark.getBoundingClientRect().left - box.left, box.width - TIP_WIDTH));
	}

	function down(e: PointerEvent): void {
		const plain = e.button === 0 && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && !composing;
		const mark = plain ? markAt(e.clientX, e.clientY) : null;
		press = mark ? { phrase: Number(mark.dataset.phrase), x: e.clientX, y: e.clientY } : null;
	}

	function click(e: MouseEvent): void {
		const at = press;
		press = null;
		// A drag or a double click selects; only a plain click quotes.
		if (!at || !element || e.detail !== 1 || Math.hypot(e.clientX - at.x, e.clientY - at.y) > 3) return;
		if (element.selectionStart !== element.selectionEnd) return;
		const [start, end] = phrases[at.phrase];
		const right = tint?.querySelector(`mark[data-phrase="${at.phrase}"]`)?.getBoundingClientRect().right ?? 0;
		// `setRangeText` keeps the quotes straight; typing them would let WebKit curl them.
		element.setRangeText(`"${value.slice(start, end)}"`, start, end, 'end');
		value = element.value;
		element.focus();
		// No engine scrolls to a caret set by script; 14px fits the two quotes and the caret.
		element.scrollLeft += Math.max(0, right + 14 - element.getBoundingClientRect().right);
		onquote?.();
	}
</script>

{#snippet marks()}
	<!-- One line on purpose: the layers keep white space, so it must match the input exactly. -->
	<span class="inline-block" style:transform="translateX({-scroll}px)">{#each segments as s, i (i)}{#if s.phrase < 0}{s.text}{:else}<mark data-phrase={s.phrase} class={{ 'is-hovered': s.phrase === hovered }}>{s.text}</mark>{/if}{/each}</span>
{/snippet}

<div class="task-phrases">
	<div bind:this={tint} class="task-phrases-layer task-phrases-tint" aria-hidden="true">{@render marks()}</div>
	<input
		{...rest}
		bind:this={element}
		bind:value
		class={['task-quickadd-input relative w-full', { 'cursor-pointer': hovered >= 0 }]}
		onpointermove={hover}
		onpointerleave={() => (hovered = -1)}
		onpointerdown={down}
		onclick={click}
		oncompositionstart={() => (composing = true)}
		oncompositionend={() => (composing = false)}
	/>
	<div class="task-phrases-layer task-phrases-ink" aria-hidden="true">{@render marks()}</div>
	{#if hovered >= 0}
		<span class="task-phrases-tip" style:left="{tipLeft}px" style:width="{TIP_WIDTH}px" aria-hidden="true">
			<span>Click to keep as text</span>
		</span>
	{/if}
</div>
