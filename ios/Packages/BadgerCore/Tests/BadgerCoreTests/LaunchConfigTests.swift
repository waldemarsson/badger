import Foundation
import Testing

@testable import BadgerCore

struct LaunchConfigTests {
    private let executable = "/path/to/Badger"

    @Test func noArgumentsMeansDefaults() {
        let config = LaunchConfig.parse([executable])
        #expect(config == LaunchConfig())
    }

    @Test func uiTestFlag() {
        #expect(LaunchConfig.parse([executable, "-badger-ui-test"]).isUITest)
    }

    @Test func disableSyncFlag() {
        #expect(LaunchConfig.parse([executable, "-badger-disable-sync"]).disableSync)
    }

    @Test func syncStateTakesAKnownName() {
        for state in LaunchConfig.SyncState.allCases {
            #expect(LaunchConfig.parse([executable, "-badger-sync-state", state.rawValue]).syncState == state)
        }
        let unknown = LaunchConfig.parse([executable, "-badger-sync-state", "broken", "-badger-ui-test"])
        #expect(unknown.syncState == nil && unknown.isUITest)
        #expect(unknown.problems.count == 1)
        #expect(LaunchConfig.parse([executable, "-badger-sync-state"]).problems.count == 1)
    }

    @Test func resetStoreFlag() {
        #expect(LaunchConfig.parse([executable, "-badger-reset-store"]).resetStore)
    }

    @Test func nowWithValidISO8601() {
        let config = LaunchConfig.parse([executable, "-badger-now", "2026-12-10T09:30:00Z"])
        #expect(config.now == Date(timeIntervalSince1970: 1_796_895_000))
        #expect(config.problems.isEmpty)
    }

    @Test func nowWithOffsetISO8601() {
        let config = LaunchConfig.parse([executable, "-badger-now", "2026-12-10T22:30:00+13:00"])
        #expect(config.now == Date(timeIntervalSince1970: 1_796_895_000))
    }

    @Test(arguments: ["tomorrow", "2026-13-45T99:00:00Z", ""])
    func nowWithGarbageValueIsIgnored(value: String) {
        let config = LaunchConfig.parse([executable, "-badger-now", value, "-badger-ui-test"])
        #expect(config.now == nil)
        #expect(config.problems.count == 1)
        #expect(config.isUITest)
    }

    @Test func nowWithMissingValueAtEndIsIgnored() {
        let config = LaunchConfig.parse([executable, "-badger-ui-test", "-badger-now"])
        #expect(config.now == nil)
        #expect(config.problems.count == 1)
        #expect(config.isUITest)
    }

    @Test func nowFollowedByAnotherFlagDoesNotSwallowIt() {
        let config = LaunchConfig.parse([executable, "-badger-now", "-badger-reset-store"])
        #expect(config.now == nil)
        #expect(config.problems.count == 1)
        #expect(config.resetStore)
    }

    @Test func allFlagsCombined() {
        let config = LaunchConfig.parse([
            executable, "-badger-ui-test", "-badger-disable-sync", "-badger-reset-store",
            "-badger-now", "2026-12-10T09:30:00Z",
        ])
        #expect(config.isUITest)
        #expect(config.disableSync)
        #expect(config.resetStore)
        #expect(config.now == Date(timeIntervalSince1970: 1_796_895_000))
        #expect(config.problems.isEmpty)
    }

    @Test(arguments: [("light", LaunchConfig.Appearance.light), ("dark", .dark)])
    func appearanceOverride(value: String, expected: LaunchConfig.Appearance) {
        let config = LaunchConfig.parse([executable, "-badger-appearance", value])
        #expect(config.appearance == expected)
        #expect(config.problems.isEmpty)
    }

    @Test func appearanceWithGarbageOrMissingValueIsIgnored() {
        let garbage = LaunchConfig.parse([executable, "-badger-appearance", "Dark"])
        #expect(garbage.appearance == nil)
        #expect(garbage.problems.count == 1)

        let missing = LaunchConfig.parse([executable, "-badger-appearance", "-badger-ui-test"])
        #expect(missing.appearance == nil)
        #expect(missing.problems.count == 1)
        #expect(missing.isUITest)
    }

    @Test func unknownFlagsAreIgnored() {
        let config = LaunchConfig.parse([
            executable, "-badger-unknown", "-AppleLanguages", "(en)", "-NSDoubleLocalizedStrings", "YES",
        ])
        #expect(config == LaunchConfig())
    }

    @Test(arguments: [
        ("-badger-seed-sample", LaunchConfig.Seed.sample), ("-badger-seed-empty", .empty),
        ("-badger-seed-store-error", .storeError),
    ])
    func seedFlag(flag: String, expected: LaunchConfig.Seed) {
        let config = LaunchConfig.parse([executable, "-badger-ui-test", flag])
        #expect(config.seed == expected)
        #expect(config.isUITest)
        #expect(config.problems.isEmpty)
    }

    @Test func unknownSeedIsIgnoredWithAProblem() {
        let config = LaunchConfig.parse([executable, "-badger-seed-everything"])
        #expect(config.seed == nil)
        #expect(config.problems == ["-badger-seed-everything is not a known seed; ignored"])
    }

    @Test func lastSeedWins() {
        let config = LaunchConfig.parse([executable, "-badger-seed-sample", "-badger-seed-empty"])
        #expect(config.seed == .empty)
    }

    @Test func openTaskFlag() {
        let config = LaunchConfig.parse([executable, "-badger-open-task", "Review pull request"])
        #expect(config.openTaskTitle == "Review pull request")
        #expect(config.problems.isEmpty)
    }

    @Test func openTaskMissingOrBlankValueIsIgnored() {
        let missing = LaunchConfig.parse([executable, "-badger-open-task", "-badger-ui-test"])
        #expect(missing.openTaskTitle == nil)
        #expect(missing.problems.count == 1)
        #expect(missing.isUITest)

        let blank = LaunchConfig.parse([executable, "-badger-open-task", "   "])
        #expect(blank.openTaskTitle == nil)
        #expect(blank.problems.count == 1)
    }

    @Test func openDailyFlag() {
        let config = LaunchConfig.parse([executable, "-badger-open-daily", "handoverReminder"])
        #expect(config.openDaily == .handoverReminder)
        #expect(config.problems.isEmpty)

        let unknown = LaunchConfig.parse([executable, "-badger-open-daily", "weekly"])
        #expect(unknown.openDaily == nil)
        #expect(unknown.problems.count == 1)
    }

    @Test func runsInAucklandTimeZone() {
        // CI and the docs run `TZ=Pacific/Auckland swift test`, so date code is never tested only in UTC.
        #expect(TimeZone.current.identifier == "Pacific/Auckland")
    }
}
