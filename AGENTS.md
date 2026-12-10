# Agent instructions

Badger is a local-first macOS desktop app: a SvelteKit SPA (Svelte 5, Tailwind 3) inside a Tauri 2 WebView, with a Rust backend that owns a SQLite database. Read `docs/architecture.md` for the big picture; this file holds the rules and gotchas.

## Gates — all must pass before handing off

```bash
cargo test                          # Rust unit tests (in-memory SQLite)
cargo clippy --all -- -D warnings
cargo fmt --check
npm run check                       # svelte-check + TypeScript
npm run lint
node --test tests/*.mjs             # frontend unit tests
xcrun swift-format lint --strict -r shared/
(cd shared/BadgerCloudKit && TZ=Pacific/Auckland swift test)
```

On macOS every `cargo` build also compiles `shared/BadgerCloudKit` (`src-tauri/build.rs`), so it needs Xcode 27.

Prettier is not enforced and many files predate it. Do not reformat files you did not otherwise change.

CI for the Mac app runs only on `v*` tags: `release.yml` runs these gates, then publishes a macOS release that installed apps pick up through the updater. Nothing runs them on pushes or PRs. `ios.yml` runs the iOS gates (below) on PRs and pushes to `main` that touch iOS paths.

## Public repository hygiene

This repository is public (the updater reads `latest.json` from it). Never commit:

- Secrets: tokens, API keys, `.env` files, CloudKit management tokens.
- Apple signing material: team IDs, certificates (`*.p12`, `*.cer`), keys (`*.p8`), provisioning profiles. `DEVELOPMENT_TEAM` stays `""` in every build configuration; local signing goes in an ignored `ios/Local.xcconfig` or an uncommitted Xcode change, and Xcode Cloud patches the team in its own clone (`ios/ci_scripts/ci_post_clone.sh`).
- Personal domains, email addresses, or internal URLs and absolute paths from your machine.
- Real user data: databases (`*.db`, `*.sqlite*`), exports, backups, or screenshots that show them. Use seeded test data.

`.gitignore` blocks the common file types; check `git status` before committing anyway.

## Ground rules

- **Rust owns persistence and the file system.** The frontend only calls `invoke()`. It never touches SQLite or files directly.
- **SPA only.** `ssr = false`; Tauri APIs exist only in the WebView at runtime.
- **Dev data is isolated.** Debug builds use repo-local `.badger-dev/`. Never read, write, or delete `~/.badger/` — that is the user's real data.
- **No new dependencies** (npm or cargo) without asking. Prefer the stdlib, Svelte built-ins (`svelte/transition`, `svelte/animate`), and what is already in `package.json` / `Cargo.toml`.
- Match the surrounding file's style and indentation; files differ.

## Backend (Rust / Tauri)

Pattern for every command module in `src-tauri/src/commands/` (see `tasks.rs` as the reference):

1. `pub async fn inner_<name>(…, pool: &Pool<Sqlite>) -> Result<T, AppError>` holds the logic and validation.
2. A thin `#[tauri::command] pub async fn <name>(…, pool: State<'_, Pool<Sqlite>>)` wrapper calls it.
3. Unit tests in the same file call `inner_*` against `crate::test_db()`.

Gotchas:

