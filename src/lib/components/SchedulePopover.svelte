<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { scale } from 'svelte/transition';
	import { cubicOut } from 'svelte/easing';
	import type { Task } from '#lib/types.js';
	import { formatDay } from '#lib/tasks.js';
	import { typedDue } from '#lib/task-triage.js';
	import { placeMenu, type MenuPlacement } from '#lib/context-menu.js';
	import type { MenuItem } from '#lib/components/ContextMenu.svelte';
	import TaskChips from '#lib/components/TaskChips.svelte';

	// The reschedule popover of a task row: a typed date above the presets. Fixed under its
	// button and kept inside the window like ContextMenu; the row decides where focus goes.

	const MARGIN = 8; // px kept clear of the window edges
	const GAP = 4; // px between the button and the popover

	let {
		task,
		now,
		anchor,
		presets,
		onpick,
		onclose
	}: {
		task: Task;
		now: Date;
		/** The Schedule button; the popover's right edge lines up with it. */
		anchor: HTMLElement;
		presets: MenuItem[];
		/** A typed due, applied with Enter. */
		onpick: (dueDate: string, dueTime: string | null) => void;
		/** `refocus`: put focus back on what the popover was opened from (Esc, a choice). */
		onclose: (refocus: boolean) => void;
	} = $props();

	let popoverEl: HTMLElement;
	let inputEl: HTMLInputElement;
	let pos = $state<MenuPlacement | null>(null); // null until measured (rendered hidden)
	let closed = false;

	let text = $state('');
	let error = $state('');
	const typed = $derived(typedDue(text, task, now));

	function close(refocus: boolean): void {
		if (closed) return;
		closed = true;
		onclose(refocus);
	}

	/** Closes first (focus back on the row), so rescheduling can move focus from there. */
	function run(item: MenuItem): void {
		close(true);
		item.run();
	}

	function apply(): void {
		const due = typedDue(text, task, new Date());
		if (!due) return;
		if ('error' in due) {
			error = due.error;
			return;
		}
		close(true);
		onpick(due.dueDate, due.dueTime);
	}

	/** Moves through the field and the presets, wrapping around both ends. */
	function step(by: 1 | -1): void {
		const stops = [inputEl, ...popoverEl.querySelectorAll<HTMLElement>('button')];
		const at = stops.indexOf(document.activeElement as HTMLElement);
		stops[(at + by + stops.length) % stops.length].focus({ preventScroll: true });
	}

	function onkeydown(e: KeyboardEvent): void {
		if (e.isComposing || e.keyCode === 229) return;
		if (e.key === 'ArrowDown' || (e.key === 'Tab' && !e.shiftKey)) step(1);
		else if (e.key === 'ArrowUp' || e.key === 'Tab') step(-1);
		else if (e.key === 'Escape') close(true);
		else if (e.key === 'Enter' && e.target === inputEl) apply();
		else return;
		e.preventDefault();
		e.stopPropagation();
	}

	function onfocusout(e: FocusEvent): void {
		const to = e.relatedTarget;
		if (to instanceof Node && !popoverEl.contains(to)) close(false);
	}

	onMount(() => {
		const from = anchor.getBoundingClientRect();
		const w = popoverEl.offsetWidth;
		pos = placeMenu(from.right - w, from.bottom + GAP, w, popoverEl.offsetHeight, window.innerWidth, window.innerHeight, MARGIN, from.height + GAP);
		void tick().then(() => {
			if (!closed) inputEl.focus({ preventScroll: true });
		});
		const onPointerDown = (e: PointerEvent) => {
			if (!popoverEl.contains(e.target as Node)) close(false);
		};
		// Only when the row moves away: the field scrolls too, as a long text is typed.
		const onScroll = () => {
			if (Math.abs(anchor.getBoundingClientRect().top - from.top) > 1) close(true);
		};
		window.addEventListener('pointerdown', onPointerDown, true);
		window.addEventListener('scroll', onScroll, true);
		return () => {
			window.removeEventListener('pointerdown', onPointerDown, true);
			window.removeEventListener('scroll', onScroll, true);
		};
	});
</script>

<svelte:window onresize={() => close(true)} />

<!-- Clicks beside the field leave focus where it is (WebKit doesn't focus clicked buttons). -->
<div
	bind:this={popoverEl}
	role="dialog"
	tabindex="-1"
	aria-label="Schedule {task.title}"
	class="ctx-menu w-64"
	style="left: {pos?.left ?? 0}px; top: {pos?.top ?? 0}px;"
	style:visibility={pos ? null : 'hidden'}
	in:scale={{ start: 0.96, duration: 150, easing: cubicOut }}
	{onkeydown}
	{onfocusout}
	onmousedown={(e) => {
		if (e.target !== inputEl) e.preventDefault();
	}}
>
	<div class="p-1.5">
		<input
			bind:this={inputEl}
			bind:value={text}
			class="form-input"
			aria-label="New date"
			aria-describedby="task-schedule-result"
			aria-invalid={error ? true : undefined}
			placeholder="fri 14:00, in 2 days…"
			autocomplete="off"
			spellcheck="false"
			maxlength={100}
			oninput={() => (error = '')}
		/>
		<!-- One line whatever it says, so the popover keeps the height it was placed with. -->
		<div id="task-schedule-result" class="mt-1.5 flex h-6 items-center px-0.5 text-xs text-slate-500 dark:text-neutral-400" aria-live="polite">
			{#if error}
				<span class="form-error text-xs" role="alert">{error}</span>
			{:else if typed && 'dueDate' in typed}
				<TaskChips
					chips={[
						{
							label: `${formatDay(typed.dueDate, now)}${typed.dueTime ? ` · ${typed.dueTime}` : ''}`,
							tone: 'sky',
							icon: typed.dueTime ? 'due' : 'cal'
						}
					]}
				/>
				<span class="ml-auto">Enter applies</span>
			{:else if typed}
				<span>Not a date yet</span>
			{:else}
				<span>Type a date, or ↓ for the list</span>
			{/if}
		</div>
	</div>
	{#each presets as item (item.label)}
		{#if item.separator}
			<div role="separator" class="ctx-menu-separator"></div>
		{/if}
		<button type="button" tabindex="-1" class="ctx-menu-item hover:bg-slate-50 dark:hover:bg-neutral-800/60" onclick={() => run(item)}>
			{#if item.icon}
				<item.icon size={15} class="ctx-menu-icon" />
			{/if}
			<span class="min-w-0 flex-1 truncate">{item.label}</span>
			{#if item.hint}
				<kbd class="ctx-menu-hint">{item.hint}</kbd>
			{/if}
		</button>
	{/each}
</div>
