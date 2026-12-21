# Roadmap

Planned work in seven waves, in priority order. Wave 1 items link to their issues; later waves have no issues yet and are filed when a wave starts.

## Owner decisions

- No Timesheet, Reports, Playground, Scratchpad or Travel on iOS.
- No iPad, no live timer.
- Tauri stays for the Mac.
- Image attachments are far down the line.

Lane: **Chores** = small, low-risk direct PR. **Plan** = needs a short spec first.

## Wave 1: Foundation, cleanup, CI safety net

1. **Remove leftover iOS Scratchpad code** · iOS · Chores · SWF-119: `Scratchpad.swift`, `ScratchpadViewModel`, `AppStore.scratchpad` (incl. `flushEdits()`), `SampleData` seeding.
2. **Refresh docs** · Docs · Chores · SWF-120, SWF-122: split in two. SWF-122 updates `docs/roadmap.md` to this list. SWF-120 removes the More tab, Scratchpad and Timesheet/Reports/Travel rows from `docs/ios-design/DESIGN-CONTRACT.md` and fixes the "placeholder shell" and "no menu bar" lines in `docs/architecture.md`.
3. **Mac checks on PRs + dependency monitoring** · CI · Chores · SWF-121: run the Mac gates on PRs touching `src/` or `src-tauri/`. Add weekly grouped Dependabot (npm, cargo, Actions) and `cargo deny` / `npm audit --omit=dev`.

## Wave 2: Sync safety + quick wins

4. **Note conflict copies** · Both · Plan: sync keeps whichever copy of a record was saved last, so editing the same note on two devices before they sync silently loses one body. Keep the losing body as a "conflicted copy" note instead. The change goes in `BadgerCloudKit`, plus the merge logic on the Mac and iOS sides.
5. **Visible sync status** · Both · Plan: last synced time, pending changes, and an offline or error hint outside Settings.
6. **macOS: close-to-menu-bar + monochrome template icon** · macOS · Plan: the menu-bar item already exists (`src-tauri/src/tray.rs`); this covers only closing the window to hide it, so reminders and the global ⌘K stay alive, and a monochrome template icon for the tray. ⌘Q still flushes and quits.
7. **iOS: leading complete-swipe + haptics** · iOS · Chores: on Tasks and Today; haptics on complete and reschedule.
8. **iOS: push-driven background sync, relax the 30 s polling** · iOS · Plan: handle silent pushes from the existing `CKDatabaseSubscription`, and loosen the polling loop in `RootView.swift`. Prerequisite for widgets.

## Wave 3: Quick capture (top iOS priority)

