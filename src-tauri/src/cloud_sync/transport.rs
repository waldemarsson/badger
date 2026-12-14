//! The wire contract with `shared/BadgerCloudKit` (JSON over the C ABI). Field names and
//! shapes match its `Codable` types; `SyncRequest` always carries `saves` and `deletes`
//! because Swift's synthesized decoding requires them.
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::future::Future;

/// CloudKit record types, in the order inbound records are applied (parents first).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum RecordType {
    #[serde(rename = "BadgerFolder")]
    Folder,
    #[serde(rename = "BadgerNote")]
    Note,
    #[serde(rename = "BadgerTask")]
    Task,
    #[serde(rename = "BadgerTaskReminder")]
    TaskReminder,
    #[serde(rename = "BadgerHandover")]
    Handover,
    #[serde(rename = "BadgerScratchpad")]
    Scratchpad,
    #[serde(rename = "BadgerSettings")]
    Settings,
}

impl RecordType {
    pub const ALL: [RecordType; 7] = [
        RecordType::Folder,
        RecordType::Note,
        RecordType::Task,
        RecordType::TaskReminder,
        RecordType::Handover,
        RecordType::Scratchpad,
        RecordType::Settings,
    ];

    /// The name stored in `sync_outbox` / `sync_tombstones` and sent to CloudKit.
    pub fn as_str(self) -> &'static str {
        match self {
            RecordType::Folder => "BadgerFolder",
            RecordType::Note => "BadgerNote",
            RecordType::Task => "BadgerTask",
            RecordType::TaskReminder => "BadgerTaskReminder",
            RecordType::Handover => "BadgerHandover",
            RecordType::Scratchpad => "BadgerScratchpad",
            RecordType::Settings => "BadgerSettings",
        }
    }

    pub fn parse(name: &str) -> Option<RecordType> {
        RecordType::ALL.into_iter().find(|t| t.as_str() == name)
    }
}

/// `recordName` of the scratchpad and settings records.
pub const SINGLETON: &str = "singleton";

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct RecordRef {
    #[serde(rename = "type")]
    pub record_type: RecordType,
    pub name: String,
}

/// One record: `fields` holds plain strings and numbers; an absent key is a nil optional.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SyncRecord {
    #[serde(rename = "type")]
    pub record_type: RecordType,
    pub name: String,
    pub fields: Map<String, Value>,
}

impl SyncRecord {
    pub fn reference(&self) -> RecordRef {
        RecordRef {
            record_type: self.record_type,
            name: self.name.clone(),
        }
    }

    pub fn str(&self, key: &str) -> Option<&str> {
        self.fields.get(key).and_then(Value::as_str)
    }

    pub fn int(&self, key: &str) -> Option<i64> {
        self.fields.get(key).and_then(Value::as_i64)
    }

    pub fn float(&self, key: &str) -> Option<f64> {
        self.fields.get(key).and_then(Value::as_f64)
    }

    pub fn updated_at_utc(&self) -> &str {
        self.str("updatedAtUtc").unwrap_or("")
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncRequest {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub state_serialization: Option<String>,
    pub saves: Vec<SyncRecord>,
    pub deletes: Vec<RecordRef>,
}

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct FailedRecord {
    #[serde(rename = "ref")]
    pub record: RecordRef,
    pub message: String,
}

#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SyncResponse {
    pub state_serialization: Option<String>,
    pub fetched: Vec<SyncRecord>,
    pub deleted: Vec<RecordRef>,
    pub saved: Vec<RecordRef>,
    /// Server versions of saves rejected because the server copy is newer or changed.
    pub conflicts: Vec<SyncRecord>,
    pub failed: Vec<FailedRecord>,
    pub more_coming: bool,
    pub zone_reset: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AccountStatus {
    Available,
    NoAccount,
    Restricted,
    TemporarilyUnavailable,
    CouldNotDetermine,
    /// An unsigned or ad-hoc build: no iCloud entitlement.
    MissingEntitlement,
    /// Not macOS: there is no CloudKit.
    Unsupported,
}

impl AccountStatus {
    /// Why sync can't run, for the user; `None` when it can.
    pub fn problem(self) -> Option<&'static str> {
        match self {
            AccountStatus::Available => None,
            AccountStatus::NoAccount => {
                Some("Sign in to iCloud in System Settings to use iCloud Sync")
            }
            AccountStatus::Restricted => Some("iCloud is restricted on this Mac"),
            AccountStatus::TemporarilyUnavailable => {
                Some("iCloud is temporarily unavailable; try again later")
            }
            AccountStatus::CouldNotDetermine => {
                Some("iCloud account status could not be determined")
            }
            AccountStatus::MissingEntitlement => Some(
                "iCloud Sync needs a signed Badger build (this build has no iCloud entitlement)",
            ),
            AccountStatus::Unsupported => Some("iCloud Sync is only available in Badger for macOS"),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum TransportError {
    Unavailable(AccountStatus),
    Failed(String),
}

impl std::fmt::Display for TransportError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            TransportError::Unavailable(status) => {
                f.write_str(status.problem().unwrap_or("iCloud is unavailable"))
            }
            TransportError::Failed(message) => f.write_str(message),
        }
    }
}

/// One fetch-then-send round trip to iCloud. The engine depends only on this, so every
/// sync rule is tested against `fake::FakeTransport` on any OS.
pub trait CloudSyncTransport: Send + Sync {
    fn account_status(&self) -> impl Future<Output = AccountStatus> + Send;
    fn sync(
        &self,
        request: SyncRequest,
    ) -> impl Future<Output = Result<SyncResponse, TransportError>> + Send;
}

/// The transport off macOS: iCloud Sync is unavailable.
pub struct UnsupportedTransport;

impl CloudSyncTransport for UnsupportedTransport {
    async fn account_status(&self) -> AccountStatus {
        AccountStatus::Unsupported
    }

    async fn sync(&self, _request: SyncRequest) -> Result<SyncResponse, TransportError> {
        Err(TransportError::Unavailable(AccountStatus::Unsupported))
    }
}
