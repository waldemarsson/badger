<script lang="ts">
  // Settings › Backup & Restore › Restore.
  import X      from '@lucide/svelte/icons/x';
  import FolderOpen from '@lucide/svelte/icons/folder-open';
  import Lock from '@lucide/svelte/icons/lock';
  import { restoreNotice } from '#lib/backup.js';
  import type { BackupRestore } from '#lib/settings-page-state.svelte.js';

  let { restore }: { restore: BackupRestore } = $props();
</script>

<section class="panel-card space-y-4">
  <div>
    <h2 class="panel-title">Restore</h2>
    <p class="panel-copy">Import a backup file to restore your data. Preview the contents before replacing your current data.</p>
  </div>

  {#if restore.state === 'success'}
    <div class="alert-panel alert-success">
      <p class="alert-success-title">Data restored</p>
      <p class="alert-success-copy">Your backup has been applied. All data is now live.</p>
      {#if restoreNotice(restore.report)}
        <p class="alert-success-copy mt-2">{restoreNotice(restore.report)}</p>
      {/if}
    </div>
    <button
      class="text-sm text-slate-500 dark:text-neutral-400 underline hover:text-slate-900 dark:hover:text-neutral-100"
      onclick={restore.clear}
    >Restore another file</button>

  {:else}
    {#if restore.state === 'idle'}
      <button class="btn-secondary" onclick={restore.chooseFile}>
        <FolderOpen size={16} class="mr-2" />
        Choose Backup File
      </button>
      {#if restore.parseError}
        <div class="stack-error">{restore.parseError}</div>
      {/if}

    {:else}
      <!-- preview / restoring / error states -->
      <div class="flex items-center gap-2">
        <span class="text-sm text-slate-600 dark:text-neutral-400">File: </span>
        <span class="text-sm font-semibold text-slate-950 dark:text-neutral-100">{restore.fileName}</span>
        <button class="btn-icon-secondary" onclick={restore.clear} title="Clear">
          <X size={14} />
        </button>
      </div>

      {#if restore.state === 'key'}
        <div class="panel-muted space-y-3">
          <div class="flex items-center gap-2 text-sm text-slate-700 dark:text-neutral-300">
            <Lock size={14} class="text-emerald-600 dark:text-emerald-400" />
            This backup is encrypted. Enter its secret key to read it; Badger uses the key once and doesn't keep it.
          </div>
          <label class="form-label" for="restore-secret-key">Secret key</label>
          <!-- svelte-ignore a11y_autofocus -->
          <input
            id="restore-secret-key"
            class="form-input font-mono"
            type="password"
            autocomplete="off"
            spellcheck="false"
            placeholder="AGE-SECRET-KEY-1…"
            autofocus
            bind:value={restore.key}
            onkeydown={(e) => {
              if (e.key === 'Enter') void restore.submitKey();
              if (e.key === 'Escape') restore.clear();
            }}
          />
          {#if restore.parseError}
            <p class="form-error" role="alert">{restore.parseError}</p>
          {/if}
          <div class="flex gap-2">
            <button class="btn-primary" onclick={restore.submitKey} disabled={restore.keyBusy}>
              {restore.keyBusy ? 'Decrypting…' : 'Decrypt'}
            </button>
            <button class="btn-secondary" onclick={restore.clear} disabled={restore.keyBusy}>Cancel</button>
          </div>
        </div>
      {/if}

      {#if restore.preview}
        <div class="panel-muted">
          <p class="text-xs font-semibold uppercase tracking-[0.18em] text-slate-500 dark:text-neutral-400 mb-3">Backup Contents</p>
          <div class="grid {restore.preview.tasks === null ? 'grid-cols-6' : 'grid-cols-7'} gap-2 py-6 text-center">
            <div class="restore-stat">
              <span class="restore-stat-number">{restore.preview.customers}</span>
              <span class="restore-stat-label">Customers</span>
            </div>
            <div class="restore-stat">
              <span class="restore-stat-number">{restore.preview.projects}</span>
              <span class="restore-stat-label">Projects</span>
            </div>
            <div class="restore-stat">
              <span class="restore-stat-number">{restore.preview.issues}</span>
              <span class="restore-stat-label">Issues</span>
            </div>
            <div class="restore-stat">
              <span class="restore-stat-number">{restore.preview.time_entries}</span>
              <span class="restore-stat-label">Time Entries</span>
            </div>
            <div class="restore-stat">
              <span class="restore-stat-number">{restore.preview.notes}</span>
              <span class="restore-stat-label">Notes</span>
            </div>
            <div class="restore-stat">
              <span class="restore-stat-number">{restore.preview.scripts}</span>
              <span class="restore-stat-label">Scripts</span>
            </div>
            {#if restore.preview.tasks !== null}
              <div class="restore-stat">
                <span class="restore-stat-number">{restore.preview.tasks}</span>
                <span class="restore-stat-label">Tasks</span>
              </div>
            {/if}
          </div>
          {#if restore.preview.tasks === null}
            <p class="text-center text-sm text-slate-600 dark:text-neutral-400">Current tasks are kept: this backup is from before Tasks.</p>
          {/if}
        </div>
      {/if}

      {#if restore.state !== 'key'}
      <div class="alert-panel alert-warning">
        <p class="alert-warning-copy">⚠ This will permanently delete all current data — customers, projects, issues, time entries, tasks, travel, notes, and scripts — and replace it with the backup. A backup from before Tasks keeps your current tasks.</p>
      </div>

      {#if restore.preview && restore.preview.notes === 0 && restore.currentNoteCount > 0}
        <div class="alert-panel alert-warning" role="alert">
          <p class="alert-warning-title">This backup has no notes; restoring deletes your {restore.currentNoteCount} {restore.currentNoteCount === 1 ? 'note' : 'notes'}.</p>
        </div>
      {/if}

      <button
        class="btn-danger"
        onclick={restore.run}
        disabled={restore.state === 'restoring'}
      >
        {restore.state === 'restoring' ? 'Restoring…' : 'Restore Data'}
      </button>
      {/if}

      {#if restore.state === 'error'}
        <div class="alert-panel alert-error">
          <p class="alert-error-title">Restore failed</p>
          <p class="alert-error-copy">{restore.error}</p>
        </div>
      {/if}
    {/if}
  {/if}
</section>
