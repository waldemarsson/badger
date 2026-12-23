# iOS (Swift / SwiftUI)

The iPhone app lives under `ios/`; layout, test tiers, and owner setup are in `docs/ios-setup.md`.

## Gates — in fail-fast order (CI runs the same in `ios.yml`)

```bash
xcrun swift-format lint --strict -r ios/ shared/
(cd ios/Packages/BadgerCore && TZ=Pacific/Auckland swift test)
ios/scripts/test-ci-post-clone.sh
xcodebuild test -project ios/Badger.xcodeproj -scheme Badger -testPlan BadgerCI \
  -destination "platform=iOS Simulator,id=<UDID>" -parallel-testing-enabled NO
```

## Testing pyramid

Put each test in the lowest tier that can catch the bug:

1. **`BadgerCore` (`swift test`, no simulator):** all logic, parsing and view models. Keep the app target a thin shell so this tier stays the biggest.
2. **`BadgerTests` (`BadgerUnit` plan):** only what needs the built app bundle, such as `BundleMetadataTests`.
3. **`BadgerUITests` smoke (`BadgerCI` plan, every PR):** journeys across screens, not one test per view or per copy variant. Every test is a cold launch (~5–20 s on CI): add one only when no lower tier can catch the bug, and extend an existing journey before adding a class. Never assert absence with `waitForExistence(timeout:)` (it burns the whole timeout); check `exists` after the screen is known to be loaded.
4. **Screenshots (`BadgerScreenshots` plan, on demand):** subclass `ScreenshotUITestCase`; it skips itself unless the plan sets `BADGER_SCREENSHOT_RUN=1`, and `BadgerCI` also lists screenshot classes in `skippedTests`. Never put PR-evidence screenshots in smoke tests.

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
