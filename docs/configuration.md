# Configuration

## Runtime locations

Badger uses different runtime roots depending on how the app is started:

Development (`npm run dev` / debug builds):

```text
.badger-dev/badger.db
.badger-dev/logs/
.badger-dev/backups/
.badger-dev/models/
```

Non-debug builds (installed app / release bundle):

```text
~/.badger/badger.db
~/.badger/logs/
~/.badger/backups/
~/.badger/models/
```

In development, `.badger-dev/` lives at the repo root. The database file is created on startup if it does not exist, and log files are written with daily rotation. Automatic backups are stored in the `backups/` subdirectory unless another folder is chosen in Settings. `models/` holds the semantic search model once the user enables it (see `docs/architecture.md`, Semantic search); it is created on first download.

## Key configuration files

| File | Purpose |
| --- | --- |
| `src-tauri/tauri.conf.json` | Tauri app metadata, build hooks, bundle targets, window config, icon list |
| `vite.config.ts` | Frontend dev server port, strict-port behavior, optional Tauri host/HMR wiring, and SvelteKit config (static adapter with `index.html` fallback) |
| `src-tauri/Entitlements.plist` | Release-only iCloud and push entitlements (see macOS code signing below); holds no team ID |
| `src-tauri/build.rs` | On macOS, builds `shared/BadgerCloudKit` with `swift build` and links it (needs Xcode 27 / Swift tools 6.4), plus clang's runtime for ONNX Runtime |
| `.cargo/config.toml` | Forces SQLx offline mode |
| `eslint.config.js` | Frontend linting rules and ignored generated/backend paths |
| `ios/Badger.xcodeproj` | iOS app project and shared `Badger` scheme; test plans in `ios/TestPlans/` (see `docs/ios-setup.md`) |
| `.swift-format` | Swift formatting and lint rules for `ios/` |
| `.github/workflows/ios.yml` | iOS CI on pull requests and pushes to `main` that touch iOS paths |
| `.github/workflows/linux.yml` | Linux CI for the Mac app on pull requests and pushes to `main` that touch frontend, Rust, script or root build paths (calls `linux-gates.yml` and runs warning-only `cargo deny` / `npm audit`) |
| `.github/workflows/linux-gates.yml` | Reusable gates that need no Mac (frontend build, check, lint and unit tests, `cargo fmt`, updater public key, rerun-script tests), called by both `linux.yml` and `release.yml` |
| `.github/workflows/mac.yml` | Mac CI on pull requests and pushes to `main` that touch Rust, `shared/BadgerCloudKit`, the fixtures Rust embeds or the signing-profile script (calls `mac-gates.yml`) |
| `.github/workflows/mac-gates.yml` | Reusable macOS gates (`cargo clippy`, `cargo test`, BadgerCloudKit and signing-profile script tests), called by both `mac.yml` and `release.yml` |
<<<<<<< HEAD
| `.github/workflows/rerun-macos-jobs.yml` | Reruns iOS, Mac and Release jobs that never got a macOS runner, started when such a run ends red, with a timer as backup (see `docs/development-notes.md`) |
=======
| `.github/workflows/rerun-macos-jobs.yml` | Reruns iOS and Mac jobs that never got a macOS runner, started when such a run ends red, with a timer as backup (see `docs/development-notes.md`) |
>>>>>>> origin/main
| `.github/dependabot.yml` | Weekly grouped Dependabot updates for npm, cargo, and GitHub Actions (Tauri minor/major bumps stay manual) |
| `deny.toml` | `cargo-deny` configuration targeting `aarch64-apple-darwin` and allowing the dependency tree's licences |

## Build and runtime settings that matter

### Tauri frontend handoff

`src-tauri/tauri.conf.json` tells Tauri to:

- run `npm run vite:dev` before dev launches
- use `http://localhost:1420` as the dev URL
- run `npm run vite:build` before production builds
- load the built frontend from `../build`

That means the Vite output directory and the Tauri config have to stay aligned.

### Content Security Policy

`app.security.csp` (release) and `app.security.devCsp` (debug, adds the Vite HMR websocket) allow only the app's own scripts, styles, fonts and images (plus `data:` images for the inline SVG icons in CSS) and only Tauri IPC connections (`ipc:`, `http://ipc.localhost`). Tauri hashes the inline scripts in `index.html` (the theme script in `src/app.html` and SvelteKit's bootstrap) into `script-src` at build time. `dangerousDisableAssetCspModification: ["style-src"]` stops Tauri adding style nonces, which would make browsers ignore `'unsafe-inline'` and break the inline styles that Svelte and CodeMirror set. Loading anything new (a remote font, image or API) needs a CSP change.

### SvelteKit is configured for a desktop SPA

