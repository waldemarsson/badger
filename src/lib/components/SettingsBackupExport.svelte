<script lang="ts">
  // Settings › Backup & Restore › Backup.
  import Download   from '@lucide/svelte/icons/download';
  import type { BackupExport } from '#lib/settings-page-state.svelte.js';

  let { backup }: { backup: BackupExport } = $props();
</script>

<section class="panel-card space-y-4">
  <div>
    <h2 class="panel-title">Backup</h2>
    <p class="panel-copy">Export all your data as a compressed backup file. Store it somewhere safe — you can use it to restore your data at any time.</p>
  </div>

  <button class="btn-secondary" onclick={backup.run} disabled={backup.state === 'saving'}>
    <Download size={16} class="mr-2" />
    Export Backup
  </button>

  {#if backup.state === 'success'}
    <div class="alert-panel alert-success">
      <p class="alert-success-title">Backup saved</p>
      <p class="alert-success-copy">Your data has been exported successfully.</p>
    </div>
  {/if}

  {#if backup.state === 'error'}
    <div class="alert-panel alert-error">
      <p class="alert-error-title">Export failed</p>
      <p class="alert-error-copy">{backup.error}</p>
    </div>
  {/if}
</section>
