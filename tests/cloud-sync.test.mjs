import assert from 'node:assert/strict';
import test from 'node:test';

const {
	cloudSyncState,
	cloudSyncLabel,
	pendingText,
	syncIndicatorLabel,
	waitingGate,
	WAITING_DELAY_MS,
	lastSyncedText,
	canReloadBuffer
} = await import('../src/lib/cloud-sync.ts');

const status = (extra = {}) => ({ enabled: true, syncing: false, last_sync_at: '2026-12-10T09:00:00.000Z', error: null, offline: false, pending: 0, ...extra });

test('cloudSyncState: off, first sync, synced, waiting and the two failures', () => {
	assert.equal(cloudSyncState(status({ enabled: false, error: 'old' })), 'off');
	assert.equal(cloudSyncState(status({ last_sync_at: null })), 'first');
	assert.equal(cloudSyncState(status({ last_sync_at: null, pending: 40 }), true), 'first');
	assert.equal(cloudSyncState(status()), 'synced');
	assert.equal(cloudSyncState(status({ pending: 2 })), 'synced');
	assert.equal(cloudSyncState(status({ pending: 2 }), true), 'waiting');
	assert.equal(cloudSyncState(status({ pending: 0 }), true), 'synced');
	assert.equal(cloudSyncState(status({ error: 'x', offline: true, pending: 2 }), true), 'offline');
	assert.equal(cloudSyncState(status({ error: 'x', pending: 2 }), true), 'attention');
	assert.equal(cloudSyncState(status({ last_sync_at: null, error: 'No account' })), 'attention');
});

test('a running pass changes the popover title, not the icon state or its name', () => {
	const offline = status({ error: 'x', offline: true, pending: 1 });
	const running = { ...offline, syncing: true };
	assert.equal(cloudSyncState(running), cloudSyncState(offline));
	assert.equal(syncIndicatorLabel(running), syncIndicatorLabel(offline));
	assert.equal(cloudSyncLabel(offline), 'Offline');
	assert.equal(cloudSyncLabel(running), 'Syncing…');
	assert.equal(cloudSyncLabel(status({ enabled: false, syncing: true })), 'Off');
});

test('labels and waiting counts', () => {
	assert.equal(cloudSyncLabel(status()), 'Synced');
	assert.equal(cloudSyncLabel(status({ pending: 3 }), true), 'Changes waiting');
	assert.equal(cloudSyncLabel(status({ error: 'x' })), 'Needs attention');
	assert.equal(cloudSyncLabel(status({ last_sync_at: null })), 'Syncing…');
	assert.equal(pendingText(1), '1 change waiting');
	assert.equal(pendingText(3), '3 changes waiting');
	assert.equal(syncIndicatorLabel(status()), 'iCloud Sync: Synced');
	assert.equal(syncIndicatorLabel(status({ pending: 3 }), true), 'iCloud Sync: Changes waiting, 3 changes waiting');
	assert.equal(syncIndicatorLabel(status({ error: 'x', offline: true, pending: 1 })), 'iCloud Sync: Offline, 1 change waiting');
});

test('waitingGate: shows only after 10 s without a break', (t) => {
	t.mock.timers.enable({ apis: ['setTimeout'] });
	let waiting = false;
	const gate = waitingGate((w) => (waiting = w));
	const tick = (ms) => t.mock.timers.tick(ms);

	gate.update(true);
	tick(WAITING_DELAY_MS - 1);
	assert.equal(waiting, false);
	gate.update(false); // sent: the count starts over
	gate.update(true);
	tick(WAITING_DELAY_MS - 1);
	gate.update(true); // still unsent: the same wait goes on
	assert.equal(waiting, false);
	tick(1);
	assert.equal(waiting, true);
	gate.update(false);
	assert.equal(waiting, false);

	gate.update(true);
	gate.stop();
	tick(WAITING_DELAY_MS);
	assert.equal(waiting, false);
});

test('lastSyncedText: never, just now, minutes, today, earlier', () => {
	const now = new Date(2026, 11, 10, 15, 30);
	const ago = (ms) => new Date(now.getTime() - ms).toISOString();
	assert.equal(lastSyncedText(null, now), 'Not synced yet');
	assert.equal(lastSyncedText('garbage', now), 'Not synced yet');
	assert.equal(lastSyncedText(ago(20_000), now), 'Last synced just now');
	assert.equal(lastSyncedText(ago(5 * 60_000), now), 'Last synced 5 min ago');
	assert.equal(lastSyncedText(new Date(2026, 11, 10, 9, 5).toISOString(), now), 'Last synced at 09:05');
	assert.equal(lastSyncedText(new Date(2026, 11, 8, 9, 5).toISOString(), now), 'Last synced on 8 Dec');
});

test('canReloadBuffer: only a fully saved editor takes inbound text', () => {
	assert.equal(canReloadBuffer('saved'), true);
	for (const s of ['pending', 'saving', 'error']) assert.equal(canReloadBuffer(s), false, s);
});
