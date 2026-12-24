# Development notes

## Backend command pattern

The Rust backend exposes Tauri commands that return `Result<T, AppError>`. `AppError` is serialized as a display string, so frontend code receives user-visible error text instead of a custom error object graph.

This keeps command boundaries simple:

- frontend calls `invoke()`
- backend validates and queries
- success returns JSON data
- failure returns a serialized error string

## Shared test database fixture

Rust tests use a shared `test_db()` helper defined at crate root. It creates an in-memory SQLite pool and applies the schema before each test module uses it.

That pattern matters because it keeps backend tests:

- isolated from the real user database
- fast enough for unit-level command testing
- aligned with the production schema

## Development-only seed data

`src-tauri/src/dev_seed.rs` is compiled only in debug builds. The command is registered only when `debug_assertions` are enabled, which means:

- seed tooling is available during local development
- release builds do not expose the seed command

Debug builds also keep their runtime database and logs under repo-local `.badger-dev/`, which keeps seed workflows away from the live `~/.badger/` data used by non-debug builds.

The seed workflow populates sample customers, projects, issues, and time entries anchored to recent dates so reporting screens have realistic data to display.

Notes and folders are seeded separately: whenever the `notes` table is empty, the seed adds sample notes covering every live-preview element plus a `Projects / Archive` folder pair holding one note. This happens even if the customer seed is skipped because customers already exist, so older dev databases get notes too.

The Seed button (Settings › Dev) also adds 16 bilingual sample notes (100–200 words each) to a root `Samples` folder for trying semantic search: Swedish/English pairs on the same topic in different words (budget, release date, onboarding, invoice dispute, backups, accessibility, summer leave) plus two unrelated decoys. Titles that already exist are skipped, so it works on a dev database that already has notes and is safe to click again.

Tasks are seeded too, whenever the `tasks` table is empty (also when customers or notes already exist): eleven samples anchored to now. They cover one overdue and issue-linked, one due in three hours and linked to the "Weekly sync" note when that note exists (with "At due time" and 15-minute reminders), one tomorrow at 14:00, a weekday "Standup notes" at 09:00 and a monthly "Pay rent" on the 25th, an undated one, one with a custom reminder in an hour, a plain one, one whose reminder went off half an hour ago (a sent reminder: a toast and the overdue count, straight away), and two completed. Seeded times are relative to the moment you click Seed, so a row can already be overdue by the time you look.

A sample playground script ("Tasks in Weekly sync", which reads the seeded "Weekly sync" note through `note()`) is seeded whenever the `scripts` table is empty, also when customers or notes already exist.

## Semantic search tests

Unit tests never download or load the embedding model. Embedding sits behind the `Embedder` trait and tests use `FakeEmbedder` (deterministic vectors, a word-count token counter); `semantic::index::tests::ready_state` builds a ready `SemanticState` around one. Download tests run against a local fake source, not the network.

`src-tauri/src/semantic/real_model_tests.rs` holds `#[ignore]`d tests against the real model. They download nothing: enable semantic search in a debug build first (files land in `.badger-dev/models/`), or point `BADGER_MODEL_DIR` at a directory with `model_quantized.onnx` and `tokenizer.json`:

```bash
BADGER_MODEL_DIR=<dir> cargo test -p badger real_model -- --ignored --nocapture --test-threads=1
```

