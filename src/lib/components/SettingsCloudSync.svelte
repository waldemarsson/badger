<script lang="ts">
  // Settings › Preferences › iCloud Sync.
  import Cloud from '@lucide/svelte/icons/cloud';
  import RefreshCw from '@lucide/svelte/icons/refresh-cw';
  import { cloudSyncLabel, cloudSyncState, lastSyncedText, OFFLINE_NOTE } from '#lib/cloud-sync.js';
  import { cloudSync } from '#lib/cloud-sync-state.svelte.js';
  import type { CloudSyncActions } from '#lib/settings-page-state.svelte.js';
  import { clock } from '#lib/tasks-state.svelte.js';

  let { actions }: { actions: CloudSyncActions } = $props();

  const cloudStatus = $derived(cloudSync.status);
  const cloudState = $derived(cloudStatus ? cloudSyncState(cloudStatus, cloudSync.waiting) : null);
</script>

<section class="panel-card mt-4 space-y-4" aria-labelledby="cloud-sync-title">
  <div class="flex items-start justify-between gap-3">
    <div>
      <h2 id="cloud-sync-title" class="panel-title">iCloud Sync</h2>
      <p class="panel-copy">Keeps tasks, reminders, notes, folders, handovers, appearance and the hours target the same on this Mac and Badger on your iPhone, through your private iCloud. Time entries, customers, projects and the scratchpad stay on this Mac.</p>
    </div>
    {#if cloudStatus && cloudState}
      <span
        class="semantic-pill"
        class:semantic-pill-ready={cloudState === 'synced' && !cloudStatus.syncing}
        class:semantic-pill-busy={cloudStatus.enabled && (cloudStatus.syncing || cloudState === 'first' || cloudState === 'waiting')}
        class:semantic-pill-warn={cloudState === 'attention' && !cloudStatus.syncing}
        role="status"
      >{cloudSyncLabel(cloudStatus, cloudSync.waiting)}</span>
    {/if}
  </div>

  {#if !cloudStatus}
    <p class="text-sm text-slate-500 dark:text-neutral-400">Loading…</p>
  {:else}
    {#if cloudState === 'attention'}
      <div class="alert-panel alert-warning" role="alert">
        <p class="alert-warning-title">iCloud Sync couldn't finish</p>
        <p class="alert-warning-copy">{cloudStatus.error} Changes stay on this Mac and sync once it works again.</p>
      </div>
    {:else if cloudState === 'offline'}
      <p class="text-sm text-slate-500 dark:text-neutral-400">{OFFLINE_NOTE}</p>
    {/if}

    {#if cloudStatus.enabled}
      <p class="text-sm text-slate-500 dark:text-neutral-400">{lastSyncedText(cloudStatus.last_sync_at, new Date(clock.ms))}</p>
    {/if}

    <div class="flex flex-wrap items-center gap-2">
      {#if cloudStatus.enabled}
        <button type="button" class="btn-primary gap-1.5" onclick={() => actions.run('sync')} disabled={actions.busy !== '' || cloudStatus.syncing}>
          <RefreshCw size={16} class={actions.busy === 'sync' || cloudStatus.syncing ? 'animate-spin' : ''} /> {actions.busy === 'sync' || cloudStatus.syncing ? 'Syncing…' : 'Sync now'}
        </button>
        <button type="button" class="btn-secondary" onclick={() => actions.run('off')} disabled={actions.busy !== ''}>
          {actions.busy === 'off' ? 'Turning off…' : 'Turn off'}
        </button>
      {:else}
        <button type="button" class="btn-primary gap-1.5" onclick={() => actions.run('on')} disabled={actions.busy !== ''}>
          <Cloud size={16} /> {actions.busy === 'on' ? 'Checking iCloud…' : 'Turn on iCloud Sync'}
        </button>
      {/if}
    </div>
  {/if}

  {#if actions.error}
    <p class="form-error" role="alert">{actions.error}</p>
  {/if}
</section>
