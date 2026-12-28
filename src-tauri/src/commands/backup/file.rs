//! Backup files on disk: gzip, encryption and plain JSON.

use crate::AppError;
use flate2::{read::MultiGzDecoder, write::GzEncoder, Compression};
use std::io::{Read, Write};
use std::path::Path;

/// Shown when a backup file is neither valid gzip nor UTF-8 text.
pub(super) const NOT_A_BACKUP: &str = "Backup file is not a valid Badger backup";

pub(super) const ENCRYPTED_BACKUP: &str =
    "This backup is encrypted. Enter the secret key to read it.";

/// Leading bytes of every gzip stream.
const GZIP_MAGIC: [u8; 2] = [0x1f, 0x8b];

/// Gzips backup JSON (default compression level) for writing to disk.
pub fn encode_backup(json: &str) -> Result<Vec<u8>, AppError> {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(json.as_bytes())?;
    Ok(encoder.finish()?)
}

/// Returns the backup JSON from file bytes: gunzips when they start with the gzip magic,
/// otherwise reads them as plain UTF-8 JSON (backups from before gzip).
pub fn decode_backup(bytes: Vec<u8>) -> Result<String, AppError> {
    let invalid = || AppError::Custom(NOT_A_BACKUP.to_string());
    if crate::backup_crypto::is_encrypted(&bytes) {
        return Err(AppError::Custom(ENCRYPTED_BACKUP.to_string()));
    }
    if bytes.starts_with(&GZIP_MAGIC) {
        let mut json = String::new();
        MultiGzDecoder::new(bytes.as_slice())
            .read_to_string(&mut json)
            .map_err(|_| invalid())?;
        Ok(json)
    } else {
        String::from_utf8(bytes).map_err(|_| invalid())
    }
}

/// Writes backup JSON to `path` as a gzip file.
pub fn inner_write_backup_file(json: &str, path: &Path) -> Result<(), AppError> {
    std::fs::write(path, encode_backup(json)?)?;
    Ok(())
}

/// Reads a backup file and returns its JSON: age-encrypted (needs `secret_key`), gzip, or
/// plain JSON. The key is used for this one decrypt and never stored.
pub fn inner_read_backup_file(path: &Path, secret_key: Option<&str>) -> Result<String, AppError> {
    let bytes = std::fs::read(path)?;
    match secret_key {
        Some(key) if crate::backup_crypto::is_encrypted(&bytes) => {
            decode_backup(crate::backup_crypto::decrypt(key, &bytes)?)
        }
        _ => decode_backup(bytes),
    }
}

/// True when the file at `path` is an age-encrypted backup.
pub fn inner_is_encrypted_backup_file(path: &Path) -> Result<bool, AppError> {
    let mut head = [0u8; 22];
    let mut file = std::fs::File::open(path)?;
    let read = file.read(&mut head)?;
    Ok(crate::backup_crypto::is_encrypted(&head[..read]))
}
