<script lang="ts">
  // Settings › Preferences › Search index.
  import { formatBytes } from '#lib/notes.js';
  import type { SearchIndex } from '#lib/settings-page-state.svelte.js';

  let { index }: { index: SearchIndex } = $props();
</script>

<section class="panel-card mt-4 space-y-4">
  <div>
    <h2 class="panel-title">Search index</h2>
    <p class="panel-copy">Notes search uses an index that updates as you write. Rebuild it if search results look wrong.</p>
  </div>

  <div class="flex flex-wrap items-center gap-3">
    <p class="text-sm text-slate-600 dark:text-neutral-300">
      {#if index.stats}
        {index.stats.notes} {index.stats.notes === 1 ? 'note' : 'notes'} · {formatBytes(index.stats.bytes)}
      {:else if !index.error}
        Loading…
      {/if}
    </p>
    <button
      type="button"
      class="btn-secondary"
      onclick={index.rebuild}
      disabled={index.state === 'rebuilding'}
    >{index.state === 'rebuilding' ? 'Rebuilding…' : 'Rebuild'}</button>
    {#if index.state === 'rebuilt'}
      <span class="text-xs text-emerald-600 dark:text-emerald-400">Rebuilt</span>
    {/if}
  </div>

  {#if index.error}
    <p class="form-error" role="alert">{index.error}</p>
  {/if}
</section>
