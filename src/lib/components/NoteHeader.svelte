<script lang="ts">
	// The open note's header: title, dates, save state and actions. The page owns the note, its
	// title draft and what each action does.
	import type { Snippet } from 'svelte';
	import { fade } from 'svelte/transition';
	import BookOpen from '@lucide/svelte/icons/book-open';
	import Braces from '@lucide/svelte/icons/braces';
	import Check from '@lucide/svelte/icons/check';
	import CircleHelp from '@lucide/svelte/icons/circle-question-mark';
	import Copy from '@lucide/svelte/icons/copy';
	import FolderInput from '@lucide/svelte/icons/folder-input';
	import PencilLine from '@lucide/svelte/icons/pencil-line';
	import Pin from '@lucide/svelte/icons/pin';
	import Trash2 from '@lucide/svelte/icons/trash';
	import { folderPath, type FolderTree } from '#lib/folders.js';
	import type { JsonFormatMode } from '#lib/json-format.js';
	import type { SaveStatus } from '#lib/note-save-queue.js';
	import { formatNoteDate } from '#lib/notes.js';
	import type { NoteReadView, NotesGuideState } from '#lib/notes-page-state.svelte.js';
	import type { Note, NoteKind } from '#lib/types.js';

	let {
		note,
		tree,
		view,
		guide,
		saveStatus,
		titleDraft = $bindable(),
		titleError,
		confirmingDelete = $bindable(),
		alerts,
		ontitlekeydown,
		oncommit,
		onkind,
		onformat,
		oncopy,
		onread,
		onguide,
		onmove,
		onpin,
		onconfirmdelete,
		ondelete
	}: {
		note: Note;
		tree: FolderTree;
		view: NoteReadView;
		guide: NotesGuideState;
		saveStatus: SaveStatus;
		titleDraft: string;
		titleError: string;
		confirmingDelete: boolean;
		/** Errors about this note, under the title. */
		alerts: Snippet;
		ontitlekeydown: (e: KeyboardEvent) => void;
		/** The title lost focus. */
		oncommit: () => void;
		onkind: (kind: NoteKind) => void;
		onformat: (mode: JsonFormatMode) => void;
		oncopy: () => void;
		onread: () => void;
		onguide: () => void;
		onmove: () => void;
		onpin: () => void;
		onconfirmdelete: () => void;
		ondelete: () => void;
	} = $props();

	let titleInput = $state<HTMLInputElement>();

	export function titleFocused(): boolean {
		return !!titleInput && document.activeElement === titleInput;
	}

	export function focusTitle(): void {
		titleInput?.focus();
		titleInput?.select();
	}

	function onConfirmKeydown(e: KeyboardEvent): void {
		if (e.key === 'Escape') {
			e.preventDefault();
			confirmingDelete = false;
		}
	}

	function autofocus(node: HTMLElement): void {
		node.focus();
	}
</script>