- **Register new commands in both `generate_handler!` lists** in `src-tauri/src/lib.rs` (debug and release). Missing the release list breaks only the shipped app.
- **Argument names:** the frontend passes camelCase (`invoke('x', { projectId })`), and Tauri maps it to snake_case Rust parameters (`project_id`).
- **Columns are PascalCase** (`ProjectId`); structs are snake_case. Alias every selected column: `ProjectId AS project_id`.
- **Use runtime queries** (`sqlx::query`, `sqlx::query_as`), not the `query!` macros. `SQLX_OFFLINE` is set and there is no `.sqlx/` metadata.
- **Errors** are `AppError` and reach the user as their display string, so write messages for the user (`"Title is required"`). Return `AppError::Custom` for validation and not-found errors; never panic in commands.
- **Multi-step writes** go in a transaction (`pool.begin()`).
- **Note write paths must also feed the semantic index.** Call the `*_and_queue` / `delete_note_and_evict` helpers in `commands/notes.rs` (not bare `inner_*`) from wrappers so the note is re-embedded; see `docs/architecture.md` (Semantic search).
- **Task write paths must call `task_scheduler::tasks_changed(&app, pool)`** after committing (task and reminder commands, note wrappers that unlink or retitle linked tasks, restore). It emits `tasks-changed` and `reminders-changed` and recomputes the dock badge; without it the UI and badge go stale until the next 30 s tick. Completion uses `tasks_changed_later` and must also `hold` the task in `CloudSync` so iCloud Sync waits out the Undo window. See `docs/architecture.md` (Tasks).
- **iCloud Sync tracks writes with SQLite triggers** (`db.rs`, `sync_triggers`), so ordinary write paths need no sync code. A new synced column must be added to its table's trigger column list, `cloud_sync/records.rs`, `shared/BadgerCloudKit/Sources/BadgerCloudKit/Schema.swift` and `cloudkit-schema.ckdb` (`SchemaDriftTests` catches the last two disagreeing). Writes made inside a sync pass run with `applying_remote` set and refresh the UI through `tasks_refreshed` and the runner's events. Test sync rules against `cloud_sync::fake::FakeTransport` (two `Device`s sharing a `FakeServer`); stamps in tests must be later than "now" or local triggers win.
- **Never add `entitlements` to `tauri.conf.json`:** ad-hoc builds that claim iCloud entitlements are killed by macOS at launch. Release adds them in CI only (`docs/configuration.md`, macOS code signing). Locally, iCloud Sync reports `missingEntitlement`; that is expected.
- **A write that moves a reminder's fire time (due date or time, offset, custom time) must call `reconcile_reminders` in the same transaction.** It re-arms a reminder whose new time is in the future and dismisses one in the past silently; skipping it either fires a stale time or notifies on a due-date edit.
- **Semantic tests never download or load the model.** Use `FakeEmbedder` and `semantic::index::tests::ready_state`. Real-model tests are `#[ignore]`d; run them with `BADGER_MODEL_DIR=<dir> cargo test -p badger real_model -- --ignored --test-threads=1`.
- **`ort` downloads ONNX Runtime from `cdn.pyke.io` at build time**, so the first build (and any clean `target/`) needs network. Never add `unwrap`/`expect` on tokenizer, inference or download paths: release is `panic = "abort"`.
- **`js_runner` runs untrusted JS and release is `panic = "abort"`:** no `unwrap`/`expect`/panics on the run path, and host callbacks return `Result`. Never add a host function that reaches the DB or IPC beyond read-only `note()`: isolation is the point (see `docs/architecture.md`, Playground). Tests that use `Handle::block_on` need `#[tokio::test(flavor = "multi_thread")]`.
- **Quit/close must go through `flush_guard.rs`** (flushes unsaved notes). Don't restore the native macOS Quit menu item or exit via `std::process::exit`; both bypass `RunEvent::ExitRequested`. `AppHandle::restart`/`request_restart` ignore `prevent_exit`, so call `flush_guard::flush_frontend` before restarting (see `commands/updater.rs`).

### Schema changes

