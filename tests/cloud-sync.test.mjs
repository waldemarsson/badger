import assert from 'node:assert/strict';
import test from 'node:test';

const { cloudSyncState, cloudSyncLabel, lastSyncedText, canReloadBuffer } = await import('../src/lib/cloud-sync.ts');

const status = (extra = {}) => ({ enabled: true, syncing: false, last_sync_at: '2026-12-10T09:00:00.000Z', error: null, ...extra });

test('cloudSyncState: off, syncing (also before the first pass), synced and error', () => {
	assert.equal(cloudSyncState(status({ enabled: false, error: 'old' })), 'off');
	assert.equal(cloudSyncState(status({ syncing: true, error: 'x' })), 'syncing');
	assert.equal(cloudSyncState(status({ last_sync_at: null })), 'syncing');
	assert.equal(cloudSyncState(status()), 'synced');
	assert.equal(cloudSyncState(status({ error: 'Network down' })), 'error');
	assert.equal(cloudSyncState(status({ last_sync_at: null, error: 'No account' })), 'error');
	assert.equal(cloudSyncLabel(status({ error: 'x' })), 'Needs attention');
	assert.equal(cloudSyncLabel(status({ enabled: false })), 'Off');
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