<!-- min-h-14 (border included) matches the search bar's h-14. -->
<header class="flex min-h-14 shrink-0 flex-col justify-center border-b border-slate-100 px-6 dark:border-neutral-800">
	<div class="flex items-center gap-3">
		<input
			bind:this={titleInput}
			bind:value={titleDraft}
			class="note-title-input"
			class:note-title-input-error={titleError}
			placeholder="Untitled"
			aria-label="Note title"
			aria-invalid={titleError ? 'true' : undefined}
			autocomplete="off"
			spellcheck="false"
			onkeydown={ontitlekeydown}
			onblur={() => oncommit()}
		/>
		<span class={['note-dates', guide.hidesDates && '!hidden']} title="Created {note.created_at.replace('T', ' ').slice(0, 16)} · Modified {note.updated_at.replace('T', ' ').slice(0, 16)}">
			Created {formatNoteDate(note.created_at, new Date())}
			<span aria-hidden="true">·</span>
			Modified {formatNoteDate(note.updated_at, new Date())}
		</span>
		<span class="note-save-state" aria-live="polite">
			{#if saveStatus === 'error'}
				<span class="text-red-600 dark:text-red-400">Not saved</span>
			{:else if saveStatus === 'saving' || saveStatus === 'pending'}
				<span class="h-1.5 w-1.5 animate-pulse rounded-full bg-sky-500 dark:bg-sky-400"></span>
				Saving…
			{:else}
				<Check size={13} class="text-emerald-500 dark:text-emerald-400" />
				Saved
			{/if}
		</span>
		{#if confirmingDelete}
			<!-- svelte-ignore a11y_no_static_element_interactions -->
			<div class="flex shrink-0 items-center gap-1.5" onkeydown={onConfirmKeydown} in:fade={{ duration: 150 }}>
				<span class="text-xs font-medium text-red-700 dark:text-red-300">Delete this note?</span>
				<button type="button" class="btn-danger-sm" use:autofocus onclick={ondelete}>Delete</button>
				<button type="button" class="btn-secondary-sm" onclick={() => (confirmingDelete = false)}>Cancel</button>
			</div>
		{:else}
			<div class="flex shrink-0 items-center gap-0.5">
				{#if note.kind === 'json'}
					<button type="button" class="json-action" title="Format JSON (⇧⌥F)" onclick={() => onformat('format')}>Format</button>
					<button type="button" class="json-action" title="Minify JSON" onclick={() => onformat('minify')}>Minify</button>
				{/if}
				<!-- Pressed: a JSON note. The text never changes when switching. -->
				<button
					type="button"
					class="btn-icon-ghost {note.kind === 'json' ? 'text-sky-600 dark:text-sky-400' : ''}"
					title={note.kind === 'json' ? 'JSON note: switch to Markdown' : 'Switch to JSON'}
					aria-label={note.kind === 'json' ? 'Switch note to Markdown' : 'Switch note to JSON'}
					aria-pressed={note.kind === 'json'}
					onclick={() => onkind(note.kind === 'json' ? 'markdown' : 'json')}
				>
					<Braces size={16} />
				</button>
				{#if note.kind === 'markdown'}
					<button
						type="button"
						class="btn-icon-ghost"
						title={view.copied ? 'Copied' : 'Copy as HTML'}
						aria-label={view.copied ? 'Copied as HTML' : 'Copy as HTML'}
						onclick={oncopy}
					>
						{#if view.copied}
							<span class="inline-flex text-emerald-500 dark:text-emerald-400" in:fade={{ duration: 150 }}><Check size={16} /></span>
						{:else}
							<Copy size={16} />
						{/if}
					</button>
					<button
						type="button"
						class="btn-icon-ghost {view.reading ? 'text-sky-600 dark:text-sky-400' : ''}"
						title={view.reading ? 'Edit (⌘E)' : 'Read (⌘E)'}
						aria-label={view.reading ? 'Edit note' : 'Read note'}
						aria-pressed={view.reading}
						onclick={() => onread()}
					>
						{#if view.reading}<PencilLine size={16} />{:else}<BookOpen size={16} />{/if}
					</button>
				{/if}
				<button
					type="button"
					class="btn-icon-ghost {guide.open ? 'bg-sky-50 text-sky-600 dark:bg-sky-500/10 dark:text-sky-400' : ''}"
					title="Notes guide (⇧⌘H)"
					aria-label="Notes guide"
					aria-pressed={guide.open}
					onmousedown={(e) => e.preventDefault()}
					onclick={onguide}
				>
					<CircleHelp size={16} />
				</button>
				<button
					type="button"
					class="btn-icon-ghost"
					title={note.folder_id !== null && tree.byId.has(note.folder_id) ? `Move to… (in ${folderPath(tree.byId, note.folder_id)})` : 'Move to…'}
					aria-label="Move note to…"
					onclick={onmove}
				>
					<FolderInput size={16} />
				</button>
				<button
					type="button"
					class="btn-icon-ghost {note.pinned ? 'text-amber-500 dark:text-amber-400' : ''}"
					title={note.pinned ? 'Unpin' : 'Pin to top'}
					aria-label={note.pinned ? 'Unpin note' : 'Pin note'}
					aria-pressed={note.pinned}
					onclick={onpin}
				>
					<Pin size={16} class={note.pinned ? 'fill-current' : ''} />
				</button>
				<button
					type="button"
					class="btn-icon-ghost-danger"
					title="Delete note"
					aria-label="Delete note"
					onclick={onconfirmdelete}
				>
					<Trash2 size={16} />
				</button>
			</div>
		{/if}
	</div>
	{#if titleError}
		<p class="form-error -mt-1.5 pb-2" role="alert" transition:fade={{ duration: 150 }}>{titleError}</p>
	{/if}
	{@render alerts()}
</header>
