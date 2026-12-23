<script lang="ts">
  import { onDestroy, tick } from 'svelte';
  import { scale } from 'svelte/transition';
  import { invoke } from '@tauri-apps/api/core';
  import { resolve } from '$app/paths';
  import Cloud from '@lucide/svelte/icons/cloud';
  import CloudAlert from '@lucide/svelte/icons/cloud-alert';
  import CloudCheck from '@lucide/svelte/icons/cloud-check';
  import CloudOff from '@lucide/svelte/icons/cloud-off';
  import CloudUpload from '@lucide/svelte/icons/cloud-upload';
  import {
    cloudSyncLabel,
    cloudSyncState,
    lastSyncedText,
    OFFLINE_NOTE,
    pendingText,
    syncIndicatorLabel,
    waitingGate
  } from '#lib/cloud-sync.js';
  import { cloudSync, refreshCloudSyncStatus } from '#lib/cloud-sync-state.svelte.js';
  import { clock } from '#lib/tasks-state.svelte.js';
  import type { CloudSyncStatus } from '#lib/types.js';

  // The nav bar's iCloud Sync icon and its details popover. Nothing shows while sync is off.

  const status = $derived(cloudSync.status?.enabled ? cloudSync.status : null);
  const view = $derived(status ? cloudSyncState(status, cloudSync.waiting) : null);
  const unsent = $derived(!!status && status.pending > 0);

  const gate = waitingGate((waiting) => (cloudSync.waiting = waiting));
  $effect(() => gate.update(unsent));
  onDestroy(gate.stop);

  let open = $state(false);
  let sending = $state(false);
  let error = $state('');
  let root = $state<HTMLElement>();
  let trigger = $state<HTMLButtonElement>();
  let panel = $state<HTMLElement>();

  async function show() {
    open = true;
    error = '';
    void refreshCloudSyncStatus();
    await tick();
    panel?.focus();
  }

  function close(refocus: boolean) {
    open = false;
    if (refocus) trigger?.focus();
  }

  async function syncNow() {
    sending = true;
    error = '';
    try {
      cloudSync.status = await invoke<CloudSyncStatus>('sync_cloud_now');
    } catch (e) {
      error = String(e);
    } finally {
      sending = false;
    }
  }

  // Capture phase: Esc closes the popover only, not a drawer or dialog under it too.
  function onkeydown(e: KeyboardEvent) {
    if (!open || e.key !== 'Escape') return;
    e.preventDefault();
    e.stopPropagation();
    close(true);
  }

  function onpointerdown(e: PointerEvent) {
    if (open && !root?.contains(e.target as Node)) close(false);
  }

  function onfocusout(e: FocusEvent) {
    if (open && e.relatedTarget instanceof Node && !root?.contains(e.relatedTarget)) close(false);
  }
</script>

<svelte:window onkeydowncapture={onkeydown} onpointerdowncapture={onpointerdown} />

{#if status && view}
  <div class="relative" bind:this={root} {onfocusout}>
    <button
      bind:this={trigger}
      type="button"
      class="nav-link inline-flex h-10 items-center px-3"
      aria-label={syncIndicatorLabel(status, cloudSync.waiting)}
      title={syncIndicatorLabel(status, cloudSync.waiting)}
      aria-haspopup="dialog"
      aria-expanded={open}
      data-sync-state={view}
      onclick={() => (open ? close(true) : show())}
    >
      {#if view === 'synced'}
        <CloudCheck size={16} class="text-slate-400 dark:text-neutral-500" />
      {:else if view === 'waiting'}
        <CloudUpload size={16} class="text-sky-600 dark:text-sky-400" />
      {:else if view === 'offline'}
        <CloudOff size={16} class="text-slate-400 dark:text-neutral-500" />
      {:else if view === 'attention'}
        <CloudAlert size={16} class="text-amber-600 dark:text-amber-400" />
      {:else}
        <Cloud size={16} class="text-slate-400 dark:text-neutral-500" />
      {/if}
    </button>

    {#if open}
      <div
        bind:this={panel}
        role="dialog"
        aria-label="iCloud Sync"
        tabindex="-1"
        class="sync-popover"
        transition:scale={{ start: 0.96, duration: 150 }}
      >
        <div>
          <p class="font-semibold text-slate-950 dark:text-neutral-100" role="status">{cloudSyncLabel(status, cloudSync.waiting)}</p>
          <p class="text-slate-500 dark:text-neutral-400">{lastSyncedText(status.last_sync_at, new Date(clock.ms))}</p>
          {#if status.pending > 0}
            <p class="text-slate-500 dark:text-neutral-400">{pendingText(status.pending)}</p>
          {/if}
        </div>
        {#if view === 'offline'}
          <p class="text-slate-500 dark:text-neutral-400">{OFFLINE_NOTE}</p>
        {:else if view === 'attention'}
          <p class="line-clamp-3 break-words text-amber-800 dark:text-amber-400">{status.error}</p>
        {/if}
        {#if error}
          <p class="form-error" role="alert">{error}</p>
        {/if}
        <div class="flex gap-2">
          <button type="button" class="btn-secondary-sm" onclick={syncNow} disabled={sending || status.syncing}>Sync now</button>
          <a class="btn-secondary-sm" href="{resolve('/settings')}?tab=preferences" onclick={() => close(false)}>Open Settings</a>
        </div>
      </div>
    {/if}
  </div>
{/if}
