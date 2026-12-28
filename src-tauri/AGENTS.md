# Backend (Rust / Tauri)

## Gates — all must pass locally before handing off

CI runs `cargo fmt --check` on Linux (`linux.yml` via `linux-gates.yml`) and `cargo test`, `cargo clippy` and the BadgerCloudKit `swift test` on macOS (`mac.yml` via `mac-gates.yml`), on PRs and pushes to `main`; `release.yml` reuses both on `v*` tags. Still run them all locally before handing off:

```bash
cargo test                          # Rust unit tests (in-memory SQLite)
cargo clippy --all -- -D warnings
cargo fmt --check
xcrun swift-format lint --strict -r shared/          # from the repo root
(cd shared/BadgerCloudKit && TZ=Pacific/Auckland swift test)
```

On macOS every `cargo` build also compiles `shared/BadgerCloudKit` (`src-tauri/build.rs`), so it needs Xcode 27.

## Storage boundaries

- **Rust owns persistence and the file system.** The frontend only calls `invoke()` and never touches SQLite or files directly.
- **Dev data is isolated.** Debug builds use repo-local `.badger-dev/`. Never read, write, or delete `~/.badger/` — that is the user's real data.

## Command module pattern

Pattern for every command module in `src-tauri/src/commands/` (see `tasks.rs` as the reference):

1. `pub async fn inner_<name>(…, pool: &Pool<Sqlite>) -> Result<T, AppError>` holds the logic and validation.
2. A thin `#[tauri::command] pub async fn <name>(…, pool: State<'_, Pool<Sqlite>>)` wrapper calls it.
3. Unit tests in the same file (or the module's `tests.rs`) call `inner_*` against `crate::test_db()`.

## Gotchas

- **New `include_str!` of a file outside `src-tauri/`:** add that file to both path lists in `.github/workflows/mac.yml`, or changes to it skip the Rust tests.
- **Register new commands in both `generate_handler!` lists** in `src-tauri/src/lib.rs` (debug and release). Missing the release list breaks only the shipped app.
- **Argument names:** the frontend passes camelCase (`invoke('x', { projectId })`), and Tauri maps it to snake_case Rust parameters (`project_id`).
- **Columns are PascalCase** (`ProjectId`); structs are snake_case. Alias every selected column: `ProjectId AS project_id`.
- **Use runtime queries** (`sqlx::query`, `sqlx::query_as`), not the `query!` macros. `SQLX_OFFLINE` is set and there is no `.sqlx/` metadata.
- **Errors** are `AppError` and reach the user as their display string, so write messages for the user (`"Title is required"`). Return `AppError::Custom` for validation and not-found errors; never panic in commands.
- **Multi-step writes** go in a transaction (`pool.begin()`).
- **Note write paths must also feed the semantic index.** Call the `*_and_queue` / `delete_note_and_evict` helpers in `commands/notes.rs` (not bare `inner_*`) from wrappers so the note is re-embedded; see `docs/architecture.md` (Semantic search).
- **Task write paths must call `task_scheduler::tasks_changed(&app, pool)`** after committing (task and reminder commands, note wrappers that unlink or retitle linked tasks, restore). It emits `tasks-changed` and `reminders-changed` and recomputes the dock badge; without it the UI and badge go stale until the next 30 s tick. Completion uses `tasks_changed_later` and must also `hold` the task in `CloudSync` before it commits, so iCloud Sync waits out the Undo window. See `docs/architecture.md` (Tasks).
- **iCloud Sync tracks writes with SQLite triggers** (`db/sync.rs`, `sync_triggers`), so ordinary write paths need no sync code. A new synced column must be added to its table's trigger column list, `cloud_sync/records.rs`, `shared/BadgerCloudKit/Sources/BadgerCloudKit/Schema.swift` and `cloudkit-schema.ckdb` (`SchemaDriftTests` catches the last two disagreeing). Writes made inside a sync pass run with `applying_remote` set and refresh the UI through `tasks_refreshed` and the runner's events. Test sync rules against `cloud_sync::fake::FakeTransport` (two `Device`s sharing a `FakeServer`); stamps in tests must be later than "now" or local triggers win.
- **Never add `entitlements` to `tauri.conf.json`:** ad-hoc builds that claim iCloud entitlements are killed by macOS at launch. Release adds them in CI only (`docs/configuration.md`, macOS code signing). Locally, iCloud Sync reports `missingEntitlement`; that is expected.
- **A write that moves a reminder's fire time (due date or time, offset, custom time) must call `reconcile_reminders` in the same transaction.** It re-arms a reminder whose new time is in the future and dismisses one in the past silently; skipping it either fires a stale time or notifies on a due-date edit.
- **Semantic tests never download or load the model.** Use `FakeEmbedder` and `semantic::index::tests::ready_state`. Real-model tests are `#[ignore]`d; run them with `MallocLargeCache=0 BADGER_MODEL_DIR=<dir> cargo test -p badger real_model -- --ignored --test-threads=1`.
- **`ort` downloads ONNX Runtime from `cdn.pyke.io` at build time**, so the first build (and any clean `target/`) needs network. Never add `unwrap`/`expect` on tokenizer, inference or download paths: release is `panic = "abort"`.
- **`js_runner` runs untrusted JS and release is `panic = "abort"`:** no `unwrap`/`expect`/panics on the run path, and host callbacks return `Result`. Never add a host function that reaches the DB or IPC beyond read-only `note()`: isolation is the point (see `docs/architecture.md`, Playground). Tests that use `Handle::block_on` need `#[tokio::test(flavor = "multi_thread")]`.
- **Quit/close must go through `flush_guard.rs`** (flushes unsaved notes). Don't restore the native macOS Quit menu item or exit via `std::process::exit`; both bypass `RunEvent::ExitRequested`. `AppHandle::restart`/`request_restart` ignore `prevent_exit`, so call `flush_guard::flush_frontend` before restarting (see `commands/updater.rs`).

### Schema changes

- Tables are created by `SCHEMA_SQL` in `src-tauri/src/db.rs` with `CREATE TABLE IF NOT EXISTS`. That does **not** alter existing tables.
- Changing an existing table needs an idempotent migration function in `db.rs` (or a `db/` module), called from `init_db` after `SCHEMA_SQL`, with a test that builds the old shape and migrates it. A destructive one-time migration is guarded by an `app_settings` marker, not by "the old table exists", so a downgrade and re-upgrade never repeats it. Once every install has upgraded, the migration and its test can be removed.
- `SCHEMA_SQL` runs against old table shapes first, so a standalone `CREATE INDEX` on a column that older databases lack fails at startup: put constraints inline in the table DDL, or create the index in the migration.
- Foreign keys are on. Choose `ON DELETE CASCADE` vs `SET NULL` on purpose and test it.
- **Every new table must be included in backup/restore** (`commands/backup.rs`, `commands/backup/data.rs` and `restore.rs`), except derived indexes (`notes_fts`, `note_refs`, `note_embeddings`), which restore rebuilds: export, restore (overwrite-only: add an explicit `DELETE`, since cascades won't reach a new table), and `#[serde(default)]` on the new `BackupData` field so older backups still restore. Add a round-trip test.
