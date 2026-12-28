// State behind the Settings sections. The Settings page creates one of each, so it survives
// tab switches and goes away with the page: never make these module-level, a restore holds a
// secret key and a whole backup.
/* eslint-disable svelte/prefer-svelte-reactivity -- it flags every Date in an exported class; the one here is not */
import { invoke } from '@tauri-apps/api/core';
import { getVersion } from '@tauri-apps/api/app';
import { save, open } from '@tauri-apps/plugin-dialog';
import { parseBackupPreview, type RestorePreview } from '#lib/backup.js';
import { cloudSync, inbound } from '#lib/cloud-sync-state.svelte.js';
import { runFlushHandlers } from '#lib/flush-guard.js';
import { recorderProblem, shortcutFromEvent } from '#lib/palette.js';
import { palette } from '#lib/palette-state.svelte.js';
import { playgroundRestored } from '#lib/playground-state.svelte.js';
import { scratchpadRestored } from '#lib/scratchpad-state.svelte.js';
import { refreshSemanticStatus, semantic } from '#lib/semantic-state.svelte.js';
import type { ThemeMode } from '#lib/theme.js';
import { applyTheme, theme } from '#lib/theme-state.svelte.js';
import { formatHours, parseDailyTarget } from '#lib/today.js';
import type { CloudSyncStatus, RestoreReport, SearchIndexStats, SemanticStatus } from '#lib/types.js';
import { checkForUpdate } from '#lib/updater-state.svelte.js';

// Methods passed as event handlers are arrow fields, so they keep `this`.

// ── Appearance ────────────────────────────────────────────────────────────────

export class ThemeSetting {
  error = $state('');

  /** Applies instantly, then persists; reverts if saving fails. */
  async choose(mode: ThemeMode) {
    const previous = theme.mode;
    if (mode === previous) return;
    this.error = '';
    applyTheme(mode);
    try {
      await invoke<string>('set_theme', { theme: mode });
    } catch (e) {
      applyTheme(previous);
      this.error = String(e);
    }
  }
}

// ── Search index ──────────────────────────────────────────────────────────────

export class SearchIndex {
  stats = $state<SearchIndexStats | null>(null);
  state = $state<'idle' | 'rebuilding' | 'rebuilt'>('idle');
  error = $state('');

  async load() {
    if (this.state === 'rebuilding') return;
    this.state = 'idle';
    this.error = '';
    try {
      this.stats = await invoke<SearchIndexStats>('search_index_stats');
    } catch (e) {
      this.error = String(e);
    }
  }

  rebuild = async () => {
    this.state = 'rebuilding';
    this.error = '';
    try {
      this.stats = await invoke<SearchIndexStats>('rebuild_search_index');
      this.state = 'rebuilt';
    } catch (e) {
      this.error = String(e);
      this.state = 'idle';
    }
  };
}

// ── Semantic search ───────────────────────────────────────────────────────────

type SemanticAction = 'enable' | 'cancel' | 'remove' | 'rebuild';

/** Status comes from the shared watch (Rust status events); actions reply with a fresh one. */
export class SemanticActions {
  busy = $state<'' | SemanticAction>('');
  error = $state('');
  confirmingRemove = $state(false);

  async run(kind: SemanticAction, command: string) {
    this.busy = kind;
    this.error = '';
    try {
      const next = await invoke<SemanticStatus | null>(command);
      if (next) semantic.status = next;
      else await refreshSemanticStatus();
    } catch (e) {
      this.error = String(e);
    } finally {
      this.busy = '';
      this.confirmingRemove = false;
    }
  }
}

// ── Updates ───────────────────────────────────────────────────────────────────

/**
 * The launch check (root layout) may already have found an update; install_update only
 * returns on failure, because on success Badger restarts.
 */
export class AppUpdates {
  version = $state('');
  state = $state<'idle' | 'checking' | 'current' | 'installing'>('idle');
  error = $state('');

  loadVersion() {
    getVersion().then((v) => (this.version = v)).catch(() => {});
  }

  check = async () => {
    this.state = 'checking';
    this.error = '';
    try {
      this.state = (await checkForUpdate()) ? 'idle' : 'current';
    } catch (e) {
      this.error = String(e);
      this.state = 'idle';
    }
  };

  install = async () => {
    this.state = 'installing';
    this.error = '';
    try {
      await invoke('install_update');
    } catch (e) {
      this.error = String(e);
      this.state = 'idle';
    }
  };
}

