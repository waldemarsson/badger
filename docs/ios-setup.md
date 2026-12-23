# iOS setup

Badger for iPhone is a native SwiftUI app under `ios/`. It is a separate app from the macOS Tauri app; the two share data through CloudKit (the Mac side is iCloud Sync, see `docs/architecture.md`; the iPhone side arrives with SWF-37). This page covers the layout, the test tiers and the one-time owner setup. Rules and gotchas for changing the code are in [`AGENTS.md`](../AGENTS.md) (iOS).

## Layout

```text
ios/
  Badger.xcodeproj/          committed project; folders are synchronized, so new files need no project edit
  Badger/                    app target: thin SwiftUI shell, Info.plist, entitlements, privacy manifest, icon
  BadgerTests/               hosted unit tests: bundle metadata that App Store Connect checks
  BadgerUITests/             XCUITests: smoke (PR CI), journeys per screen (main) and opt-in screenshots
  TestPlans/                 BadgerUnit, BadgerCI, BadgerFull, BadgerScreenshots
  Packages/BadgerCore/       logic and view models; tested with `swift test`, no simulator
  ci_scripts/                Xcode Cloud hooks
  scripts/                   CI helpers
shared/BadgerCloudKit/       CloudKit records, codec and sync transport shared with the Mac app; `swift test`, no simulator
```

Requires Xcode 27 with an iOS 27 simulator runtime. The deployment target is iOS 27.0.

## Test tiers

Run from the repo root. Put a test in the lowest tier that can catch the bug.

| Tier | Command | Simulator |
| --- | --- | --- |
| Format | `xcrun swift-format lint --strict -r ios/ shared/` | no |
| 1. Logic and view models | `cd ios/Packages/BadgerCore && TZ=Pacific/Auckland swift test` | no |
| 1. CloudKit records and sync transport | `cd shared/BadgerCloudKit && TZ=Pacific/Auckland swift test` | no |
| 2. Unit (bundle metadata) | `xcodebuild test -project ios/Badger.xcodeproj -scheme Badger -testPlan BadgerUnit -destination "platform=iOS Simulator,id=<UDID>"` | yes |
| 3. PR CI: unit + UI smoke | same, with `-testPlan BadgerCI -parallel-testing-enabled NO` | yes |
| 4. Full: unit + all UI journeys (CI on `main`) | same, with `-testPlan BadgerFull -parallel-testing-enabled NO`; add `-only-testing:BadgerUITests/<class>` for one screen | yes |
| 5. Screenshots (on demand) | same, with `-testPlan BadgerScreenshots`, then `xcrun xcresulttool export attachments --path <bundle>.xcresult --output-path <dir>` | yes |

Create your own simulator rather than using whichever one is booted: `xcrun simctl create badger-test "iPhone 17"` prints the UDID; `xcrun simctl delete <UDID>` when done. `swift-format` reads the repo-root `.swift-format`; `xcrun swift-format format -i -r ios/` fixes most findings.

### Why tests go into `BadgerCore` first

Every XCUITest is a cold app launch on a simulator: seconds each, and slow and flaky on CI runners. Logic in `BadgerCore` is tested by `swift test` in about two seconds with no simulator. So the app target stays a thin shell, view models and parsing live in the package, and UI tests only prove journeys that cross screens.

### What CI runs

`.github/workflows/ios.yml` has two tiers. Both run lint, the package tests and the unit tests first.

- **A PR** runs `BadgerCI`: a UI smoke of at most 3 tests and 4 launches. The app launches, every tab opens, one item is added, edited and survives a relaunch, and the store-error recovery screen appears.
- **A push to `main`** runs `BadgerFull`: every UI journey. Start it by hand with `gh workflow run ios.yml --ref <branch>`. A newer push doesn't cancel it, and a red run is a failed GitHub run; nothing else reports it.

Because a PR doesn't run the journeys, run the ones your change can affect locally first; [`ios/AGENTS.md`](../ios/AGENTS.md) lists which journeys belong to which screens, and where a new test goes. A change to Markdown under `ios/` alone starts no iOS job.

A UI test that failed, or never finished because the test runner restarted, runs once more (`ios/scripts/ci-test.sh`). The job summary names it, and the results are uploaded even when the job ends green. Screenshots for PR evidence come from `BadgerScreenshots`, which CI never runs.

## One-time owner setup

### Local signing

`DEVELOPMENT_TEAM` is `""` in git because the repository is public. To run on a device, set your team in Xcode's Signing & Capabilities tab and don't commit the change, or keep it in an ignored `ios/Local.xcconfig`. Simulator builds need no team.

### Xcode Cloud

1. Create the app in App Store Connect with bundle ID `io.github.narvallabs.badger.ios`, and an Xcode Cloud workflow for the `Badger` scheme.
2. Add a secret environment variable `APPLE_TEAM_ID` (your 10-character team ID) to the workflow.
3. `ios/ci_scripts/ci_post_clone.sh` runs after Xcode Cloud clones the repo and writes the team into every build configuration of its copy of `project.pbxproj`. It never prints the ID and fails the build if the variable is missing or malformed.

Dry-run it before relying on it: `ios/scripts/test-ci-post-clone.sh` runs it against temporary copies (CI runs this too). To try it by hand, point it at a copy, never at your checkout:

```bash
cp -R . /tmp/badger-copy
CI_PRIMARY_REPOSITORY_PATH=/tmp/badger-copy APPLE_TEAM_ID=ABCDE12345 ios/ci_scripts/ci_post_clone.sh
```

### CloudKit schema

The app uses the container `iCloud.io.github.narvallabs.badger` (`ios/Badger/Badger.entitlements`). Create it in the Apple Developer portal. The schema is `shared/BadgerCloudKit/cloudkit-schema.ckdb` (`SchemaDriftTests` fail when it and the code disagree). Import it into the development environment, after saving a management token with `xcrun cktool save-token`:

```bash
xcrun cktool import-schema --team-id <team ID> --container-id iCloud.io.github.narvallabs.badger \
  --environment development --validate --file shared/BadgerCloudKit/cloudkit-schema.ckdb
```

Then deploy it to production in CloudKit Console (Deploy Schema Changes) before the first signed Mac release or TestFlight build. Debug builds of the Mac app use the zone `BadgerZoneDev`, release builds `BadgerZone`.
