<script lang="ts">
	import { invoke } from '@tauri-apps/api/core';
	import { goto } from '$app/navigation';
	import { resolve } from '$app/paths';
	import { page } from '$app/state';
	import { onMount, tick, untrack } from 'svelte';
	import { fade, slide } from 'svelte/transition';
	import type { LinkTargets, Task } from '#lib/types.js';
	import {
		SCOPES,
		completedTasks,
		groupTasks,
		inScope,
		moreDone,
		nextFocusId,
		planChips,
		planError,
		planInput,
		planQuickAdd,
		quickAddHighlights,
		scopeCounts,
		scopePhrase,
		scopeTasks,
		type GroupKey,
		type IssueTarget
	} from '#lib/tasks.js';
	import { analyzeReminder, parseReminder } from '#lib/time-phrases.js';
	import {
		clock,
		completeTask,
		completing,
		createTask,
		loadAllDone,
		openRequest,
		refreshTasks,
		reopenTask,
		shownTasks,
		taskView,
		tasks,
		toastArea
	} from '#lib/tasks-state.svelte.js';
	import { findRow, groupLeave, keepRowFocus, liveRows, motionMs, panelReveal, rowFocusSelector, rowId, rowLeave } from '#lib/task-transitions.js';
	import { moveTarget, triageAction } from '#lib/task-triage.js';
	import { palette } from '#lib/palette-state.svelte.js';
	import { scratchpad } from '#lib/scratchpad-state.svelte.js';
	import { cloudSyncState } from '#lib/cloud-sync.js';
	import { cloudSync } from '#lib/cloud-sync-state.svelte.js';
	import TaskRow from '#lib/components/TaskRow.svelte';
	import TaskPanel from '#lib/components/TaskPanel.svelte';
	import TaskChips from '#lib/components/TaskChips.svelte';
	import PhraseInput from '#lib/components/PhraseInput.svelte';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import Plus from '@lucide/svelte/icons/plus';

	const now = $derived(new Date(clock.ms));
	const shown = $derived(shownTasks(tasks.list, completing.rows));
	// The scope filters before grouping; Completed shows only under All.
	const scope = $derived(SCOPES.find((s) => s.key === taskView.scope) ?? SCOPES[0]);
	const groups = $derived(groupTasks(scopeTasks(shown, scope.key, now), now));
	const done = $derived(completedTasks(shown, now));
	const doneCount = $derived(done.thisWeek.length + done.older.length);
	// Counts follow the rows: a task mid-completion still counts until it slides out.
	const counts = $derived(scopeCounts(shown, now));

	// Full class names for Tailwind's content scan.
	const DOTS: Record<GroupKey, string> = {
		overdue: 'task-dot-overdue',
		today: 'task-dot-today',
		tomorrow: 'task-dot-tomorrow',
		week: 'task-dot-week',
		later: 'task-dot-later',
		none: 'task-dot-none'
	};

	let selectedId = $state<number | null>(null);
	const selected = $derived(selectedId === null ? null : (tasks.list.find((t) => t.id === selectedId) ?? null));
	let showDone = $state(false);
	let showOlder = $state(false);
	const hasMoreDone = $derived(moreDone(tasks.list, tasks.doneLimit));
	let actionError = $state('');
	let listEl = $state<HTMLElement>();
	let panelEl = $state<HTMLElement>();
	let quickInput = $state<HTMLInputElement>();

	// ── Quick add ──────────────────────────────────────────────────────────────

	let draft = $state('');
	let quickError = $state('');
	let adding = $state(false);
	let targets = $state<{ issues: IssueTarget[]; notes: { id: number; title: string }[] }>({ issues: [], notes: [] });
	const plan = $derived(draft.trim() ? planQuickAdd(draft, now, targets.issues, parseReminder) : null);
	const preview = $derived(plan ? planChips(plan, now) : []);
	const phrases = $derived(quickAddHighlights(draft, now, analyzeReminder));

	async function loadTargets(): Promise<void> {
		try {
			const t = await invoke<LinkTargets>('get_link_targets');
			targets = { issues: t.issues, notes: t.notes };
		} catch {
			// #tags just don't match; the panel's note picker stays empty.
		}
	}

	async function addDraft(): Promise<void> {
		if (adding) return;
		const p = planQuickAdd(draft, new Date(), targets.issues, parseReminder);
		quickError = planError(p);
		if (quickError) return;
		adding = true;
		try {
			const { input, reminders } = planInput(p);
			const t = await createTask(input, reminders);
			draft = '';
			select(t.id, true);
		} catch (e) {
			quickError = String(e);
		} finally {
			adding = false;
		}
	}

	function onDraftKeydown(e: KeyboardEvent): void {
		if (e.isComposing) return;
		if (e.key === 'Enter') {
			e.preventDefault();
			void addDraft();
		} else if (e.key === 'Escape' && draft) {
			e.preventDefault();
			draft = '';
			quickError = '';
		}
	}

	// ── Selection ──────────────────────────────────────────────────────────────

	/**
	 * Selects a task and, when asked, scrolls it into view: a task outside the scope switches
	 * to All, and Completed unfolds if it's there.
	 */
	function select(id: number, reveal = false): void {
		selectedId = id;
		if (!reveal) return;
		const t = tasks.list.find((x) => x.id === id);
		if (t && !inScope(t, taskView.scope, now)) taskView.scope = 'all';
		if (t?.done) {
			showDone = true;
			if (!done.thisWeek.some((x) => x.id === id)) showOlderDone();
		}
		void tick().then(() => listEl?.querySelector(`[data-task-row="${id}"]`)?.scrollIntoView({ block: 'nearest', behavior: motionMs(1) ? 'smooth' : 'auto' }));
	}

	/** Closes the panel; focus that was in it (or nowhere) goes back to the task's row. */
	function closePanel(): void {
		const id = selectedId;
		const active = document.activeElement;
		const refocus = !active || active === document.body || !!panelEl?.contains(active);
		selectedId = null;
		if (refocus && id !== null) void tick().then(() => focusRow(id));
	}

	/**
	 * Clicking the selected row again closes the panel. The row takes focus (WebKit doesn't
	 * focus clicked buttons), so the keys go on from it.
	 */
	function toggleSelect(id: number): void {
		focusRow(id);
		if (id === selectedId) closePanel();
		else select(id);
	}

	function isField(t: EventTarget | null): boolean {
		return t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement || t instanceof HTMLSelectElement || (t instanceof HTMLElement && t.isContentEditable);
	}

	/**
	 * Esc closes the panel unless something nearer used it: an open menu, a panel field, the
	 * quick-add draft (they prevent the default), or another text field. With no panel it
	 * leaves quick-add, so the keys below work.
	 */
	function onWindowKeydown(e: KeyboardEvent): void {
		if (e.defaultPrevented || e.isComposing) return;
		if (e.key !== 'Escape') {
			triage(e);
			return;
		}
		if (isField(e.target) && e.target !== quickInput) return;
		if (selectedId !== null) {
			e.preventDefault();
			closePanel();
		} else if (e.target === quickInput) {
			e.preventDefault();
			quickInput?.blur();
		}
	}

	// ── Keyboard triage ────────────────────────────────────────────────────────

	// Keyboard focus is the cursor: the focused task is the row that contains it.
	/** The last focused task: where j/k start when no row has focus. */
	let lastFocused: number | null = null;
	/** The key that just opened the popover or the title: its repeats must not type there. */
	let heldKey = '';

	/** Focuses a task's row and scrolls it into view (at once: a held key would outrun smooth scrolling). */
	function focusRow(id: number): void {
		const row = findRow(listEl, id);
		row?.querySelector<HTMLElement>('.task-row-button')?.focus({ preventScroll: true });
		row?.scrollIntoView({ block: 'nearest' });
	}

	function focusedId(): number | null {
		const row = document.activeElement?.closest<HTMLElement>('[data-task-row]');
		return row && listEl?.contains(row) && !row.closest('[inert]') ? rowId(row) : null;
	}

	/** j/k and the arrows move; c, s and e act on the focused task (src/lib/task-triage.ts). */
	function triage(e: KeyboardEvent): void {
		const t = e.target;
		if (palette.open || scratchpad.open || isField(t) || (t instanceof Element && t.closest('[role="menu"], [role="dialog"]'))) return;
		const action = triageAction(e);
		if (!action || !listEl) return;
		const id = focusedId();
		if (action === 'next' || action === 'previous') {
			const target = moveTarget(liveRows(listEl).map(rowId), id, lastFocused, action === 'next' ? 1 : -1);
			if (target === null) return;
			e.preventDefault();
			focusRow(target);
			if (selectedId !== null) select(target);
			return;
		}
		const task = id === null ? null : tasks.list.find((x) => x.id === id);
		// Mid-completion the row still shows, but the task is already done.
		if (!task || completing.rows[task.id]) return;
		e.preventDefault();
		heldKey = e.key;
		if (action === 'complete') void toggle(task);
		else if (action === 'edit') void editTitle(task.id);
		else openSchedule(task.id);
	}

	function openSchedule(id: number): void {
		const row = findRow(listEl, id);
		row?.scrollIntoView({ block: 'nearest' }); // the wheel may have moved it out of sight
		row?.querySelector<HTMLElement>('[data-task-schedule]')?.click();
	}

	/** Opens the panel with the cursor at the end of the title. */
	async function editTitle(id: number): Promise<void> {
		const opening = selectedId === null;
		select(id);
		await tick();
		const title = panelEl?.querySelector<HTMLInputElement>('.task-title-input');
		// While the column grows in, scrolling to the title would shift the panel's content.
		title?.focus({ preventScroll: opening && window.matchMedia('(min-width: 1024px)').matches });
		title?.setSelectionRange(title.value.length, title.value.length);
	}

	function onWindowKeydownCapture(e: KeyboardEvent): void {
		if (!e.repeat) heldKey = '';
		else if (heldKey && e.key === heldKey) {
			e.preventDefault();
			e.stopPropagation();
		}
	}

	function onListFocus(e: FocusEvent): void {
		const row = (e.target as Element).closest<HTMLElement>('[data-task-row]');
		if (row) lastFocused = rowId(row);
	}

	/** Focus left a task that is gone from its place: a panel that showed it follows to the next one. */
	function follow(from: number, to: number): void {
		if (selectedId === from) select(to);
	}

	function showOlderDone(): void {
		showOlder = true;
		void loadAllDone();
	}

	// Notification clicks and ⌘K ask through `openRequest`; links use `?id=` (and `?new=1`).
	$effect(() => {
		if (!openRequest.pending || !tasks.loaded) return;
		openRequest.pending = false;
		const id = openRequest.id;
		if (id !== null) untrack(() => select(id, true));
	});

	$effect(() => {
		const id = Number(page.url.searchParams.get('id'));
		const isNew = page.url.searchParams.has('new');
		if (!tasks.loaded || (!id && !isNew)) return;
		if (id) untrack(() => select(id, true));
		if (isNew) void tick().then(() => quickInput?.focus());
		void goto(resolve('/tasks'), { replace: true, reset: false });
	});

	// ── Completing ─────────────────────────────────────────────────────────────

	/** Visible open rows in order, without the ones already leaving. */
	function openOrder(): number[] {
		return groups.flatMap((g) => g.items.map((t) => t.id));
	}

	/** Focus was on the completed row: move it to the next row. */
	function moveFocus(id: number, order: number[]): void {
		if (focusedId() !== id) return;
		const next = nextFocusId(order, id);
		const target = next === null ? quickInput : findRow(listEl, next)?.querySelector<HTMLElement>(rowFocusSelector(document.activeElement));
		target?.focus();
		if (next !== null) follow(id, next);
	}

	async function toggle(t: Task): Promise<void> {
		actionError = '';
		if (t.done) {
			const after = focusedId() === t.id ? keepRowFocus(listEl, t.id, () => quickInput) : null;
			try {
				await reopenTask(t.id);
				after?.();
			} catch (e) {
				actionError = String(e);
			}
			return;
		}
		const order = openOrder();
		actionError = await completeTask(t, () => moveFocus(t.id, order));
	}

	// The Completed count bumps (450 ms) after each completion made while this page is open.
	let bumpSeen = completing.bump;
	let bumping = $state(false);
	$effect(() => {
		if (completing.bump === bumpSeen) return;
		bumpSeen = completing.bump;
		bumping = true;
		const timer = setTimeout(() => (bumping = false), 450);
		return () => clearTimeout(timer);
	});

	onMount(() => {
		void loadTargets();
		// The layout keeps the list current from `tasks-changed` (deleted or renamed projects
		// and customers emit it too); this is just a cheap safety re-read on arrival.
		void refreshTasks();
	});
