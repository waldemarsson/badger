// Shared iCloud Sync status, kept current from Rust's status events, and counters that
// pages watch to reload what a sync pass changed. The root layout starts the watch.
import { invoke } from '@tauri-apps/api/core';
import { listen } from '@tauri-apps/api/event';
import type { CloudSyncStatus } from '#lib/types.js';
import { CLOUD_SYNC_STATUS_EVENT, INBOUND_EVENTS } from '#lib/cloud-sync.js';

/** `waiting`: unsent changes have waited long enough to show; the nav indicator keeps it. */
export const cloudSync = $state<{ status: CloudSyncStatus | null; waiting: boolean }>({ status: null, waiting: false });
/** Bumped when a sync pass changed notes or folders, handovers or settings. */
export const inbound = $state({ notes: 0, handovers: 0, settings: 0 });

let inFlight = false;
let again = false;

/** Re-reads the status; bursts of events coalesce into one trailing read. */
export async function refreshCloudSyncStatus(): Promise<void> {
	if (inFlight) {
		again = true;
		return;
	}
	inFlight = true;
	try {
		do {
			again = false;
			cloudSync.status = await invoke<CloudSyncStatus>('get_cloud_sync_status');
		} while (again);
	} catch {
		// Settings shows command errors.
	} finally {
		inFlight = false;
	}
}

/** Loads the status and follows status and inbound events. Returns the cleanup. */
export function watchCloudSync(): () => void {
	let disposed = false;
	const stops: (() => void)[] = [];
	const follow = (event: string, run: () => void) =>
		listen(event, run)
			.then((stop) => (disposed ? stop() : stops.push(stop)))
			.catch(() => {});
	void refreshCloudSyncStatus();
	void follow(CLOUD_SYNC_STATUS_EVENT, () => void refreshCloudSyncStatus());
	for (const key of Object.keys(INBOUND_EVENTS) as (keyof typeof INBOUND_EVENTS)[]) {
		void follow(INBOUND_EVENTS[key], () => (inbound[key] += 1));
	}
	return () => {
		disposed = true;
		for (const stop of stops) stop();
	};
}