9. **iOS: App Group shared store + App Intents** · iOS · Plan: move the GRDB store into an App Group container (with a safe migration for existing installs). Add "Add task" (with `TimePhrases` NLP), "Complete task" and "New note" intents for Shortcuts, Siri, Control Center and the Action button. This also silences the `appintentsmetadataprocessor` build warnings.
10. **iOS: Home Screen + Lock Screen widgets** · iOS · Plan: an interactive Needs attention widget (tap to complete through the intents from #9), a Lock Screen overdue count and a quick-add launcher. Uses `Theme.swift` tokens.
11. **iOS: Share extension** · iOS · Plan: a link or selected text from Safari, Mail or Slack becomes a new task or note. Reuses the App Group from #9.

## Wave 4: iOS notes polish (second iOS priority)

12. **iOS: evaluate ```` ```calc ```` blocks in the reader** · iOS · Plan: port the evaluator to `BadgerCore`, checked against the shared fixtures.
13. **iOS: editor toolbar + `#tag` / `[[wikilink]]` autocomplete** · iOS · Plan
14. **iOS: create or link a task from a note** · iOS · Chores
15. **iOS: morning digest + end-of-day handover reminder** · iOS · Plan: opt-in local notifications, left out of SWF-107 on purpose.

## Wave 5: macOS QoL

16. **Export notes to a plain `.md` folder** · macOS · Plan: Obsidian-compatible, keeping folders and frontmatter.
17. **Keyboard-first task triage on `/tasks`** · macOS · Plan: `j`/`k` navigation, a reschedule popover, complete and edit shortcuts.
18. **JSONC in JSON notes and fenced blocks** · macOS · Plan: comments (and trailing commas) in JSON notes; today they show as lint errors and Format refuses them. Needs a new dependency, so it needs the owner's OK. Findings from a spike on the current dependencies:
    - `@lezer/json` has no comment syntax: `//`, `/* */` and trailing commas parse as error nodes, so lint, Format and Minify (which refuse error nodes) reject them.
    - `@codemirror/language-data` has no `jsonc` entry and maps `json5` to plain JSON, so neither gives comment support.
    - `@codemirror/legacy-modes` (a transitive dependency) has a `json` stream mode that tokenizes `//` and `/* */` comments correctly. Highlighting is therefore possible through `StreamLanguage` (a new direct dependency), but a stream mode gives no syntax tree, so there would be no tree-based lint, folding or Format.
    - Lossless JSONC formatting needs a JSONC parser (a new dependency, for example `jsonc-parser`), because custom parsers are ruled out. ```` ```jsonc ```` and ```` ```json5 ```` blocks in markdown notes are not formatted either, for the same reason.

## Wave 6: Maintenance and future-proofing

19. **Shared test fixtures for `TimePhrases`, `Recurrence` and `calc`** · Both · Chores
20. **Unload the semantic search model when idle + SQLite query audit** · macOS · Plan
21. **Trash for notes and tasks** · Both · Plan: deletes are permanent today; there is no trash or history table. A synced soft-delete with restore, emptied after N days.
22. **Split the largest files + prune retired migrations** · macOS · Chores: `notes.rs`, `backup.rs`, `db.rs`, `notes/+page.svelte`, `settings/+page.svelte`.
23. **Major dependency upgrades** · macOS · Chores: Tailwind 4 + `tailwind-merge` 3, TypeScript 7, `ort` 2.0 once stable. One PR each.

## Wave 7: Later

24. **Markdown image attachments** · Both · Plan: local storage, paste or drop in the editor, `CKAsset` sync, backups, iOS reader cards.

## Dependencies

When a wave's issues are filed, the **hard** dependencies become `--blocked-by` relations. **Soft** ones are ordering preferences only.

- **Hard:** #8 push-driven sync → #10 widgets. Widgets need sync to refresh them in the background.
- **Hard:** #9 App Group store + App Intents → #10 widgets (a widget tap runs an intent) and → #11 Share extension (writes into the App Group store).
- **Hard:** #19 shared fixtures → #12 iOS `calc` blocks, unless #12 ships the `calc` fixtures itself.
- **Hard:** #3 Mac PR checks (SWF-121) → #23 major dependency upgrades. The upgrades need the checks on PRs to be safe.
- **Soft:** #10 → #11. Both add an Xcode target, so serialize them to avoid `project.pbxproj` conflicts.
- **Soft:** #4 conflict copies → #5 sync status, so the status can show conflicts. Also #4 → #21 trash, since both change merge and delete logic in `BadgerCloudKit`.
- **Soft:** #4 and #21 → #24 images. `CKAsset` sync should build on the settled conflict and delete rules. #24 must also update #16's `.md` export to include images.
- **Soft:** #22 file split touches `notes.rs`, `db.rs` and `notes/+page.svelte`. Run it when no Mac feature PR (#4, #16, #18, #20) is open.
- **Soft:** #3 (SWF-121) before any Wave 2 Mac or sync work, so those PRs run the checks.

## Dropped

Not planned; don't propose these again.

- CSV export on reports
- Read-only sync of customers, projects and issues
- Live timer
- iPad layout

## Done

- Menu bar and global shortcut — a menu-bar item whose menu shows today's logged hours and the tasks needing attention (click opens one) and New Task…, Log Time…, Open Badger and Quit Badger; plus an optional system-wide shortcut (Settings › Preferences) that opens a floating ⌘K over the current app without bringing up the main window; `tauri-plugin-global-shortcut` and (macOS-only) `tauri-nspanel` are new dependencies and `tauri` gained the `tray-icon` and `macos-private-api` features. Not verified on macOS yet (built and unit-tested on Linux only); the tray uses the colour app icon, as there is no monochrome template icon yet; see `docs/architecture.md`, Menu bar and global shortcut
- Note frontmatter — Obsidian-style YAML frontmatter at the top of a markdown note is recognised everywhere (muted source in the editor, a muted block in the read view, dropped from Copy as HTML, the list excerpt and embeddings); `tags:` values are real tags (indexed, renamed with customers and projects) and `aliases:` values resolve wikilinks and backlinks; no new dependencies; see `docs/architecture.md`, Frontmatter
- Note formulas — a ```` ```calc ```` block in a markdown note evaluates `name = expr` lines, `sum` and percentages, with results shown beside each line in the editor and as rows in the read view; results are display-only (never saved into the note), no units or currency conversion, no new dependencies; see `docs/architecture.md`, Calculations
- Tasks — todos and reminders merged into one Tasks feature shaped like an Apple reminder: open or done, an optional due date and time, an optional repeat (daily, weekdays, weekly, monthly), 0–10 reminders per task (relative to the due: at due time, 15 min, 1 h, 1 day, 1 week before; or a custom time), optional links to one issue and one note. `/tasks` replaces the kanban board and the Reminders page: tasks grouped Overdue / Today / Tomorrow / This week / Later / No date with a session-only scope filter (All / Today / Tomorrow / This week) and a folded Completed group, quick-add with a live parse preview, a details side panel shown only while a task is selected, hover row actions (Schedule, Details, More), a completion animation and a 5-second Undo; Today has one Tasks card; ⌘K "New task" (aliases New todo, `remind …`, `påminn …`); notes link `#task/<id>` chips (`task` is a reserved customer slug, `todo` no longer is). Reminder scheduler, native notifications, toasts (Done, Snooze, dismiss) and the dock badge (overdue tasks, or a sent reminder) carry over on `tasks`/`task_reminders`. Completing a repeating task advances its due; an uncompleted occurrence stays overdue (no auto-advance). Apple Reminders sync now uses one list, "Badger" ("Badger Dev" in debug builds), with one absolute alarm per reminder. Fresh start on upgrade: `todos`, `reminders` and the old pairings are dropped once (guarded by an `app_settings` marker), the old phone lists are left alone with a dismissible note in Settings, and backups from before tasks restore everything else while keeping the current tasks. Not verified: whether the iPhone shows several API-set alarms on one item, and the EventKit side on a device
- iCloud Sync — opt-in sync (Settings › Preferences) of tasks, reminders, notes, folders, handovers and the theme and hours target with Badger for iPhone through CloudKit's private database, last write wins per record; replaced the EventKit Apple Reminders sync, which was removed. Release builds are Developer ID signed and notarized for it (see `docs/architecture.md`, iCloud Sync)
- Updater — in-app updates through `tauri-plugin-updater` from GitHub Releases (`latest.json`, signed with the update key; see `docs/configuration.md`, Updater and release signing): a quiet check on launch shows a toast and a dot on the Settings gear, and Settings has "Check for updates" → "Install and restart", which flushes unsaved notes before restarting. Verified end to end: an update installs and relaunches without needing `xattr` again. After an update the Dock showed a second Badger tile beside a pinned one, because Tauri relaunches with `open -n` while the old process is still alive; `install_update` now exits and a detached helper runs a plain `open` on the bundle once the old process is gone (see `commands/updater.rs`). The fix is not yet verified on a Mac; if a second tile persists, the remaining suspect is the pinned tile following the old bundle, which the updater moves away with a rename swap
- Release pipeline hardening — `release.yml` runs the gates in a job the release job `needs:`, third-party actions are pinned to commit SHAs, and the workflow defaults to `permissions: contents: read` with `contents: write` only on the release job; green on every tag since v1.2.0
- JS playground — a `/playground` page (nav tab beside Notes, ⌘K "Go to Playground" and "New script") to write, save and run JavaScript, for munging JSON notes; scripts are saved documents in their own `scripts` table (not notes: no search, links or semantic index; titles are not unique), listed with a title filter and ⌘N, autosaved and flushed on quit, and included in backup/restore (older backups restore with none); Run (⌘↵) executes the editor's current text, including unsaved edits, in a sandboxed QuickJS engine (`rquickjs`, a direct dependency) that has no DOM, network, timers, modules or Tauri access; `note("Title")` is the only host input (JSON note → parsed value, markdown note → string, unknown → error; case-insensitive) and `note("` autocompletes titles; output (`console.*` with levels plus the last expression value, REPL-style) shows when the run ends, never streams and is kept in memory per script, not persisted; each run is limited to 10 s, 256 MB and a 1 MB stack, and output to 1 MB or 10,000 lines; Stop button or Esc cancels; one run at a time app-wide; JavaScript only, no TypeScript
- JSON notes — a note or the scratchpad can be switched between markdown and JSON (header toggle, or "Switch to JSON" / "Switch to Markdown" in the note context menu; the body is never rewritten, new notes start as markdown); JSON mode is a code editor with highlighting, folding, bracket matching and closing, and a lint gutter showing the first parse error, without live preview, `#`/`[[` completion or the slash menu, and ⌘E and Copy as HTML are hidden; Format and Minify are lossless (a printer over the Lezer JSON syntax tree that copies number, string and key text verbatim, so big integers, `1.0`, escapes and duplicate keys survive; 2-space indent; invalid JSON is refused with "Invalid JSON: line L, col C"); bodies are capped at 5 MB (markdown is not); JSON notes are title-only in search, have no tags or links and are never embedded, show no excerpt, and carry a "JSON" badge in the tree, search list and ⌘K; in markdown editors (notes, scratchpad, handovers) a ```` ```json ```` block gets Format and Minify chips on its fence line while the cursor is inside it, and ⇧⌥F formats the block; stored in a `Kind` column on `notes` and `scratchpad`, with a `kind` field in backups (older backups restore as markdown); `@codemirror/lang-json` and `@codemirror/lint` are direct dependencies
- Encrypted backups — one automatic backup folder, `backups/` beside the database by default or any writable folder (iCloud Drive, Dropbox) picked in Settings; flat `badger-YYYY-MM-DD.json.gz` files, only files matching that name are listed, trimmed or deleted, and old dated-folder backups are left alone; optional `age` encryption (`.json.gz.age`, decrypts with `age -d … | gunzip`) with a generated key pair whose secret is shown once and must be pasted back before encryption turns on, or your own `age1…` key; restore asks for the secret key for encrypted files; Back up now, last success and last error in Settings, no fallback to another folder or to plaintext when a backup fails; "Delete unencrypted" after turning encryption on; `age` is a direct dependency
- Notes performance — measured on a mocked 5,000-line note (built SPA in headless Chromium, keystroke → editor update settled, p50/p95 over 120 samples, 108 for opening): typing 15.9/26.6 ms → 6.6/11.5 ms and opening a note 27.7/38.3 ms → 19.6/25.9 ms; arrow-key moves were already within the 16 ms budget (5.3/11.5 ms) and stay there. The live-preview link decorations now scan only the visible lines for tags and wikilinks (`extractRefs` takes ranges) instead of the whole note on every keystroke, and the reference-definition walk is skipped for notes without `]:`. The old premise was stale: `list_notes` already returns excerpts, not bodies, and takes ~23 ms for 2,000 notes; `update_note_body` on a 5,000-line note takes ~14 ms (optimized build, `#[ignore]`d `perf_*` tests in `commands/notes.rs`), so the backend is unchanged. Deferring `doc.toString()` (~0.1 ms per keystroke) and range-limiting the `blocks.ts` walk (~1.3 ms) were not needed
- Gzipped backups — automatic backups are written as `backups/YYYY-MM-DD/backup.json.gz` (atomic) and manual export defaults to `badger-backup-<date>.json.gz`; the content is still the same JSON (`gunzip -c` reads it), so it stays readable and compatible through `#[serde(default)]`. Restore detects gzip from the leading bytes (`1f 8b`) and otherwise reads plain JSON, so old `.json` backups still restore; listing and trim accept either name. Measured ~3–6× smaller on synthetic data (notes-heavy ≈3×, record-heavy ≈6×); `flate2` is a direct dependency
- Handover notes — a short end-of-day markdown note to your future self: write it in a "Today's handover" card on Today (the notes live-preview editor, autosaved and flushed on quit; emptying it deletes it) or with the ⌘K "Write handover" action; the next working day (Mon–Fri, no holidays; Friday to Sunday show on Monday) the newest earlier handover appears as a read-only card on Today, just above the editor, whose task checkboxes still tick and persist, with Dismiss, ←/→ to browse every past handover (dismissed included) and "Save as note" (a root note `Handover YYYY-MM-DD`, indexed; the handover stays); task checkboxes in every editor are now keyboard-focusable (Space/Enter); kept out of notes search, links and the semantic index; stored in a `handovers` table (one row per local date) included in backup/restore (older backups restore with none)
- Scratchpad — one persistent pad for throwaway text in a left slide-over drawer on every page, opened with ⌘J, the ⌘K "Scratchpad" action or the icon beside Settings; the notes live-preview editor with autosave (flushed on close and quit); "Save as note" asks for a title and turns the whole pad into an indexed root note, plus Copy as HTML, a ⌘E read view and Clear; kept out of notes search, links and the semantic index; stored in a single-row `scratchpad` table included in backup/restore (older backups restore with an empty pad); the Settings shortcut recorder rejects ⌘J
- Badger — the app is now called Badger (bundle id `io.github.narvallabs.badger`, data in `~/.badger/`, dev data in `.badger-dev/`) with a badger app icon generated from `src-tauri/icons/icon-source.png`
- Reminders (merged into Tasks, see above) — Slack-style one-off or recurring pings (daily, weekdays, weekly on chosen days, monthly) at an exact local time, created by typing `remind call Anna in 20 min` (English or Swedish) in ⌘K with a live preview, from the `/reminders` page, from a todo, or from a note's context menu; due ones become native macOS notifications (batched when several fire at once, skipped while the window is focused) and actionable in-app toasts with Done and Snooze, with the fired count on the dock badge; managed on `/reminders` (Overdue / Today / Tomorrow / Later / Done) and a Today card; stored in `reminders` and included in backup/restore. Fires only while the app runs; the missed ones fire as a catch-up on launch
- Notes semantic search — opt-in in Settings › Preferences (downloads a ~350 MB multilingual Granite embedding model on click, then indexes your notes in the background); the notes list and ⌘K merge meaning-based hits into the keyword results (Reciprocal Rank Fusion), marked "related" when the note has no keyword match, so a Swedish query finds English notes and vice versa; search stays keyword-only until the model is ready; the index is derived, not in backups, and rebuilt after restore
- Notes folders — the notes list is a folder tree (notes first, pinned first, then folders; order within each group is manual, set by dragging between rows or ⌥↑/⌥↓); create, rename (pencil or F2) and delete folders inline, deleting moves the contents to the parent; move notes and folders by pointer drag and drop (collapsed folders auto-expand under the pointer, Esc cancels) or with a keyboard "Move to…" picker; right-click (Ctrl+click, Shift+F10) a row for a context menu with its actions; ⌘N, `+` and followed unresolved wikilinks create in the current folder; search hits show their folder path; arrow-key navigation (↑/↓, ←/→, Enter/Space, F2), and expanded folders are remembered
- Notes linking — Obsidian-style `#tags` and `[[wikilinks]]` (`[[Title]]`, `[[Title|alias]]`) with `#` and `[[` autocomplete; `#acme`, `#acme/website`, `#issue/<id>` and `#task/<id>` (originally `#todo/<id>`) link to customers, projects, issues and tasks, the last two shown as chips with the live title (task chips coloured by status); ⌘-click in the editor or a plain click in the read view follows a link, a tag filters the note list, and following an unresolved wikilink creates the note; `#term` in the note search or ⌘K filters by tag (nested: `#acme` also matches `#acme/website`); a "Linked mentions" strip lists backlinks; renaming a note, customer or project rewrites matching links and tags in all notes, and deleting leaves a plain tag or an unresolved link
- Notes search — SQLite FTS5 (`trigram`: case-insensitive substrings, so `rapport` finds `tidrapport`; å/ä/ö stay distinct) over titles and plain-text bodies; the note list ranks by relevance (title hits first) with highlighted titles and snippets, ⌘K lists the top 5 notes (from 3 typed characters), and Settings › Preferences shows the index size with a Rebuild button
- Notes read view — ⌘E toggles a read view rendered in Rust (`pulldown-cmark`; raw HTML escaped, only http/https/mailto links, images never load) with highlighted code and links that open in the browser; "Copy as HTML" puts rendered HTML and the markdown source on the clipboard
- Notes core — `/notes` page with a filtered note list and a CodeMirror 6 editor with Obsidian-style live preview (headings, emphasis, code, quotes, lists, task checkboxes, tables), autosave, pinning, ⌘N and a palette "New note" action; `notes` and nestable `folders` tables included in backup/restore; a quit/close guard flushes unsaved edits
- Today — start page at `/` with tasks needing attention (originally todos and in-progress todos), today's logged time and a Mon–Sun week strip with progress against a daily hours target (Settings › Preferences); the Timesheet moved to `/timesheet` and gained a Single Day filter
- Command palette — ⌘K (configurable in Settings) for navigation, New task (originally New todo) and a keyboard-only Log time flow (project → issue → hours/date → notes) that remembers the last project and issue
- Restore overwrites only — merge mode removed; restore always replaces all data with the backup
- SvelteKit 3 — Kit 3, Vite 8, vite-plugin-svelte 7, adapter-static 4; config moved into `vite.config.ts`, `$lib` → `#lib`, `$app/stores` → `$app/state`
- Travel — `/travel` page (date, from/to, optional km and kr; add, edit, repeat, delete) and the month's travel plus a copy-as-text export on the monthly report
- Dark mode — System/Light/Dark in Settings › Preferences, persisted in `app_settings`, no flash on startup
- Edit customers and projects — inline rename with name validation, and a grouped-card layout in Settings
