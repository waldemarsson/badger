<script lang="ts">
  import { onMount } from 'svelte';
  import CustomerProjects from '#lib/components/CustomerProjects.svelte';
  import AutomaticBackups from '#lib/components/AutomaticBackups.svelte';
  import SettingsAppearance from '#lib/components/SettingsAppearance.svelte';
  import SettingsBackupExport from '#lib/components/SettingsBackupExport.svelte';
  import SettingsCloudSync from '#lib/components/SettingsCloudSync.svelte';
  import SettingsDeveloper from '#lib/components/SettingsDeveloper.svelte';
  import SettingsHoursTarget from '#lib/components/SettingsHoursTarget.svelte';
  import SettingsRestore from '#lib/components/SettingsRestore.svelte';
  import SettingsSearchIndex from '#lib/components/SettingsSearchIndex.svelte';
  import SettingsSemanticSearch from '#lib/components/SettingsSemanticSearch.svelte';
  import SettingsShortcut from '#lib/components/SettingsShortcut.svelte';
  import SettingsUpdates from '#lib/components/SettingsUpdates.svelte';
  import { DEFAULT_SHORTCUT, formatShortcut } from '#lib/palette.js';
  import { formatBackupDate, formatBackupSize } from '#lib/backup.js';
  import { palette } from '#lib/palette-state.svelte.js';
  import {
    AppUpdates,
    BackupExport,
    BackupRestore,
    CloudSyncActions,
    DemoSeed,
    GlobalShortcut,
    HoursTarget,
    paletteShortcutRecorder,
    SearchIndex,
    SemanticActions,
    ThemeSetting,
  } from '#lib/settings-page-state.svelte.js';
  import { page } from '$app/state';
  import { afterNavigate } from '$app/navigation';
  import { refreshSemanticStatus } from '#lib/semantic-state.svelte.js';
  import { updater } from '#lib/updater-state.svelte.js';

  type Tab = 'customers' | 'preferences' | 'backup' | 'dev';
  let activeTab = $state<Tab>('customers');

  // Created here, not in the sections: a section unmounts on every tab switch and its state
  // (a picked restore file, a typed key, a running action) has to survive that.
  const themeSetting = new ThemeSetting();
  const searchIndex = new SearchIndex();
  const semanticActions = new SemanticActions();
  const updates = new AppUpdates();
  const cloudActions = new CloudSyncActions();
  const hoursTarget = new HoursTarget();
  const paletteRecorder = paletteShortcutRecorder();
  const globalShortcut = new GlobalShortcut();
  const backupExport = new BackupExport();
  const demoSeed = new DemoSeed();
  const restore = new BackupRestore();

  function showPreferences() {
    activeTab = 'preferences';
    void searchIndex.load();
    void refreshSemanticStatus();
  }

  // The notes search hint and the sync popover link to ?tab=preferences, the latter also from
  // this page. A pending update (gear dot) opens it too.
  afterNavigate(() => {
    if (page.url.searchParams.get('tab') === 'preferences' || updater.available) showPreferences();
  });

  onMount(() => {
    void hoursTarget.load();
    globalShortcut.load();
    updates.loadVersion();
    return () => {
      palette.recording = false;
    };
  });
</script>

<div class="page-shell">
  <div class="page-view">

    <h1 class="sr-only">Settings</h1>

    <!-- Tab bar -->
    <div class="mb-4 flex gap-1 border-b border-slate-200 dark:border-neutral-800">
      <button
        class="border-0 bg-transparent px-4 py-2 text-sm font-medium transition {activeTab === 'customers'
          ? 'border-b-2 border-slate-900 text-slate-900 dark:border-neutral-100 dark:text-neutral-100'
          : 'text-slate-500 dark:text-neutral-400 hover:text-slate-800 dark:hover:text-neutral-200'}"
        onclick={() => activeTab = 'customers'}
      >Customers &amp; Projects</button>
      <button
        class="border-0 bg-transparent px-4 py-2 text-sm font-medium transition {activeTab === 'preferences'
          ? 'border-b-2 border-slate-900 text-slate-900 dark:border-neutral-100 dark:text-neutral-100'
          : 'text-slate-500 dark:text-neutral-400 hover:text-slate-800 dark:hover:text-neutral-200'}"
        onclick={showPreferences}
      >Preferences</button>
      <button
        class="border-0 bg-transparent px-4 py-2 text-sm font-medium transition {activeTab === 'backup'
          ? 'border-b-2 border-slate-900 text-slate-900 dark:border-neutral-100 dark:text-neutral-100'
          : 'text-slate-500 dark:text-neutral-400 hover:text-slate-800 dark:hover:text-neutral-200'}"
        onclick={() => activeTab = 'backup'}
      >Backup &amp; Restore</button>
      {#if import.meta.env.DEV}
      <button
        class="border-0 bg-transparent px-4 py-2 text-sm font-medium transition {activeTab === 'dev'
          ? 'border-b-2 border-amber-500 text-amber-600 dark:text-amber-400'
          : 'text-amber-500/70 dark:text-amber-400/70 hover:text-amber-600 dark:hover:text-amber-400'}"
        onclick={() => activeTab = 'dev'}
      >Developer Tools</button>
      {/if}
    </div>

    {#if activeTab === 'customers'}
      <CustomerProjects />

    {:else if activeTab === 'preferences'}
      <SettingsAppearance setting={themeSetting} />
      <SettingsHoursTarget target={hoursTarget} />
      <SettingsCloudSync actions={cloudActions} />
      <SettingsShortcut
        title="Command palette"
        copy="Opens quick add and navigation from anywhere in the app. Needs ⌘, ⌃ or ⌥."
        label="Command palette shortcut"
        value={formatShortcut(palette.shortcut)}
        recorder={paletteRecorder}
      >
        {#snippet action()}
          {#if palette.shortcut !== DEFAULT_SHORTCUT}
            <button type="button" class="btn-secondary-sm" onclick={() => paletteRecorder.save(DEFAULT_SHORTCUT)}>
              Reset to {formatShortcut(DEFAULT_SHORTCUT)}
            </button>
          {/if}
        {/snippet}
      </SettingsShortcut>
      <SettingsShortcut
        title="Global shortcut"
        copy="Opens the command palette over any app, without bringing up the Badger window. Needs ⌘, ⌃ or ⌥."
        label="Global shortcut"
        value={globalShortcut.value ? formatShortcut(globalShortcut.value) : 'Off'}
        recorder={globalShortcut.recorder}
      >
        {#snippet action()}
          {#if globalShortcut.value}
            <button type="button" class="btn-secondary-sm" onclick={() => globalShortcut.recorder.save(null)}>Turn off</button>
          {/if}
        {/snippet}
      </SettingsShortcut>
      <SettingsSearchIndex index={searchIndex} />
      <SettingsSemanticSearch actions={semanticActions} />
      <SettingsUpdates {updates} />

    {:else if activeTab === 'backup'}
      <div class="space-y-4">

        <AutomaticBackups formatDate={formatBackupDate} formatSize={formatBackupSize} />
        <SettingsBackupExport backup={backupExport} />
        <SettingsRestore {restore} />

      </div>
    {:else if activeTab === 'dev'}
      <SettingsDeveloper seed={demoSeed} />
    {/if}

  </div>

</div>