`real_model_spike` also compares against the fp32 export when `model.onnx` is in the same directory, and prints the timing, int8-vs-fp32 overlap and the similarity-floor sweeps (fixed floor, then the relative rule's `MARGIN` and `ABSOLUTE_FLOOR` over topic and off-topic queries); rerun it when the model, chunker or prefixes change (see `similarity_floor` in `semantic/fusion.rs`). `real_model_sample_notes` checks the rule on the dev seed's 16 sample notes through hybrid search and prints every note's score, the median and the floor per query.

## Playground engine tests

`js_runner` tests (`src-tauri/src/js_runner/tests.rs`) run real QuickJS with short injected limits and need no network or model. Tests that reach `note()` through `Handle::block_on` (`commands/playground.rs`) must use `#[tokio::test(flavor = "multi_thread")]`. One `#[ignore]`d test stresses out-of-memory handling in a release build, to show the engine's OOM assert can't abort the app:

```bash
cargo test --release js_runner::tests::oom_stress -- --ignored
```

## Report and restore behavior worth knowing

- Weekly and monthly reports are computed in Rust rather than assembled entirely in the frontend
- Backup export/import also stays in Rust so file access and SQLite writes remain on the native side
- Backup/restore UI lives in the Settings page (Backup & Restore tab)

## Formatting and lint split

Frontend formatting and linting are handled by the Node toolchain, while Rust quality checks are handled by Cargo commands. `eslint.config.js` explicitly ignores generated directories and the Rust backend tree, so JavaScript linting expectations stop at the frontend boundary.

## Automatic reruns of macOS CI jobs

GitHub sometimes has no macOS runner. It then cancels the job after about 15 minutes with zero steps and the annotation `The job was not acquired by Runner of type hosted even after multiple attempts`. `.github/workflows/rerun-macos-jobs.yml` reruns only that job, through `scripts/rerun-macos-jobs.py`.

<<<<<<< HEAD
- **Trigger:** when an `iOS`, `Mac` or `Release` run ends red, a Linux job starts and follows that run: it waits, reruns the job and watches the result until the run needs no more reruns. That takes up to about 4 hours. If the run isn't red for lack of a runner, the job ends at once.
- **Backup:** a timer (every 10 minutes, but GitHub often starts it hours late) and a manual start each check all recent runs once. They follow the same rules and look at the run again just before each rerun, so they can overlap with a job that is following a run.
- **Limit:** five reruns per run, at least 5, 10, 20, 40 and 80 minutes after the job was cancelled. Reruns started by hand count too. After the fifth it stops and says so in its job summary.
- **Never rerun:** a run with a newer run on the same branch, a PR that is closed or has a newer commit, a run whose branch no longer exists, and any run where a job failed, timed out or was cancelled for another reason. The backup leaves runs created more than two days ago alone.
- **Releases:** a rerun of `Release` publishes the release if its checks pass, up to about 4 hours after the tag was pushed. A release run is also left alone when its tag is gone, when a newer `v*` tag exists (a higher version, or one pushed later), when a published GitHub release for the tag exists, or when the publishing job started and then failed in any attempt. A release created by hand on GitHub counts as published even before the app is built, so rerun that one by hand. To stop a pending release, delete its tag or turn the reruns off.
=======
- **Trigger:** when an `iOS` or `Mac` run ends red, a Linux job starts and follows that run: it waits, reruns the job and watches the result until the run needs no more reruns. That takes up to about 4 hours. If the run isn't red for lack of a runner, the job ends at once.
- **Backup:** a timer (every 10 minutes, but GitHub often starts it hours late) and a manual start each check all recent runs once. They follow the same rules and look at the run again just before each rerun, so they can overlap with a job that is following a run.
- **Limit:** five reruns per run, at least 5, 10, 20, 40 and 80 minutes after the job was cancelled. Reruns started by hand count too. After the fifth it stops and says so in its job summary.
- **Never rerun:** a run with a newer run on the same branch, a PR that is closed or has a newer commit, a run whose branch no longer exists, and any run where a job failed, timed out or was cancelled for another reason. The backup leaves runs created more than two days ago alone.
>>>>>>> origin/main
- **Security:** the job can write to Actions, so it only runs the script from `main`, never PR code.
- **Turn it off:** `gh workflow disable rerun-macos-jobs.yml`; `gh workflow enable rerun-macos-jobs.yml` turns it back on. A job that is already following a run checks this before every rerun and stops within about 5 minutes. GitHub also disables scheduled workflows after 60 days without repository activity.
- **Run the backup now:** `gh workflow run rerun-macos-jobs.yml`.

If GitHub changes the annotation text, nothing is rerun until `NOT_ACQUIRED` in the script is updated.
