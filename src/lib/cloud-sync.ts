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
	settings: 'settings-changed'
} as const;

export type CloudSyncState = 'off' | 'synced' | 'waiting' | 'offline' | 'attention' | 'first';

/**
 * How sync is doing, whether or not a pass is running. `waiting`: changes have waited long
 * enough to show (see `waitingGate`). Failures come before waiting changes.
 */
export function cloudSyncState(status: CloudSyncStatus, waiting = false): CloudSyncState {
	if (!status.enabled) return 'off';
	if (status.error) return status.offline ? 'offline' : 'attention';
	if (!status.last_sync_at) return 'first';
	return waiting && status.pending > 0 ? 'waiting' : 'synced';
}

const LABELS: Record<CloudSyncState, string> = {
	off: 'Off',
	synced: 'Synced',
	waiting: 'Changes waiting',
	offline: 'Offline',
	attention: 'Needs attention',
	first: 'Syncing…'
};

export const OFFLINE_NOTE = "Changes are saved and will sync when you're back online.";

/** The popover title and Settings' pill: the state, or `Syncing…` while a pass runs. */
export function cloudSyncLabel(status: CloudSyncStatus, waiting = false): string {
	return status.enabled && status.syncing ? 'Syncing…' : LABELS[cloudSyncState(status, waiting)];
}

export function pendingText(count: number): string {
	return count === 1 ? '1 change waiting' : `${count} changes waiting`;
}

/** The nav icon's accessible name. A running pass doesn't change it. */
export function syncIndicatorLabel(status: CloudSyncStatus, waiting = false): string {
	const label = `iCloud Sync: ${LABELS[cloudSyncState(status, waiting)]}`;
	return status.pending > 0 ? `${label}, ${pendingText(status.pending)}` : label;
}

/** How long changes must wait, without a break, before the icon says so. */
export const WAITING_DELAY_MS = 10_000;

/** Calls `show(true)` once `update(true)` has held for the delay; `update(false)` resets it. */
export function waitingGate(show: (waiting: boolean) => void) {
	let timer: ReturnType<typeof setTimeout> | undefined;
	const stop = () => {
		clearTimeout(timer);
		timer = undefined;
	};
	return {
		update(unsent: boolean) {
			if (unsent) {
				timer ??= setTimeout(() => show(true), WAITING_DELAY_MS);
			} else {
				stop();
				show(false);
			}
		},
		stop
	};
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
