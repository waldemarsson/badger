use super::*;
use crate::commands::backup::file::NOT_A_BACKUP;

#[test]
fn encode_backup_writes_gzip_that_decodes_to_the_json() {
    let json = r#"{"customers":[],"notes":[{"title":"Å ö 🦡"}]}"#;

    let bytes = encode_backup(json).unwrap();
    assert_eq!(&bytes[..2], &[0x1f, 0x8b], "gzip magic");

    let mut plain = String::new();
    std::io::Read::read_to_string(
        &mut flate2::read::GzDecoder::new(bytes.as_slice()),
        &mut plain,
    )
    .unwrap();
    assert_eq!(plain, json);
    assert_eq!(decode_backup(bytes).unwrap(), json);
}

#[test]
fn decode_backup_passes_plain_json_through() {
    let json = r#"{"customers":[]}"#;
    assert_eq!(decode_backup(json.as_bytes().to_vec()).unwrap(), json);
}

#[test]
fn decode_backup_reads_every_gzip_member() {
    let mut bytes = encode_backup(r#"{"customers":"#).unwrap();
    bytes.extend(encode_backup("[]}").unwrap());
    assert_eq!(decode_backup(bytes).unwrap(), r#"{"customers":[]}"#);
}

#[test]
fn decode_backup_rejects_corrupt_gzip() {
    let mut bytes = encode_backup(r#"{"customers":[]}"#).unwrap();
    bytes.truncate(bytes.len() / 2);
    let err = decode_backup(bytes).unwrap_err();
    assert_eq!(err.to_string(), NOT_A_BACKUP);

    let err = decode_backup(vec![0x1f, 0x8b, 0x00, 0x01, 0x02]).unwrap_err();
    assert_eq!(err.to_string(), NOT_A_BACKUP);
}

#[test]
fn decode_backup_rejects_non_utf8_bytes() {
    let err = decode_backup(vec![0xff, 0xfe, 0x00, 0x80]).unwrap_err();
    assert_eq!(err.to_string(), NOT_A_BACKUP);

    let gz_non_utf8 = {
        let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        std::io::Write::write_all(&mut encoder, &[0xff, 0xfe, 0x80]).unwrap();
        encoder.finish().unwrap()
    };
    let err = decode_backup(gz_non_utf8).unwrap_err();
    assert_eq!(err.to_string(), NOT_A_BACKUP);
}

#[tokio::test]
async fn test_restore_from_gzip_file_roundtrip() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;
    let json = inner_backup_data(&pool).await.unwrap();

    let dir = std::env::temp_dir().join(format!(
        "badger-gz-backup-{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    let gz_path = dir.join("backup.json.gz");
    inner_write_backup_file(&json, &gz_path).unwrap();
    let json_path = dir.join("legacy.json");
    std::fs::write(&json_path, &json).unwrap();

    assert_eq!(inner_read_backup_file(&gz_path, None).unwrap(), json);
    assert_eq!(inner_read_backup_file(&json_path, None).unwrap(), json);
    assert!(!inner_is_encrypted_backup_file(&gz_path).unwrap());

    let restore = crate::test_db().await;
    inner_restore_data(&inner_read_backup_file(&gz_path, None).unwrap(), &restore)
        .await
        .unwrap();
    let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM customers")
        .fetch_one(&restore)
        .await
        .unwrap();
    assert_eq!(count.0, 1);

    std::fs::remove_dir_all(&dir).unwrap();
}
