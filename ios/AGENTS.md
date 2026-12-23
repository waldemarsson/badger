# iOS (Swift / SwiftUI)

The iPhone app lives under `ios/`; layout, test tiers, and owner setup are in `docs/ios-setup.md`.

## Gates — in fail-fast order (CI runs the same in `ios.yml`)

```bash
xcrun swift-format lint --strict -r ios/ shared/
(cd ios/Packages/BadgerCore && TZ=Pacific/Auckland swift test)
ios/scripts/test-ci-post-clone.sh
ios/scripts/test-ci-post-xcodebuild.sh
xcodebuild test -project ios/Badger.xcodeproj -scheme Badger -testPlan BadgerCI \
  -destination "platform=iOS Simulator,id=<UDID>" -parallel-testing-enabled NO
```

Then the UI journeys your change can affect (table below).

## Testing pyramid

Put each test in the lowest tier that can catch the bug:

1. **`BadgerCore` (`swift test`, no simulator):** all logic, parsing and view models. Keep the app target a thin shell so this tier stays the biggest.
2. **`BadgerTests` (`BadgerUnit` plan):** only what needs the built app bundle, such as `BundleMetadataTests`.
3. **UI smoke (`SmokeUITests`, `BadgerCI` plan, every PR):** only what no lower tier can catch: the app launches, every tab opens, one item is added, edited and survives a relaunch, and the recovery screen appears. Budget: at most 3 tests and 4 launches. It is full enough: a new check goes into tier 1, or into a journey.
4. **UI journeys (`BadgerFull` plan, every push to `main` and on manual start):** the other `*UITests` classes, one per screen (table below). They cover wiring across screens, not copy, formatting or rules (those are tier 1). Extend the test of that screen before adding one: each is a cold launch. Split a test that takes over 2 min on CI (180 s is the limit), so one failure doesn't hide the rest.
5. **Screenshots (`BadgerScreenshots` plan, on demand):** subclass `ScreenshotUITestCase`; it skips itself unless the plan sets `BADGER_SCREENSHOT_RUN=1`, and `BadgerFull` also lists screenshot classes in `skippedTests`. Never put PR-evidence screenshots in the other tiers.

PR CI does not run the journeys, so run the ones your change can affect before handing off, with `-testPlan BadgerFull -only-testing:BadgerUITests/<class>`:

| Changed | Run |
| --- | --- |
| Today, handovers | `TodayUITests` |
| Tasks, task rows, task sheet, quick add | `TasksUITests`, `TodayUITests` |
| Notes, reader, editor, calc, note tasks | `NotesUITests` |
| Search, tags | `SearchUITests`, `NotesUITests/testEditView` |
| Settings, sync status | `SettingsUITests` |
| Notification taps, `RootView`, navigation | `DeepLinkUITests`, `SmokeUITests` |
| Shared components, theme, store, `UITestSupport` | all of `BadgerFull` |

`ios/scripts/ci-test.sh` runs each UI test that failed or never finished once more; the job summary names it. A test that keeps showing up there needs fixing, not a longer timeout.

### Writing UI tests

- Wait with `appears`, `waitFor` and `waitForAbsence`: they look at once, while XCTest's own waits sleep a second first. Never assert absence with `waitForExistence(timeout:)` (it burns the whole timeout); check `exists` after the screen is known to be loaded.
- Use typed queries (`app.buttons[…]`); `descendants(matching: .any)` reads every element, and is slow on the CI runner.
- Launch through `LocalUITestCase.launch`. It keeps the app's log off stderr (`OS_ACTIVITY_DT_MODE`); without that, XCTest's own logging can hang a query for up to two minutes on CI.
- Find tabs with `open(_:tab:)` or `tab(_:_:)`, by label: on some launches SwiftUI leaves the tabs' identifiers out.

## Debug launch arguments

Parsed by `LaunchConfig` in `BadgerCore`, applied by `ios/Badger/AppLaunchConfig.swift`, and compiled out of Release:

- `-badger-ui-test` (no animations)
- `-badger-now <ISO8601>` (fixed clock)
- `-badger-disable-sync`
- `-badger-reset-store`
- `-badger-appearance light|dark`
- `-badger-sync-state synced|waiting|offline|attention|first` (iCloud Sync on in a fixed state, without contacting iCloud; `waiting` shows only on the real clock, so don't pair it with `-badger-now`)
- `-badger-seed-sample|empty|store-error` (fixed data, or a store that fails to open; `AppStore.live` reads it)
- `-badger-open-task <title>`, `-badger-open-daily morningDigest|handoverReminder` (what tapping that notification opens)

`LocalUITestCase.launch()` passes the first three on every launch. A new argument gets a parser test in `BadgerCore` first.

## Rules and gotchas

- **Persistence:** never `try!` (`.swift-format` enforces `NeverUseForceTry`) and never fall back to an in-memory database when the store fails to open; show a recovery screen instead, or the user's data silently vanishes on the next write.
- `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` is set on the app target only. `BadgerCore` and future packages stay nonisolated so SQLite and CloudKit work can run off the main actor.
- **Dedicated simulator:** target a dedicated/persistent simulator (e.g. created with `xcrun simctl create`) using a literal `-destination "platform=iOS Simulator,id=<UDID>"` — never `booted` or `name=`, because other runs may share the machine. Pass `-parallel-testing-enabled NO` for UI tests; parallel clones time out launching the app.
- **`TZ=Pacific/Auckland` comes from the test plans**, not the scheme (a scheme with test plans ignores its own test environment). A new plan needs the `TZ` entry or `TimeZoneTests` fails. Env vars for the UI test runner from the command line need the `TEST_RUNNER_` prefix (`TEST_RUNNER_BADGER_SKIP_SCREENSHOTS=1`).
- **Appearance:** the iOS 27.2 simulator applies `XCUIDevice.appearance` and `simctl ui appearance` only after a reboot, so screenshot tests force a scheme with `-badger-appearance`.
- `Info.plist` and `Badger.entitlements` sit in the synchronized `Badger` folder and are listed in its membership exceptions; a new non-resource file there needs the same, or the build fails with "Multiple commands produce".
- `aps-environment` is `development` in git; Xcode rewrites it to `production` when archiving for distribution. Don't change it by hand.
- With `-badger-ui-test` (animations off) a popover presents only once per launch; it reopens normally with animations on.
- Builds print three `appintentsmetadataprocessor` "Metadata extraction skipped" warnings: Xcode noise for an app without App Intents, not a project warning.