The `sveltekit()` plugin in `vite.config.ts` uses `@sveltejs/adapter-static` with an `index.html` fallback. Combined with `src/routes/+layout.ts` setting `ssr = false`, this keeps the frontend compatible with the Tauri WebView runtime.

### SQLx runs in offline mode

`.cargo/config.toml` sets:

```toml
[env]
SQLX_OFFLINE = "true"
```

This means compile-time query checking uses offline metadata instead of requiring a live SQLite database during builds.

### Logging can be filtered through environment

The logger uses `tracing_subscriber::EnvFilter::try_from_default_env()` and falls back to `info`. Set `RUST_LOG` when you need more or less backend logging detail during development.

### Automatic backups

Folder, encryption and retention are set in Settings › Backup & Restore and stored in `app_settings`: `backup_dir` (unset = `backups/` beside the database), `backup_public_key` (unset = unencrypted) and `startup_backup_retention` (default 3, 0 = off). See `docs/data-and-backup.md` (Automatic backups).

### Semantic search dependencies

`src-tauri/Cargo.toml` adds, for semantic search:

- `ort` (pinned with `=`, default features off: `std`, `download-binaries`, `tls-rustls`, `api-22`) — ONNX Runtime bindings. **The `ort` build script downloads a prebuilt ONNX Runtime from `cdn.pyke.io` at build time**, so the first build, or any build with an empty `target/`, needs network access. The archive is checked against a SHA-256 shipped in `ort-sys` and unpacked to `~/Library/Caches/ort.pyke.io` (macOS) or `~/.cache/ort.pyke.io` (Linux); later builds reuse it, and release CI caches that directory. On the Linux dev host it is linked statically (no dylib to sign). On `aarch64-apple-darwin` (the release target) `ort` resolves its CoreML prebuilt (the session still runs on the CPU only); a local macOS build was checked by hand on 2026-11-07. That prebuilt targets macOS 13.4 (below the app's floor of 14.0, set for iCloud Sync), and its CoreML objects need `__isPlatformVersionAtLeast` from clang's runtime (`libclang_rt.osx.a`), which rustc does not link by default; `src-tauri/build.rs` links it on macOS targets (the release build failed without it once release LTO was on). The `=` pin is deliberate: `ort` 2.0 is still a release candidate, and Cargo's semver rules don't protect pre-releases, so `^2.0.0-rc.15` could pull a later rc with breaking API changes; bump it by hand
- `tokenizers` (default features off, `fancy-regex`) — the model's tokenizer, pure Rust
- `reqwest` (default features off, `rustls`) — the opt-in model download; GET only
- `sha2` — verifies the downloaded files

The workspace `Cargo.toml` sets `[profile.dev.package.tokenizers] opt-level = 3`, because the tokenizer is far too slow unoptimised for debug builds and `cargo test`. The release profile (`panic = "abort"`) is unchanged, which is why the tokenizer, inference and download paths must not panic (see `docs/architecture.md`).

The model itself is not bundled: it is downloaded at runtime from HuggingFace at a pinned commit, with SHA-256s hard-coded in `src-tauri/src/semantic/model_files.rs`. Bumping the model means updating the commit, hashes and `MODEL_ID` there, and recalibrating the similarity floor constants in `src-tauri/src/semantic/fusion.rs` (`MARGIN`, `ABSOLUTE_FLOOR`, `FIXED_FLOOR`).

### macOS code signing

`src-tauri/tauri.conf.json` sets:

```json
"macOS": {
  "signingIdentity": "-",
  "minimumSystemVersion": "14.0"
}
```

so local builds are signed ad-hoc, need no certificate and claim no entitlements. macOS 14 is the floor because `CKSyncEngine` needs it. Never add `entitlements` to `tauri.conf.json`: ad-hoc code that claims the restricted iCloud entitlements is killed by macOS (AMFI) at launch. Without them, iCloud Sync reports that it needs a signed build.

Release builds are signed with a Developer ID Application certificate and notarized. `release.yml` imports the certificate into a temporary keychain, decodes the provisioning profile (it grants the iCloud and Push Notifications entitlements), copies `src-tauri/Entitlements.plist` to `$RUNNER_TEMP` and adds `com.apple.application-identifier` and `com.apple.developer.team-identifier` from `APPLE_TEAM_ID` (the repo is public, so the team ID never lands in git), verifies the profile with `scripts/verify-macos-signing-profile.py`, and passes identity, entitlements and `embedded.provisionprofile` to `tauri build` through a `--config` override. `tauri-action` notarizes with an App Store Connect API key written to `$RUNNER_TEMP/AuthKey_<key id>.p8` (`APPLE_API_KEY_PATH`). Signing material is deleted at the end of the job, even on failure.

The verification step fails the release before anything is built or published unless the profile grants every entitlement in that plist (Apple's wildcard rules: `*` and `<prefix>*`), is a Developer ID profile for macOS (`Platform` includes `OSX`, `ProvisionsAllDevices`), has not expired, and contains the signing certificate. It prints the failing entitlement keys, never their values. Without that check, a profile missing an entitlement still signs, notarizes and passes Gatekeeper, and macOS (AMFI) then kills the app at launch: `v1.11.0` shipped without Push Notifications in its profile and could not be opened. Its tests run on macOS in `mac-gates.yml` (`/usr/bin/python3 -m unittest scripts/test_verify_signing_profile.py -v`, stdlib only).

Why Developer ID: CloudKit needs the entitlements, and macOS keys privacy permissions (notifications) to the code-signing requirement, which stays the same across builds signed by the same team. The first Developer ID release changes the requirement once (from the earlier self-signed builds), so macOS asks for notification permission again after that update. Notarized, the first `.dmg` install needs no quarantine workaround.

GitHub Actions secrets (never commit them; the release fails with an `::error::` naming each missing one, so a tag pushed early publishes nothing):

| Secret | What |
| --- | --- |
| `MACOS_CERTIFICATE` | Developer ID Application certificate with its private key, `.p12`, base64 |
| `MACOS_CERTIFICATE_PASSWORD` | The `.p12` password |
| `MACOS_PROVISIONING_PROFILE` | Developer ID provisioning profile for `io.github.narvallabs.badger` with iCloud (CloudKit, container `iCloud.io.github.narvallabs.badger`) and Push Notifications (`com.apple.developer.aps-environment`), base64. `release.yml` checks it against `src-tauri/Entitlements.plist` and the certificate before building |
| `APPLE_TEAM_ID` | The 10-character team ID (the same name the Xcode Cloud workflow uses) |
| `APPLE_API_ISSUER` | App Store Connect API issuer ID |
| `APPLE_API_KEY` | App Store Connect API key ID |
| `APPLE_API_KEY_PRIVATE_KEY` | Contents of that key's `.p8` file |

One-time setup (maintainer): in the Apple Developer portal, enable both iCloud (CloudKit, container `iCloud.io.github.narvallabs.badger`) and Push Notifications on the `io.github.narvallabs.badger` App ID (CloudKit sync needs `com.apple.developer.aps-environment`), create a Developer ID Application certificate and a Developer ID provisioning profile for the App ID, and an App Store Connect API key with Developer access; then add the secrets above. After changing the App ID's capabilities, regenerate and download the profile and update `MACOS_PROVISIONING_PROFILE`: an existing profile keeps the old capabilities. Deploy the CloudKit schema (`docs/ios-setup.md`) to Production before the first signed release.

### Updater and release signing

The floating palette is a macOS panel through `tauri-nspanel` (macOS-only dependency; Rust-only, no capability entry). The global shortcut uses `tauri-plugin-global-shortcut` and the menu-bar item the `tray-icon` feature of `tauri` (both Rust-only: no JS package, no capability entry).

In-app updates use `tauri-plugin-updater` (Rust-only: no JS package, no capability entry). `tauri.conf.json` sets `bundle.createUpdaterArtifacts: true` and `plugins.updater` with the public key and one endpoint, `https://github.com/waldemarsson/badger/releases/latest/download/latest.json`, so the repo must stay public. The update signing key is separate from Apple code signing:

- The private key and its password live with the maintainer (generated with `npm run tauri signer generate -- -w ~/.tauri/badger.key`, backed up in a password manager) and in the GitHub Actions secrets `TAURI_SIGNING_PRIVATE_KEY` and `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`. Never commit them. Losing either strands every install: they only accept updates signed by this key.
- The public key (`badger.key.pub`, minisign) is `plugins.updater.pubkey`. Rotating it needs one release signed with the old key that ships the new public key.

`release.yml` calls the reusable `linux-gates.yml` and `mac-gates.yml` workflows, the same gates `linux.yml` and `mac.yml` run on PRs and pushes to `main`, and `release-macos` needs both to succeed. The Linux gates include a check that `pubkey` is not the `REPLACE_…` placeholder. With the secrets set, `tauri-action` also uploads `Badger.app.tar.gz`, its `.sig` and `latest.json`; `latest.json` takes its version from `tauri.conf.json`, not from the tag, so suffixed tags (`v1.3.0-1`) still work. `/releases/latest` skips drafts and pre-releases. Third-party actions are pinned to commit SHAs (version in a trailing comment).

Updates are fetched and verified in Rust, so they never get `com.apple.quarantine`; only the first manual `.dmg` install needs it removed. See `docs/architecture.md` (Updater) for the install and restart path.
