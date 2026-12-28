use super::*;
use crate::commands::backup::file::ENCRYPTED_BACKUP;

#[tokio::test]
async fn test_startup_backup_retention_get_set_roundtrip() {
    let pool = crate::test_db().await;

    let default_retention = inner_get_startup_backup_retention(&pool)
        .await
        .expect("reading default retention should succeed");
    assert_eq!(default_retention, 3);

    let saved = inner_set_startup_backup_retention(7, &pool)
        .await
        .expect("setting retention to 7 should succeed");
    assert_eq!(saved, 7);

    let read_back = inner_get_startup_backup_retention(&pool)
        .await
        .expect("reading updated retention should succeed");
    assert_eq!(read_back, 7);

    let saved_zero = inner_set_startup_backup_retention(0, &pool)
        .await
        .expect("setting retention to 0 should succeed");
    assert_eq!(saved_zero, 0);

    let read_zero = inner_get_startup_backup_retention(&pool)
        .await
        .expect("reading retention of 0 should succeed");
    assert_eq!(read_zero, 0);
}

fn unique_test_dir(name: &str) -> std::path::PathBuf {
    let unique = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .expect("system clock before unix epoch")
        .as_nanos();
    let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join("test-artifacts")
        .join(format!("{name}-{unique}"));
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

#[tokio::test]
async fn test_list_startup_backups_reads_the_configured_folder() {
    let root = unique_test_dir("list-backups");
    let db_path = root.join("badger.db");
    let custom = root.join("custom");
    std::fs::create_dir_all(&custom).unwrap();
    let pool = crate::test_db().await;
    let day = chrono::NaiveDate::from_ymd_opt(2026, 5, 9).unwrap();
    crate::startup_backup::write_daily_backup(&custom, day, b"x", false).unwrap();

    assert!(inner_list_startup_backups(&db_path, &pool)
        .await
        .unwrap()
        .is_empty());
    inner_set_backup_dir(Some(custom.to_str().unwrap()), &db_path, &pool)
        .await
        .unwrap();
    let summaries = inner_list_startup_backups(&db_path, &pool).await.unwrap();
    assert_eq!(summaries.len(), 1);
    assert_eq!(summaries[0].date, "2026-05-09");

    std::fs::remove_dir_all(&root).unwrap();
}

#[tokio::test]
async fn test_backup_dir_setting_validates_and_resets() {
    let root = unique_test_dir("backup-dir-setting");
    let db_path = root.join("badger.db");
    let pool = crate::test_db().await;

    let settings = inner_get_backup_settings(&db_path, &pool).await.unwrap();
    assert!(settings.is_default_dir);
    assert_eq!(settings.dir, root.join("backups").to_string_lossy());
    assert_eq!(settings.public_key, None);

    let missing = root.join("missing");
    let err = inner_set_backup_dir(Some(missing.to_str().unwrap()), &db_path, &pool)
        .await
        .unwrap_err();
    assert!(err.to_string().starts_with("Backup folder not found"));
    assert!(
        inner_get_backup_settings(&db_path, &pool)
            .await
            .unwrap()
            .is_default_dir
    );

    let settings = inner_set_backup_dir(Some(root.to_str().unwrap()), &db_path, &pool)
        .await
        .unwrap();
    assert!(!settings.is_default_dir);
    assert_eq!(settings.dir, root.to_string_lossy());

    let settings = inner_set_backup_dir(None, &db_path, &pool).await.unwrap();
    assert!(settings.is_default_dir);
    std::fs::remove_dir_all(&root).unwrap();
}

#[tokio::test]
async fn test_enable_encryption_requires_matching_secret_and_never_stores_it() {
    let db_path = Path::new("/tmp/unused/badger.db");
    let pool = crate::test_db().await;
    let key = crate::backup_crypto::generate_key();
    let other = crate::backup_crypto::generate_key();

    assert!(inner_enable_backup_encryption(
        &key.public_key,
        Some(&other.secret_key),
        db_path,
        &pool
    )
    .await
    .is_err());
    let truncated = &key.secret_key[..20];
    assert!(
        inner_enable_backup_encryption(&key.public_key, Some(truncated), db_path, &pool)
            .await
            .is_err()
    );
    assert_eq!(
        inner_get_backup_settings(db_path, &pool)
            .await
            .unwrap()
            .public_key,
        None,
        "still off after failed confirmations"
    );

    let settings =
        inner_enable_backup_encryption(&key.public_key, Some(&key.secret_key), db_path, &pool)
            .await
            .unwrap();
    assert_eq!(
        settings.public_key.as_deref(),
        Some(key.public_key.as_str())
    );

    let values: Vec<String> = sqlx::query_scalar("SELECT Value FROM app_settings")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert!(values.iter().all(|v| !v.contains("AGE-SECRET-KEY")));

    let settings = inner_disable_backup_encryption(db_path, &pool)
        .await
        .unwrap();
    assert_eq!(settings.public_key, None);
}

#[tokio::test]
async fn test_enable_encryption_with_own_public_key_and_rejects_invalid() {
    let db_path = Path::new("/tmp/unused/badger.db");
    let pool = crate::test_db().await;
    let key = crate::backup_crypto::generate_key();

    let err = inner_enable_backup_encryption("age1nope", None, db_path, &pool)
        .await
        .unwrap_err();
    assert!(err.to_string().starts_with("Not a valid age public key"));

    let settings =
        inner_enable_backup_encryption(&format!(" {}\n", key.public_key), None, db_path, &pool)
            .await
            .unwrap();
    assert_eq!(
        settings.public_key.as_deref(),
        Some(key.public_key.as_str()),
        "trimmed"
    );
}

#[tokio::test]
async fn test_restore_encrypted_backup_file_with_key() {
    let pool = crate::test_db().await;
    seed_test_data(&pool).await;
    let json = inner_backup_data(&pool).await.unwrap();
    let key = crate::backup_crypto::generate_key();
    let other = crate::backup_crypto::generate_key();
    let dir = unique_test_dir("encrypted-restore");
    let path = dir.join("badger-2026-11-12.json.gz.age");
    let bytes =
        crate::backup_crypto::encrypt(&key.public_key, &encode_backup(&json).unwrap()).unwrap();
    std::fs::write(&path, bytes).unwrap();

    assert!(inner_is_encrypted_backup_file(&path).unwrap());
    let err = inner_read_backup_file(&path, None).unwrap_err();
    assert_eq!(err.to_string(), ENCRYPTED_BACKUP);
    let err = inner_read_backup_file(&path, Some(&other.secret_key)).unwrap_err();
    assert_eq!(err.to_string(), crate::backup_crypto::WRONG_KEY);
    assert_eq!(
        inner_read_backup_file(&path, Some(&key.secret_key)).unwrap(),
        json
    );

    let restore = crate::test_db().await;
    inner_restore_data(
        &inner_read_backup_file(&path, Some(&key.secret_key)).unwrap(),
        &restore,
    )
    .await
    .unwrap();
    let count: (i64,) = sqlx::query_as("SELECT COUNT(*) FROM customers")
        .fetch_one(&restore)
        .await
        .unwrap();
    assert_eq!(count.0, 1);
    std::fs::remove_dir_all(&dir).unwrap();
}

#[tokio::test]
async fn test_delete_unencrypted_backups_in_configured_folder() {
    let root = unique_test_dir("delete-unencrypted");
    let db_path = root.join("badger.db");
    let pool = crate::test_db().await;
    inner_set_backup_dir(Some(root.to_str().unwrap()), &db_path, &pool)
        .await
        .unwrap();
    let day = |d| chrono::NaiveDate::from_ymd_opt(2026, 5, d).unwrap();
    crate::startup_backup::write_daily_backup(&root, day(8), b"plain", false).unwrap();
    crate::startup_backup::write_daily_backup(&root, day(9), b"age", true).unwrap();

    assert_eq!(
        inner_delete_unencrypted_backups(&db_path, &pool)
            .await
            .unwrap(),
        1
    );
    let summaries = inner_list_startup_backups(&db_path, &pool).await.unwrap();
    assert_eq!(summaries.len(), 1);
    assert!(summaries[0].encrypted);
    std::fs::remove_dir_all(&root).unwrap();
}