// ── iCloud Sync ───────────────────────────────────────────────────────────────

/**
 * Status comes from the shared store (the layout follows its events). Turning it on
 * fails inline with the reason (no iCloud account, a build without the entitlement).
 */
export class CloudSyncActions {
  busy = $state<'' | 'on' | 'off' | 'sync'>('');
  error = $state('');

  async run(kind: 'on' | 'off' | 'sync') {
    this.busy = kind;
    this.error = '';
    try {
      cloudSync.status = kind === 'sync'
        ? await invoke<CloudSyncStatus>('sync_cloud_now')
        : await invoke<CloudSyncStatus>('set_cloud_sync_enabled', { enabled: kind === 'on' });
    } catch (e) {
      this.error = String(e);
    } finally {
      this.busy = '';
    }
  }
}

// ── Hours target ──────────────────────────────────────────────────────────────

/** Create during component init: it follows changes from another device with an effect. */
export class HoursTarget {
  draft = $state('');
  saved = $state<number | null>(null);
  state = $state<'loading' | 'idle' | 'saving' | 'saved'>('loading');
  error = $state('');

  constructor() {
    // Changed on another device (iCloud Sync): show it unless a new value is being typed.
    let seenSettings = inbound.settings;
    $effect(() => {
      if (inbound.settings === seenSettings) return;
      seenSettings = inbound.settings;
      if (this.saved === null || this.draft === formatHours(this.saved)) void this.load();
    });
  }

  async load() {
    try {
      const target = await invoke<number>('get_daily_target');
      this.saved = target;
      this.draft = formatHours(target);
    } catch (e) {
      this.error = String(e);
    } finally {
      this.state = 'idle';
    }
  }

  save = async () => {
    const parsed = parseDailyTarget(this.draft);
    if ('error' in parsed) {
      this.error = parsed.error;
      return;
    }
    this.error = '';
    this.state = 'saving';
    try {
      const target = await invoke<number>('set_daily_target', { target: parsed.target });
      this.saved = target;
      this.draft = formatHours(target);
      this.state = 'saved';
    } catch (e) {
      this.error = String(e);
      this.state = 'idle';
    }
  };

  /** Esc: back to the stored value. */
  revert() {
    if (this.saved === null) return;
    this.draft = formatHours(this.saved);
    this.error = '';
  }
}

// ── Shortcuts ─────────────────────────────────────────────────────────────────

/** Records one shortcut; `store` persists it (null: turned off) and throws the reason if refused. */
export class ShortcutRecorder {
  /** Per recorder; `palette.recording` (shared) only tells the palette to ignore keys. */
  recording = $state(false);
  error = $state('');
  readonly #store: (shortcut: string | null) => Promise<void>;

  constructor(store: (shortcut: string | null) => Promise<void>) {
    this.#store = store;
  }

  // WebKit does not focus buttons on click, so focus explicitly to receive keydown.
  start = (e: MouseEvent & { currentTarget: HTMLButtonElement }) => {
    this.error = '';
    this.recording = true;
    palette.recording = true;
    e.currentTarget.focus();
  };

  stop = () => {
    this.recording = false;
    palette.recording = false;
  };

  async save(shortcut: string | null) {
    try {
      await this.#store(shortcut);
      this.error = '';
    } catch (e) {
      this.error = String(e);
    }
  }

  onKeydown = async (e: KeyboardEvent) => {
    if (!this.recording) return;
    if (e.key === 'Tab') return this.stop();
    e.preventDefault();
    e.stopPropagation();
    const noModifiers = !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey;
    if (e.key === 'Escape' && noModifiers) {
      this.error = '';
      return this.stop();
    }
    const shortcut = shortcutFromEvent(e);
    if (!shortcut) return; // modifier still being held
    const problem = recorderProblem(shortcut);
    if (problem) {
      this.error = problem;
      return;
    }
    this.stop();
    await this.save(shortcut);
  };
}

export function paletteShortcutRecorder(): ShortcutRecorder {
  return new ShortcutRecorder(async (shortcut) => {
    palette.shortcut = await invoke<string>('set_palette_shortcut', { shortcut });
  });
}

/** A floating ⌘K over any app; null while off. */
export class GlobalShortcut {
  value = $state<string | null>(null);
  readonly recorder = new ShortcutRecorder(async (shortcut) => {
    this.value = await invoke<string | null>('set_global_shortcut', { shortcut });
  });

