<script lang="ts">
  // Settings › Preferences › Updates.
  import { fade } from 'svelte/transition';
  import type { AppUpdates } from '#lib/settings-page-state.svelte.js';
  import { updater } from '#lib/updater-state.svelte.js';

  let { updates }: { updates: AppUpdates } = $props();

  const availableUpdate = $derived(updater.available);
</script>

<section class="panel-card mt-4 space-y-4" aria-labelledby="updates-title">
  <div>
    <h2 id="updates-title" class="panel-title">Updates</h2>
    <p class="panel-copy">Badger looks for new releases on GitHub when it starts. Updates are signed and verified before they install.</p>
  </div>

  {#if availableUpdate}
    <div class="rounded-xl bg-sky-50 p-4 ring-1 ring-sky-200 dark:bg-sky-500/10 dark:ring-sky-500/20" in:fade={{ duration: 150 }}>
      <p class="text-sm font-medium text-sky-900 dark:text-sky-300">Badger {availableUpdate.version} is available</p>
      <p class="mt-0.5 text-xs text-sky-700 dark:text-sky-400">You have {availableUpdate.current_version}. Unsaved notes are saved before Badger restarts.</p>
      {#if availableUpdate.notes}
        <p class="mt-3 max-h-40 overflow-y-auto whitespace-pre-line text-sm text-slate-700 dark:text-neutral-300">{availableUpdate.notes}</p>
      {/if}
      <div class="mt-3 flex flex-wrap items-center gap-3">
        <button
          type="button"
          class="btn-primary"
          onclick={updates.install}
          disabled={updates.state === 'installing'}
        >{updates.state === 'installing' ? 'Installing…' : 'Install and restart'}</button>
        {#if updates.state === 'installing'}
          <span class="text-xs text-slate-500 dark:text-neutral-400">Downloading and verifying — Badger restarts when done</span>
        {/if}
      </div>
    </div>
  {:else}
    <div class="flex flex-wrap items-center gap-3">
      <p class="text-sm text-slate-600 dark:text-neutral-300">Version {updates.version || '…'}</p>
      <button
        type="button"
        class="btn-secondary"
        onclick={updates.check}
        disabled={updates.state === 'checking'}
      >{updates.state === 'checking' ? 'Checking…' : 'Check for updates'}</button>
      {#if updates.state === 'current'}
        <span class="text-xs text-emerald-600 dark:text-emerald-400">Up to date</span>
      {/if}
    </div>
  {/if}

  {#if updates.error}
    <p class="form-error" role="alert">{updates.error}</p>
  {/if}
</section>
