<script lang="ts">
  // Settings › Preferences › Semantic search.
  import { fade } from 'svelte/transition';
  import Download   from '@lucide/svelte/icons/download';
  import Sparkles from '@lucide/svelte/icons/sparkles';
  import { formatBytes } from '#lib/notes.js';
  import { downloadPercent, semanticStatusLabel } from '#lib/semantic.js';
  import { semantic } from '#lib/semantic-state.svelte.js';
  import type { SemanticActions } from '#lib/settings-page-state.svelte.js';

  let { actions }: { actions: SemanticActions } = $props();

  const semanticStatus = $derived(semantic.status);

  function focusOnMount(node: HTMLElement) {
    node.focus();
  }
</script>

<section class="panel-card mt-4 space-y-4" aria-labelledby="semantic-title">
  <div class="flex items-start justify-between gap-3">
    <div>
      <h2 id="semantic-title" class="panel-title">Semantic search</h2>
      <p class="panel-copy">Finds notes by meaning as well as by words, across Swedish and English. The model runs on this Mac; it downloads once (about {formatBytes(semanticStatus?.download_bytes ?? 0)}) from Hugging Face.</p>
    </div>
    {#if semanticStatus}
      <span
        class="semantic-pill"
        class:semantic-pill-ready={semanticStatus.state === 'ready'}
        class:semantic-pill-busy={semanticStatus.state === 'downloading' || semanticStatus.state === 'loading' || semanticStatus.state === 'indexing'}
        class:semantic-pill-error={semanticStatus.state === 'error'}
        role="status"
      >{semanticStatusLabel(semanticStatus)}</span>
    {/if}
  </div>

  {#if !semanticStatus}
    <p class="text-sm text-slate-500 dark:text-neutral-400">Loading…</p>
  {:else}
    {#if semanticStatus.state === 'downloading' || semanticStatus.state === 'indexing'}
      {@const percent = semanticStatus.state === 'downloading'
        ? downloadPercent(semanticStatus)
        : semanticStatus.indexing_total ? Math.floor((semanticStatus.indexing_done / semanticStatus.indexing_total) * 100) : 0}
      <div class="space-y-1.5" in:fade={{ duration: 150 }}>
        <div class="semantic-progress" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow={percent} aria-label={semanticStatusLabel(semanticStatus)}>
          <div class="semantic-progress-bar" style:width="{percent}%"></div>
        </div>
        <p class="text-xs text-slate-500 dark:text-neutral-400">
          {#if semanticStatus.state === 'downloading'}
            {formatBytes(semanticStatus.downloaded_bytes)} of {formatBytes(semanticStatus.download_bytes)}
          {:else}
            Indexing notes: {semanticStatus.indexing_done} of {semanticStatus.indexing_total}. Search already uses what is indexed.
          {/if}
        </p>
      </div>
    {/if}

    {#if semanticStatus.state === 'error'}
      <div class="alert-panel alert-error" role="alert">
        <p class="alert-error-title">Semantic search is unavailable</p>
        <p class="alert-error-copy">{semanticStatus.error}</p>
      </div>
    {/if}

    {@const installed = semanticStatus.state !== 'off' && semanticStatus.state !== 'downloading' && semanticStatus.model_bytes > 0}
    <dl class="semantic-facts">
      <div><dt>Model</dt><dd>{semanticStatus.model_name}{installed ? ` · ${formatBytes(semanticStatus.model_bytes)}` : ''}</dd></div>
      {#if installed}
        <div><dt>Index</dt><dd>{semanticStatus.indexed_notes} of {semanticStatus.notes} {semanticStatus.notes === 1 ? 'note' : 'notes'} · {formatBytes(semanticStatus.index_bytes)}</dd></div>
      {/if}
    </dl>

    <div class="flex flex-wrap items-center gap-2">
      {#if semanticStatus.state === 'off'}
        <button type="button" class="btn-primary gap-1.5" onclick={() => actions.run('enable', 'enable_semantic_search')} disabled={actions.busy !== ''}>
          <Download size={16} /> {actions.busy === 'enable' ? 'Starting…' : 'Download and turn on'}
        </button>
      {:else if semanticStatus.state === 'downloading'}
        <button type="button" class="btn-secondary" onclick={() => actions.run('cancel', 'cancel_semantic_download')} disabled={actions.busy !== ''}>Cancel download</button>
      {:else if semanticStatus.state === 'error'}
        <button type="button" class="btn-primary gap-1.5" onclick={() => actions.run('enable', 'enable_semantic_search')} disabled={actions.busy !== ''}>
          <Download size={16} /> {actions.busy === 'enable' ? 'Starting…' : semanticStatus.model_bytes > 0 ? 'Retry' : 'Download again'}
        </button>
      {:else if semanticStatus.state === 'ready'}
        <button type="button" class="btn-secondary" onclick={() => actions.run('rebuild', 'rebuild_semantic_index')} disabled={actions.busy !== ''}>
          {actions.busy === 'rebuild' ? 'Rebuilding…' : 'Rebuild'}
        </button>
      {/if}
      {#if semanticStatus.state !== 'off' && semanticStatus.state !== 'downloading'}
        {#if actions.confirmingRemove}
          <!-- svelte-ignore a11y_no_static_element_interactions -->
          <div class="flex items-center gap-1.5" onkeydown={(e) => { if (e.key === 'Escape') actions.confirmingRemove = false; }} in:fade={{ duration: 150 }}>
            <span class="text-xs font-medium text-red-700 dark:text-red-300">Delete the model and all vectors?</span>
            <button type="button" class="btn-danger-sm" use:focusOnMount onclick={() => actions.run('remove', 'remove_semantic_model')} disabled={actions.busy !== ''}>
              {actions.busy === 'remove' ? 'Removing…' : 'Remove'}
            </button>
            <button type="button" class="btn-secondary-sm" onclick={() => (actions.confirmingRemove = false)}>Cancel</button>
          </div>
        {:else}
          <button type="button" class="btn-secondary" onclick={() => (actions.confirmingRemove = true)} disabled={actions.busy !== ''}>Remove model</button>
        {/if}
      {/if}
      {#if semanticStatus.state === 'ready' && actions.busy === ''}
        <span class="inline-flex items-center gap-1 text-xs text-emerald-600 dark:text-emerald-400"><Sparkles size={12} /> Notes search and ⌘K include related notes</span>
      {/if}
    </div>
  {/if}

  {#if actions.error}
    <p class="form-error" role="alert">{actions.error}</p>
  {/if}
</section>
