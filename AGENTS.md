# Agent instructions

Badger is a local-first macOS desktop app (SvelteKit 3 / Svelte 5 SPA in Tauri 2 + Rust/SQLite backend) and an iPhone app (`ios/`). Stack-specific gates, patterns, and gotchas live in subtree files:

- `src-tauri/AGENTS.md` — Rust / Tauri backend, SQLite schema, migrations, backups
- `src/AGENTS.md` — Svelte 5 / SvelteKit frontend, Tailwind UI/UX, mocked visual checks
- `ios/AGENTS.md` — Swift / SwiftUI iPhone app, test tiers, simulator rules
- `docs/` — `architecture.md`, `data-and-backup.md`, `development-notes.md`, `configuration.md`, `ios-setup.md`, `roadmap.md`

## Public repository hygiene

This repository is public (the updater reads `latest.json` from it). Never commit:

- Secrets: tokens, API keys, `.env` files, CloudKit management tokens.
- Apple signing material: team IDs, certificates (`*.p12`, `*.cer`), keys (`*.p8`), provisioning profiles. `DEVELOPMENT_TEAM` stays `""` in every build configuration; local signing goes in an ignored `ios/Local.xcconfig` or an uncommitted Xcode change, and Xcode Cloud patches the team in its own clone (`ios/ci_scripts/ci_post_clone.sh`).
- Personal domains, email addresses, or internal URLs and absolute paths from your machine.
- Real user data: databases (`*.db`, `*.sqlite*`), exports, backups, or screenshots that show them. Use seeded test data.

`.gitignore` blocks the common file types; check `git status` before committing anyway.

## Rules, Git, and CI

- **No new dependencies** (npm or cargo) without asking. Prefer the stdlib, Svelte built-ins (`svelte/transition`, `svelte/animate`), and what is already in `package.json` / `Cargo.toml`.
- **Formatting:** Prettier is not enforced and many files predate it. Match the surrounding file's style and indentation; do not reformat files you did not otherwise change.
- **Git and PRs:** branch `feature/<short_description>` or `bugfix/<short_description>` (never commit to `main`); use conventional commits (`feat:`, `fix:`, `docs:`, `chore:`, `refactor:`, `test:`); open PRs as drafts and report verification honestly, including checks that could not run.
- **CI coverage split:** `ios.yml` runs on PRs (thin UI smoke) and pushes to `main` (all UI journeys) touching `ios/**`, `shared/BadgerCloudKit/**` or `tests/fixtures/**`. The Mac app's gates are split by runner, on PRs and pushes to `main`: `linux.yml` runs the frontend gates, `cargo fmt --check`, the updater public key check and the rerun-script tests (via `linux-gates.yml`), plus warning-only dependency audits (`cargo deny`, `npm audit --omit=dev`), for frontend, Rust, script or root build paths; `mac.yml` runs `cargo clippy`, `cargo test`, the `shared/BadgerCloudKit` tests and the signing-profile script tests on macOS (via `mac-gates.yml`), only for paths those read. `release.yml` runs both gate workflows before publishing on `v*` tags. Still run the relevant gates locally before handing off.