  load() {
    invoke<string | null>('get_global_shortcut')
      .then((s) => (this.value = s))
      .catch(() => {});
  }
}

// ── Backup and restore ────────────────────────────────────────────────────────

export class BackupExport {
  state = $state<'idle' | 'saving' | 'success' | 'error'>('idle');
  error = $state('');

  run = async () => {
    this.state = 'saving';
    this.error = '';
    try {
      const today = new Date().toISOString().slice(0, 10);
      const path = await save({
        defaultPath: `badger-backup-${today}.json.gz`,
        filters: [{ name: 'Badger backup', extensions: ['gz'] }],
      });
      if (!path) { this.state = 'idle'; return; }
      await invoke<void>('backup_data_to_file', { path });
      this.state = 'success';
    } catch (e) {
      this.error = String(e);
      this.state = 'error';
    }
  };
}

export class BackupRestore {
  fileName   = $state<string>('');
  preview    = $state<RestorePreview | null>(null);
  parseError = $state('');
  state      = $state<'idle' | 'key' | 'preview' | 'restoring' | 'success' | 'error'>('idle');
  report     = $state<RestoreReport | null>(null);
  // Encrypted backup: the picked file waits here for its secret key (used once, never stored).
  key        = $state('');
  keyBusy    = $state(false);
  error      = $state('');
  currentNoteCount = $state(0); // notes in the database, for the "backup has no notes" warning
  #jsonText = '';
  #keyPath  = '';

  chooseFile = async () => {
    this.parseError = '';
    this.preview = null;
    const path = await open({
      filters: [{ name: 'Badger backup', extensions: ['json', 'gz', 'age'] }],
    });
    if (!path) return;
    try {
      if (await invoke<boolean>('is_encrypted_backup_file', { path })) {
        this.#keyPath = path;
        this.key      = '';
        this.fileName = path.split('/').pop() ?? path;
        this.state    = 'key';
        return;
      }
      await this.#load(path, null);
    } catch (e) {
      this.parseError = String(e);
    }
  };

  submitKey = async () => {
    this.parseError = '';
    if (!this.key.trim()) {
      this.parseError = 'Enter the secret key for this backup.';
      return;
    }
    this.keyBusy = true;
    try {
      await this.#load(this.#keyPath, this.key);
      this.key = '';
    } catch (e) {
      this.parseError = String(e);
    } finally {
      this.keyBusy = false;
    }
  };

  /** Reads and previews a backup; throws the backend's message on failure. */
  async #load(path: string, secretKey: string | null) {
    const json = await invoke<string>('read_backup_file', { path, secretKey });
    const preview = parseBackupPreview(json);
    if (!preview) {
      this.parseError = 'Could not read backup file. Make sure it is a valid Badger backup.';
      return;
    }
    this.currentNoteCount = preview.notes === 0
      ? await invoke<unknown[]>('list_notes').then((n) => n.length).catch(() => 0)
      : 0;
    this.fileName  = path.split('/').pop() ?? path;
    this.#jsonText = json;
    this.preview   = preview;
    this.state     = 'preview';
  }

  clear = () => {
    this.#keyPath   = '';
    this.key        = '';
    this.fileName   = '';
    this.#jsonText  = '';
    this.preview    = null;
    this.parseError = '';
    this.state      = 'idle';
    this.error      = '';
  };

  run = async () => {
    this.state = 'restoring';
    this.error = '';
    this.report = null;
    try {
      // Pending autosaves (the scratchpad's) land first, so none can overwrite restored data.
      await runFlushHandlers();
      this.report = await invoke<RestoreReport>('restore_data', { json: this.#jsonText });
      this.state = 'success';
      scratchpadRestored(); // the drawer reloads the restored pad
      playgroundRestored(); // run output belongs to the replaced scripts
    } catch (e) {
      this.error = String(e);
      this.state = 'error';
    }
  };
}

// ── Developer tools ───────────────────────────────────────────────────────────

export class DemoSeed {
  state = $state<'idle' | 'seeding' | 'success' | 'error'>('idle');
  error = $state('');

  run = async () => {
    this.state = 'seeding';
    this.error = '';
    try {
      await invoke<string>('seed_database');
      this.state = 'success';
    } catch (e) {
      this.error = String(e);
      this.state = 'error';
    }
  };
}
