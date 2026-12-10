// Pure helpers for iCloud Sync: how to describe its status, and when an inbound change may
// replace what an editor shows.
import type { SaveStatus } from '#lib/note-save-queue.js';
import type { CloudSyncStatus } from '#lib/types.js';

/** Tauri event sent whenever the sync status changes (no payload). */
export const CLOUD_SYNC_STATUS_EVENT = 'cloud-sync-status';
/** Tauri events sent after a sync pass changed these (no payload). Tasks use `tasks-changed`. */
export const INBOUND_EVENTS = {
	notes: 'notes-changed',
	handovers: 'handovers-changed',
	scratchpad: 'scratchpad-changed',
	settings: 'settings-changed'
} as const;

export type CloudSyncState = 'off' | 'syncing' | 'synced' | 'error';

export function cloudSyncState(status: CloudSyncStatus): CloudSyncState {
	if (!status.enabled) return 'off';
	if (status.syncing || (!status.error && !status.last_sync_at)) return 'syncing';
	return status.error ? 'error' : 'synced';
}

const LABELS: Record<CloudSyncState, string> = { off: 'Off', syncing: 'Syncing…', synced: 'Synced', error: 'Needs attention' };

export function cloudSyncLabel(status: CloudSyncStatus): string {
	return LABELS[cloudSyncState(status)];
}

/** "Last synced just now", "… 5 min ago", "… at 14:05" (today), "… on 8 Dec". */
export function lastSyncedText(iso: string | null, now: Date = new Date()): string {
	const at = iso ? new Date(iso) : null;
	if (!at || Number.isNaN(at.getTime())) return 'Not synced yet';
	const minutes = Math.floor((now.getTime() - at.getTime()) / 60_000);
	if (minutes < 1) return 'Last synced just now';
	if (minutes < 60) return `Last synced ${minutes} min ago`;
	if (at.toDateString() === now.toDateString()) {
		const time = `${String(at.getHours()).padStart(2, '0')}:${String(at.getMinutes()).padStart(2, '0')}`;
		return `Last synced at ${time}`;
	}
	return `Last synced on ${at.toLocaleDateString('en-GB', { day: 'numeric', month: 'short' })}`;
}

/**
 * May an inbound change replace an editor's text? Only when nothing typed is waiting to be
 * saved: otherwise the edit is kept, and its save (newer) wins on every device.
 */
export function canReloadBuffer(status: SaveStatus): boolean {
	return status === 'saved';
}