</script>

{#snippet row(t: Task)}
	<TaskRow
		task={t}
		{now}
		selected={t.id === selectedId}
		ticking={completing.rows[t.id]?.phase === 'tick'}
		menus
		keys
		onselect={() => toggleSelect(t.id)}
		ontoggle={() => void toggle(t)}
		ondetails={() => select(t.id)}
		ondelete={() => {
			if (selectedId === t.id) selectedId = null;
		}}
		onerror={(message) => (actionError = message)}
		keepfocus={() => keepRowFocus(listEl, t.id, () => quickInput, (next) => follow(t.id, next))}
	/>
{/snippet}

<svelte:window onkeydown={onWindowKeydown} onkeydowncapture={onWindowKeydownCapture} />

<!-- The panel is a column only while a task is selected; otherwise the list spans the width. -->
<div class="lg:flex lg:min-h-[calc(100vh-4.25rem)]">
	<main class="min-w-0 space-y-3.5 px-3 pt-4 sm:px-4 lg:flex-1 lg:px-6" style="padding-bottom: {Math.max(40, toastArea.height + 24)}px">
		<h1 class="sr-only">Tasks</h1>

		<div class="space-y-2">
			<label for="task-quick-add" class="sr-only">New task</label>
			<span id="task-quick-help" class="sr-only">Words in double quotes are kept as text, not read as a date, time or repeat.</span>
			<div class="task-quickadd">
				<Plus size={16} class="shrink-0 text-slate-500 dark:text-neutral-400" aria-hidden="true" />
				<PhraseInput
					id="task-quick-add"
					bind:element={quickInput}
					bind:value={draft}
					{phrases}
					placeholder="Add a task — try “Call Anna fri 14:00 #Contoso”"
					autocomplete="off"
					maxlength={600}
					oninput={() => (quickError = '')}
					onquote={() => (quickError = '')}
					onkeydown={onDraftKeydown}
					aria-describedby="task-quick-help task-quick-preview"
				/>
				<kbd class="task-kbd">⏎</kbd>
			</div>
			<div id="task-quick-preview" aria-live="polite">
				{#if plan}
					<div class="flex flex-wrap items-center gap-1.5 pl-3.5 text-xs text-slate-500 dark:text-neutral-400" transition:fade={{ duration: 150 }}>
						<span>Adds</span>
						<span class="max-w-[24rem] truncate font-semibold text-slate-700 dark:text-neutral-200">{plan.title ? `“${plan.title}”` : '…'}</span>
						<TaskChips chips={preview} />
						<span class="ml-auto">Enter adds · Esc clears</span>
					</div>
				{/if}
				{#if quickError}
					<p class="form-error mt-1 pl-3.5 text-xs" role="alert">{quickError}</p>
				{/if}
			</div>
		</div>

		<div class="task-toolbar">
			<div class="task-scope" role="group" aria-label="Show">
				{#each SCOPES as s (s.key)}
					{@const on = taskView.scope === s.key}
					{@const dot = s.key === 'today' && counts.attention > 0}
					<button
						type="button"
						class="task-scope-option"
						class:task-scope-option-active={on}
						aria-pressed={on}
						aria-label="{s.label}, {counts[s.key]}{dot ? `, ${counts.attention} overdue` : ''}"
						onclick={() => (taskView.scope = s.key)}
					>
						{#if dot}
							<span class="task-scope-dot" title="{counts.attention} overdue"></span>
						{/if}
						{s.label}<span class="task-scope-count">{counts[s.key]}</span>
					</button>
				{/each}
			</div>
		</div>

		{#if cloudSync.status && cloudSyncState(cloudSync.status) === 'attention'}
			<!-- Only a problem shows here; the normal sync state is the nav bar's cloud icon. -->
			<p class="flex items-center gap-2 pl-1 text-xs text-slate-500 dark:text-neutral-400" role="status" transition:fade={{ duration: 150 }}>
				<span class="h-1.5 w-1.5 shrink-0 rounded-full bg-red-500 dark:bg-red-400" aria-hidden="true"></span>
				<span>iCloud Sync couldn't finish: changes stay on this Mac until it works again.</span>
				<a href="{resolve('/settings')}?tab=preferences" class="font-medium text-sky-700 hover:underline dark:text-sky-400">Settings</a>
			</p>
		{/if}

		{#if actionError}
			<p class="stack-error" role="alert" transition:fade={{ duration: 150 }}>{actionError}</p>
		{/if}

		{#if tasks.error && !tasks.loaded}
			<div class="alert-panel alert-error">
				<p class="alert-error-title">Could not load tasks</p>
				<p class="alert-error-copy">{tasks.error}</p>
			</div>
		{:else if tasks.error}
			<p class="stack-error" role="alert" transition:fade={{ duration: 150 }}>Could not refresh tasks: {tasks.error}</p>
		{/if}

		{#if tasks.loaded && tasks.list.length === 0}
			<div class="empty-state" in:fade={{ duration: 150 }}>
				<p class="font-medium text-slate-700 dark:text-neutral-200">No tasks</p>
				<p class="mt-1">Type one above. Add a day or a time (“tomorrow 9”) and it gets a due date and a reminder.</p>
			</div>
		{/if}

		<div bind:this={listEl} class="task-triage" onfocusin={onListFocus}>
			<!-- Switching scope swaps the list at once (keyed), so rows and groups don't slide. -->
			{#key scope.key}
				<div class="space-y-1" in:fade={{ duration: motionMs(120) }}>
					{#if tasks.loaded && tasks.list.length > 0 && groups.length === 0}
						{#if scope.key === 'all'}
							<p class="empty-state" in:fade={{ delay: motionMs(250), duration: motionMs(150) }}>{scope.empty}</p>
						{:else}
							<div class="empty-state" in:fade={{ delay: motionMs(250), duration: motionMs(150) }}>
								<p class="font-medium text-slate-700 dark:text-neutral-200">{scope.empty}</p>
								<p class="mt-1">Quick-add phrases like “{scopePhrase(scope.key, now)}” land here.</p>
							</div>
						{/if}
					{/if}
					{#each groups as g (g.key)}
						<section class="flex flex-col gap-0.5" aria-labelledby="task-group-{g.key}" out:groupLeave>
							<h2 id="task-group-{g.key}" class="task-group-header">
								<span class="task-dot {DOTS[g.key]}"></span>{g.label}<span class="task-group-count">{g.items.length}</span>
							</h2>
							{#each g.items as t (t.id)}
								<div class="task-row-item" out:rowLeave>
									{@render row(t)}
								</div>
							{/each}
						</section>
					{/each}

					{#if scope.key !== 'all'}
						{#if doneCount && groups.length}
							<p class="task-help px-3 pt-3">Completed tasks show under All.</p>
						{/if}
					{:else if doneCount}
						<section class="flex flex-col gap-0.5">
							<h2 class="m-0">
								<button type="button" class="task-group-header" aria-expanded={showDone} onclick={() => (showDone = !showDone)}>
									{#if showDone}<ChevronDown size={14} aria-hidden="true" />{:else}<ChevronRight size={14} aria-hidden="true" />{/if}
									<span class="task-dot task-dot-done"></span>Completed this week
									{#key completing.bump}
										<span class="task-group-count" class:task-group-count-bump={bumping}>{done.thisWeek.length}</span>
									{/key}
								</button>
							</h2>
							{#if showDone}
								<div class="flex flex-col gap-0.5" transition:slide={{ duration: motionMs(200) }}>
									{#each done.thisWeek as t (t.id)}
										<div class="task-row-item" out:rowLeave>{@render row(t)}</div>
									{:else}
										<p class="task-help px-3 py-2">Nothing completed this week yet.</p>
									{/each}
									{#if done.older.length || hasMoreDone}
										{#if showOlder}
											<div class="task-rows-more flex flex-col gap-0.5" transition:slide={{ duration: motionMs(200) }}>
												{#each done.older as t (t.id)}
													<div class="task-row-item" out:rowLeave>{@render row(t)}</div>
												{/each}
											</div>
										{:else}
											<button type="button" class="btn-secondary-sm ml-3 mt-2" onclick={showOlderDone}>Show older ({done.older.length}{hasMoreDone ? '+' : ''})</button>
										{/if}
									{/if}
								</div>
							{/if}
						</section>
					{/if}
				</div>
			{/key}
		</div>
	</main>

	{#if selected}
		{@const s = selected}
		<aside bind:this={panelEl} class="task-panel lg:w-[27.5rem] lg:shrink-0" aria-label="Task details" transition:panelReveal>
			<!-- Bottom padding clears the reminder toasts (bottom right), so the panel's end stays reachable. -->
			<div class="px-6 pt-5 lg:sticky lg:top-0 lg:max-h-screen lg:w-[calc(27.5rem-1px)] lg:overflow-y-auto" style="padding-bottom: {toastArea.height + 32}px">
				<TaskPanel
					task={completing.rows[s.id]?.task ?? s}
					{now}
					notes={targets.notes}
					ticking={completing.rows[s.id]?.phase === 'tick'}
					ontoggle={() => void toggle(s)}
					onclose={closePanel}
				/>
			</div>
		</aside>
	{/if}
</div>
