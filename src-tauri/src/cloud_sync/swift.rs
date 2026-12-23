//! The live transport: `shared/BadgerCloudKit`'s C ABI (`BadgerCloudKitFFI`), linked by
//! `build.rs` on macOS. Each call blocks a thread until CloudKit answers, so it runs on
//! tokio's blocking pool. Replies are `{"ok": …}` or
//! `{"error": "…", "status": …, "offline": true}` (the last two optional).
use super::transport::*;
use serde::de::DeserializeOwned;
use serde::Deserialize;

#[derive(Deserialize)]
struct Reply<T> {
    ok: Option<T>,
    error: Option<String>,
    status: Option<AccountStatus>,
    offline: Option<bool>,
}

/// Decodes a reply; never panics on malformed JSON (release is `panic = "abort"`).
pub fn parse_reply<T: DeserializeOwned>(json: &str) -> Result<T, TransportError> {
    let reply: Reply<T> = serde_json::from_str(json)
        .map_err(|e| TransportError::Failed(format!("Unreadable reply from iCloud: {e}")))?;
    match (reply.ok, reply.status, reply.error) {
        (Some(value), _, _) => Ok(value),
        (None, Some(status), _) => Err(TransportError::Unavailable(status)),
        (None, None, Some(error)) if reply.offline == Some(true) => {
            Err(TransportError::Offline(error))
        }
        (None, None, error) => Err(TransportError::Failed(
            error.unwrap_or_else(|| "iCloud returned an empty reply".into()),
        )),
    }
}

/// CloudKit zone: debug builds never touch the release zone.
pub fn zone_name() -> &'static str {
    if cfg!(debug_assertions) {
        "BadgerZoneDev"
    } else {
        "BadgerZone"
    }
}

pub struct SwiftTransport;

#[cfg(target_os = "macos")]
mod ffi {
    use std::ffi::{c_char, CStr, CString};

    extern "C" {
        fn badger_ck_account_status(zone: *const c_char) -> *mut c_char;
        fn badger_ck_sync(zone: *const c_char, request: *const c_char) -> *mut c_char;
        fn badger_ck_free(pointer: *mut c_char);
    }

    fn take(pointer: *mut c_char) -> String {
        if pointer.is_null() {
            return String::new();
        }
        // SAFETY: Swift returns a NUL-terminated `strdup` copy that we own until freed.
        let text = unsafe { CStr::from_ptr(pointer) }
            .to_string_lossy()
            .into_owned();
        // SAFETY: freed exactly once, with the allocator that made it.
        unsafe { badger_ck_free(pointer) };
        text
    }

    fn c(text: &str) -> CString {
        // Zone names and JSON never contain NUL; an empty string is a safe fallback.
        CString::new(text).unwrap_or_default()
    }

    pub fn account_status(zone: &str) -> String {
        let zone = c(zone);
        // SAFETY: valid C string for the call's duration; the result is owned by `take`.
        take(unsafe { badger_ck_account_status(zone.as_ptr()) })
    }

    pub fn sync(zone: &str, request: &str) -> String {
        let (zone, request) = (c(zone), c(request));
        // SAFETY: as above.
        take(unsafe { badger_ck_sync(zone.as_ptr(), request.as_ptr()) })
    }
}

#[cfg(target_os = "macos")]
impl CloudSyncTransport for SwiftTransport {
    async fn account_status(&self) -> AccountStatus {
        let reply = tokio::task::spawn_blocking(|| ffi::account_status(zone_name())).await;
        match reply {
            Ok(json) => parse_reply(&json).unwrap_or(AccountStatus::CouldNotDetermine),
            Err(_) => AccountStatus::CouldNotDetermine,
        }
    }

    async fn sync(&self, request: SyncRequest) -> Result<SyncResponse, TransportError> {
        let body = serde_json::to_string(&request).map_err(|e| {
            TransportError::Failed(format!("Could not encode the sync request: {e}"))
        })?;
        let json = tokio::task::spawn_blocking(move || ffi::sync(zone_name(), &body))
            .await
            .map_err(|e| TransportError::Failed(format!("iCloud Sync stopped: {e}")))?;
        parse_reply(&json)
    }
}

#[cfg(not(target_os = "macos"))]
impl CloudSyncTransport for SwiftTransport {
    async fn account_status(&self) -> AccountStatus {
        UnsupportedTransport.account_status().await
    }

    async fn sync(&self, request: SyncRequest) -> Result<SyncResponse, TransportError> {
        UnsupportedTransport.sync(request).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replies_decode_to_values_unavailable_statuses_and_errors() {
        let status: AccountStatus = parse_reply(r#"{"ok":"noAccount"}"#).unwrap();
        assert_eq!(status, AccountStatus::NoAccount);
        let response: SyncResponse =
            parse_reply(r#"{"ok":{"saved":[{"type":"BadgerTask","name":"a"}],"moreComing":true}}"#)
                .unwrap();
        assert_eq!(response.saved.len(), 1);
        assert!(response.more_coming);
        assert_eq!(
            parse_reply::<SyncResponse>(r#"{"error":"x","status":"missingEntitlement"}"#),
            Err(TransportError::Unavailable(
                AccountStatus::MissingEntitlement
            ))
        );
        assert_eq!(
            parse_reply::<SyncResponse>(r#"{"error":"Network down"}"#),
            Err(TransportError::Failed("Network down".into()))
        );
        assert_eq!(
            parse_reply::<SyncResponse>(r#"{"error":"Network down","offline":true}"#),
            Err(TransportError::Offline("Network down".into()))
        );
        assert!(matches!(
            parse_reply::<SyncResponse>("not json"),
            Err(TransportError::Failed(_))
        ));
        assert!(matches!(
            parse_reply::<SyncResponse>("{}"),
            Err(TransportError::Failed(_))
        ));
    }

    /// Calls through the linked Swift library: the unsigned test binary has no iCloud
    /// entitlement, so CloudKit is never contacted.
    #[cfg(target_os = "macos")]
    #[tokio::test]
    async fn the_linked_swift_library_reports_the_missing_entitlement() {
        assert_eq!(
            SwiftTransport.account_status().await,
            AccountStatus::MissingEntitlement
        );
        assert_eq!(
            SwiftTransport.sync(SyncRequest::default()).await,
            Err(TransportError::Unavailable(
                AccountStatus::MissingEntitlement
            ))
        );
    }
}