- Tables are created by `SCHEMA_SQL` in `src-tauri/src/db.rs` with `CREATE TABLE IF NOT EXISTS`. That does **not** alter existing tables.
- Changing an existing table needs an idempotent migration function in `db.rs`, called from `init_db` after `SCHEMA_SQL`, with a test that builds the old shape and migrates it. A destructive one-time migration is guarded by an `app_settings` marker, not by "the old table exists", so a downgrade and re-upgrade never repeats it. Once every install has upgraded, the migration and its test can be removed.
- `SCHEMA_SQL` runs against old table shapes first, so a standalone `CREATE INDEX` on a column that older databases lack fails at startup: put constraints inline in the table DDL, or create the index in the migration.
- Foreign keys are on. Choose `ON DELETE CASCADE` vs `SET NULL` on purpose and test it.
- **Every new table must be included in backup/restore** (`commands/backup.rs`), except derived indexes (`notes_fts`, `note_refs`, `note_embeddings`), which restore rebuilds: export, restore (overwrite-only: add an explicit `DELETE`, since cascades won't reach a new table), and `#[serde(default)]` on the new `BackupData` field so older backups still restore. Add a round-trip test.

## Frontend (Svelte 5 / SvelteKit)

- **Runes only:** `$state`, `$derived`, `$props`, `$effect`, `{#snippet}`/`{@render}`. No `export let`, no `$:`, and no stores (use `$app/state`, not `$app/stores`).
- **Types:** keep `src/lib/types.ts` in sync with the Rust structs (snake_case fields).
- **Imports:** SvelteKit 3 removed `$lib`; use `#lib/...` (package.json `imports`) with an explicit extension (`#lib/types.js`, `#lib/x.svelte.js`, `#lib/components/X.svelte`). Extensionless `#lib` imports build but fail `npm run check`.
- **Config:** SvelteKit config lives in the `sveltekit({...})` plugin in `vite.config.ts`; `svelte.config.js` is no longer supported.
- **Pure helpers** go in `src/lib/*.ts`; test them with `node:test` under `tests/`. A tested module that imports `#lib/x.js` needs `import './helpers/lib-resolve.mjs'` first in the test (node can't resolve `.js` to `.ts`); see `tests/calc.test.mjs`.
- **Styles:** use Tailwind utilities in markup. Shared or `@apply` classes go in `src/app.css` under `@layer components`, not in component `<style>` blocks, because svelte-check warns about `@apply` there.
- **Dynamic classes:** Tailwind only emits `app.css` component classes whose full name appears literally in `src/**` (`content` scan). Write out `cm-link-kind-task` in full; never build it as `` `cm-link-kind-${x}` ``.
- **Icons:** `@lucide/svelte`, imported per icon (`import X from '@lucide/svelte/icons/x'`).
- **Routes:** add new pages to `navLinks` in `src/lib/nav.ts` (it feeds ⌘K in both windows; `as const` keeps `resolve()` type-checked), and to a group in `tabGroups` in `src/routes/+layout.svelte` if the page gets a nav tab. The two reports share one "Reports" tab and switch with `ReportSwitch.svelte`; Settings is the gear.
- **Pickers:** reuse `src/lib/components/Combobox.svelte` for customer, project, and issue selection.
- **Menus:** reuse `src/lib/components/ContextMenu.svelte` (items `{label, icon, hint, danger, confirm, run}`; `confirm` makes the item ask first, inline) for popup action menus; position with `placeMenu` in `src/lib/context-menu.ts`.
- `svelte-ignore state_referenced_locally` is acceptable only for intentionally snapshotting a prop at mount (see `TaskRemindDialog.svelte`).

## UI / UX

The user cares about polish. A plain CRUD table was rejected for todos (replaced by a kanban board, since merged into the date-grouped Tasks list with quick-add, a details panel and a completion animation), so design the interaction for the workflow, not the data shape.

Design language (follow existing pages before inventing):

- Palette: slate neutrals, with sky for active/drag, emerald for done, red for overdue/errors, amber for due today, and violet for issue links.
- Dark mode: every color utility needs a `dark:` counterpart (class strategy). Dark uses the `neutral` grays (not slate, which reads blue): `neutral-950` page / `neutral-900` card / `neutral-800` ring, text `neutral-100`/`neutral-400`, accents `-400` text on `-500/10` tints. Prefer `app.css` primitives, which already handle it. Screenshot both themes.
- Surfaces: `rounded-xl`/`rounded-2xl`, `ring-1 ring-slate-200`, `shadow-sm`, lifting on hover (`hover:-translate-y-0.5 hover:shadow-md`).
- No page title bands: the active nav tab already names the page. Each page has an `sr-only` `<h1>` and starts directly with content in `table-card` / `panel-card` or purpose-built layouts. Put totals beside the control that scopes them (`toolbar-stat*` in a `table-toolbar`), not in a header.
- Reuse the `app.css` primitives: `btn-primary`, `btn-secondary(-sm)`, `btn-danger(-sm)`, `btn-icon-*`, `form-input`, `form-select`, `form-textarea`, `form-label`, `form-error`, `alert-*`.
- States: show an empty state ("No cards"), show inline errors near the action, and confirm destructive actions inline rather than with `confirm()`.
- Motion: short (150–200 ms) `fade`/`scale`/`flip` from Svelte. No animation libraries.
- Keyboard: Enter submits, Esc cancels or closes, and clickable cards are focusable (`role="button"`, `tabindex="0"`).
- Drag and drop: use pointer events, not HTML5 DnD (Tauri's file-drop handling can block it). See `src/lib/components/NoteTree.svelte`.

**Check UI work visually before handing off.** The app can't run headless, but the built SPA can:

1. `npm run vite:build`
2. Use Playwright (`playwright-core` installed outside the repo, with a browser from `~/.cache/ms-playwright`) to load `build/` via `page.route`, falling back to `index.html` for SPA routes.
3. Mock the backend with `page.addInitScript`, setting `window.__TAURI_INTERNALS__ = { transformCallback: () => 0, invoke: async (cmd, args) => … }` and returning realistic data per command.
4. Screenshot the key states (empty, populated, error, mid-interaction) and look at them. Say in the handoff that this was a mocked render and not the Tauri shell.

## iOS (Swift / SwiftUI)

The iPhone app is under `ios/`; layout, test tiers and owner setup are in `docs/ios-setup.md`. Gates, in fail-fast order (CI runs the same):

```bash
xcrun swift-format lint --strict -r ios/ shared/
(cd ios/Packages/BadgerCore && TZ=Pacific/Auckland swift test)
ios/scripts/test-ci-post-clone.sh
xcodebuild test -project ios/Badger.xcodeproj -scheme Badger -testPlan BadgerCI \
  -destination "platform=iOS Simulator,id=<UDID>" -parallel-testing-enabled NO
```

Testing pyramid; put each test in the lowest tier that can catch the bug:

1. **`BadgerCore` (`swift test`, no simulator):** all logic, parsing and view models. Keep the app target a thin shell so this tier stays the biggest.
2. **`BadgerTests` (`BadgerUnit` plan):** only what needs the built app bundle, such as `BundleMetadataTests`.
3. **`BadgerUITests` smoke (`BadgerCI` plan, every PR):** journeys across screens, not one test per view or per copy variant. Every test is a cold launch (~5–20 s on CI): add one only when no lower tier can catch the bug, and extend an existing journey before adding a class. Never assert absence with `waitForExistence(timeout:)` (it burns the whole timeout); check `exists` after the screen is known to be loaded.
4. **Screenshots (`BadgerScreenshots` plan, on demand):** subclass `ScreenshotUITestCase`; it skips itself unless the plan sets `BADGER_SCREENSHOT_RUN=1`, and `BadgerCI` also lists screenshot classes in `skippedTests`. Never put PR-evidence screenshots in smoke tests.

Debug launch arguments (parsed by `LaunchConfig` in `BadgerCore`, applied by `ios/Badger/AppLaunchConfig.swift`, compiled out of Release): `-badger-ui-test` (no animations), `-badger-now <ISO8601>` (fixed clock), `-badger-disable-sync`, `-badger-reset-store`, `-badger-appearance light|dark`; future seeds use `-badger-seed-<name>`. `LocalUITestCase.launch()` passes the first three on every launch. A new argument gets a parser test in `BadgerCore` first.

Rules and gotchas:

- **Persistence:** never `try!` (`.swift-format` enforces `NeverUseForceTry`) and never fall back to an in-memory database when the store fails to open; show a recovery screen instead, or the user's data silently vanishes on the next write.
- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` is set on the app target only. `BadgerCore` and future packages stay nonisolated so SQLite and CloudKit work can run off the main actor.
- **Use your own simulator** (`xcrun simctl create`), never `booted`: other runs may share the machine. Pass `-parallel-testing-enabled NO` for UI tests; parallel clones time out launching the app.
- **`TZ=Pacific/Auckland` comes from the test plans**, not the scheme (a scheme with test plans ignores its own test environment). A new plan needs the `TZ` entry or `TimeZoneTests` fails. Env vars for the UI test runner from the command line need the `TEST_RUNNER_` prefix (`TEST_RUNNER_BADGER_SKIP_SCREENSHOTS=1`).
- **Appearance:** the iOS 27.2 simulator applies `XCUIDevice.appearance` and `simctl ui appearance` only after a reboot, so screenshot tests force a scheme with `-badger-appearance`.
- `Info.plist` and `Badger.entitlements` sit in the synchronized `Badger` folder and are listed in its membership exceptions; a new non-resource file there needs the same, or the build fails with "Multiple commands produce".
- `aps-environment` is `development` in git; Xcode rewrites it to `production` when archiving for distribution. Don't change it by hand.
- Builds print three `appintentsmetadataprocessor` "Metadata extraction skipped" warnings: Xcode noise for an app without App Intents, not a project warning.

## Git and PRs

- Branches: `feature/<short_description>` or `bugfix/<short_description>`. Never commit to `main`.
- Commit messages use conventional prefixes: `feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`.
- Open PRs as drafts. Report verification honestly, including checks that could not run.

## Reference

- `docs/architecture.md` — structure, data flow, storage locations
- `docs/data-and-backup.md` — schema, backup format, restore modes
- `docs/development-notes.md` — command pattern, test fixture, dev seed
- `docs/configuration.md` — Tauri, build, and tooling config
- `docs/ios-setup.md` — iOS layout, test tiers, signing, Xcode Cloud, CloudKit setup
- `docs/roadmap.md` — planned work in priority order
