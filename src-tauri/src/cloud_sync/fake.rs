//! In-memory iCloud for tests, with the semantics of `FakeCloudKitTransport` in
//! `shared/BadgerCloudKit`: a shared server, per-client cursors and change tags, fetches in
//! batches, conflicts on stale tags, and the last-write-wins guard on send.
use super::transport::*;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

#[derive(Default)]
pub struct FakeServer {
    records: HashMap<String, (SyncRecord, u64)>,
    /// `(ref, deleted)` per change; a cursor is an index into it.
    log: Vec<(RecordRef, bool)>,
    next_tag: u64,
}

impl FakeServer {
    pub fn shared() -> Arc<Mutex<FakeServer>> {
        Arc::new(Mutex::new(FakeServer::default()))
    }

    fn store(&mut self, record: SyncRecord) -> u64 {
        self.next_tag += 1;
        let reference = record.reference();
        self.records
            .insert(record.name.clone(), (record, self.next_tag));
        self.log.push((reference, false));
        self.next_tag
    }

    /// Saves as another device would.
    pub fn put(&mut self, record: SyncRecord) {
        self.store(record);
    }

    pub fn remove(&mut self, reference: &RecordRef) {
        self.records.remove(&reference.name);
        self.log.push((reference.clone(), true));
    }

    pub fn get(&self, reference: &RecordRef) -> Option<SyncRecord> {
        self.records
            .get(&reference.name)
            .filter(|(r, _)| r.record_type == reference.record_type)
            .map(|(r, _)| r.clone())
    }

    pub fn all(&self) -> Vec<SyncRecord> {
        let mut all: Vec<SyncRecord> = self.records.values().map(|(r, _)| r.clone()).collect();
        all.sort_by(|a, b| (a.record_type, &a.name).cmp(&(b.record_type, &b.name)));
        all
    }
}

pub struct FakeTransport {
    pub server: Arc<Mutex<FakeServer>>,
    pub batch_size: usize,
    pub status: Mutex<AccountStatus>,
    /// The next sync call fails with this message.
    pub fail_next: Mutex<Option<String>>,
    known: Mutex<HashMap<String, u64>>,
    /// Every request, for assertions.
    pub requests: Mutex<Vec<SyncRequest>>,
}

impl FakeTransport {
    pub fn new(server: Arc<Mutex<FakeServer>>) -> Self {
        FakeTransport {
            server,
            batch_size: 400,
            status: Mutex::new(AccountStatus::Available),
            fail_next: Mutex::new(None),
            known: Mutex::new(HashMap::new()),
            requests: Mutex::new(Vec::new()),
        }
    }

    pub fn with_batch_size(mut self, batch_size: usize) -> Self {
        self.batch_size = batch_size.max(1);
        self
    }

    /// Saves sent so far, across all requests.
    pub fn saves_sent(&self) -> usize {
        self.requests
            .lock()
            .unwrap()
            .iter()
            .map(|r| r.saves.len())
            .sum()
    }
}

impl CloudSyncTransport for FakeTransport {
    async fn account_status(&self) -> AccountStatus {
        *self.status.lock().unwrap()
    }

    async fn sync(&self, request: SyncRequest) -> Result<SyncResponse, TransportError> {
        self.requests.lock().unwrap().push(request.clone());
        let status = *self.status.lock().unwrap();
        if status != AccountStatus::Available {
            return Err(TransportError::Unavailable(status));
        }
        if let Some(message) = self.fail_next.lock().unwrap().take() {
            return Err(TransportError::Failed(message));
        }
        let mut cursor: usize = match &request.state_serialization {
            Some(s) => s
                .parse()
                .map_err(|_| TransportError::Failed("Unreadable sync state".into()))?,
            None => 0,
        };
        let mut server = self.server.lock().unwrap();
        let mut known = self.known.lock().unwrap();
        let mut response = SyncResponse::default();

        let pending = &server.log[cursor.min(server.log.len())..];
        let batch = &pending[..pending.len().min(self.batch_size)];
        response.more_coming = pending.len() > batch.len();
        let mut latest: Vec<(RecordRef, bool)> = Vec::new();
        for (reference, deleted) in batch {
            latest.retain(|(r, _)| r.name != reference.name);
            latest.push((reference.clone(), *deleted));
        }
        cursor += batch.len();
        for (reference, deleted) in latest {
            match server.records.get(&reference.name) {
                Some((record, tag)) if !deleted && record.record_type == reference.record_type => {
                    known.insert(reference.name, *tag);
                    response.fetched.push(record.clone());
                }
                _ => {
                    known.remove(&reference.name);
                    response.deleted.push(reference);
                }
            }
        }

        for record in request.saves {
            let reference = record.reference();
            if let Some((current, tag)) = server.records.get(&reference.name) {
                if current.record_type != record.record_type {
                    response.failed.push(FailedRecord {
                        record: reference,
                        message: format!(
                            "invalid attempt to update record from type '{}' to '{}'",
                            current.record_type.as_str(),
                            record.record_type.as_str()
                        ),
                    });
                    continue;
                }
                let stale = known.get(&reference.name) != Some(tag);
                let newer = current.updated_at_utc() > record.updated_at_utc();
                if stale || newer {
                    known.insert(reference.name.clone(), *tag);
                    response.conflicts.push(current.clone());
                    continue;
                }
            }
            let tag = server.store(record);
            known.insert(reference.name.clone(), tag);
            response.saved.push(reference);
        }
        for reference in request.deletes {
            server.remove(&reference);
            known.remove(&reference.name);
        }
        response.state_serialization = Some(cursor.to_string());
        Ok(response)
    }
}
