<script lang="ts">
  // Settings › Preferences › Hours target.
  import type { HoursTarget } from '#lib/settings-page-state.svelte.js';
  import { formatHours } from '#lib/today.js';

  let { target }: { target: HoursTarget } = $props();

  function onKeydown(e: KeyboardEvent) {
    if (e.key === 'Enter') {
      e.preventDefault();
      void target.save();
    } else if (e.key === 'Escape') {
      target.revert();
    }
  }
</script>

<section class="panel-card mt-4 space-y-4">
  <div>
    <h2 class="panel-title">Hours target</h2>
    <p class="panel-copy">Daily hours for Today's progress bars. The week target is five workdays. Set 0 to turn progress off.</p>
  </div>

  <div class="flex flex-wrap items-end gap-2">
    <div>
      <label class="form-label mb-2" for="daily-target">Daily target</label>
      <div class="relative w-32">
        <input
          id="daily-target"
          class="form-input pr-8"
          type="text"
          inputmode="decimal"
          autocomplete="off"
          bind:value={target.draft}
          oninput={() => { target.error = ''; if (target.state === 'saved') target.state = 'idle'; }}
          onkeydown={onKeydown}
          disabled={target.state === 'loading' || target.state === 'saving'}
          aria-invalid={target.error ? 'true' : undefined}
          aria-describedby={target.error ? 'daily-target-error' : undefined}
        />
        <span class="pointer-events-none absolute inset-y-0 right-3 flex items-center text-sm text-slate-400 dark:text-neutral-500">h</span>
      </div>
    </div>
    <button
      type="button"
      class="btn-secondary"
      onclick={target.save}
      disabled={target.state === 'loading' || target.state === 'saving'}
    >{target.state === 'saving' ? 'Saving…' : 'Save'}</button>
    {#if target.state === 'saved'}
      <span class="pb-2 text-xs text-emerald-600 dark:text-emerald-400">
        {target.saved === 0 ? 'Saved — progress off' : `Saved — ${formatHours((target.saved ?? 0) * 5)} h per week`}
      </span>
    {/if}
  </div>

  {#if target.error}
    <p id="daily-target-error" class="form-error">{target.error}</p>
  {/if}
</section>
