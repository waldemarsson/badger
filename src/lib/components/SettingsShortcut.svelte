<script lang="ts">
  // Settings › Preferences: one recorded shortcut (command palette, global shortcut).
  import type { Snippet } from 'svelte';
  import type { ShortcutRecorder } from '#lib/settings-page-state.svelte.js';

  let { title, copy, label, value, recorder, action }: {
    title: string;
    copy: string;
    label: string;
    /** The current shortcut as shown on the button. */
    value: string;
    recorder: ShortcutRecorder;
    /** Reset or turn off, beside the button while it isn't recording. */
    action: Snippet;
  } = $props();
</script>

<section class="panel-card mt-4 space-y-4">
  <div>
    <h2 class="panel-title">{title}</h2>
    <p class="panel-copy">{copy}</p>
  </div>

  <div class="flex flex-wrap items-center gap-2">
    <button
      type="button"
      class="inline-flex min-w-[9rem] items-center justify-center rounded-lg px-4 py-2 font-mono text-sm font-medium ring-1 transition {recorder.recording
        ? 'bg-sky-50 text-sky-700 ring-2 ring-sky-400 dark:bg-sky-500/10 dark:text-sky-300 dark:ring-sky-400'
        : 'bg-white text-slate-800 ring-slate-200 hover:ring-slate-300 dark:bg-neutral-800 dark:text-neutral-100 dark:ring-neutral-700 dark:hover:ring-neutral-600'}"
      aria-label="{label} — click, then press the new combination"
      onclick={recorder.start}
      onkeydown={recorder.onKeydown}
      onblur={recorder.stop}
    >
      {recorder.recording ? 'Press shortcut…' : value}
    </button>
    {#if recorder.recording}
      <span class="text-xs text-slate-500 dark:text-neutral-400">Esc to cancel</span>
    {:else}
      {@render action()}
    {/if}
  </div>

  {#if recorder.error}
    <p class="form-error">{recorder.error}</p>
  {/if}
</section>
