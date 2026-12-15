import XCTest

/// Opt-in screenshots (`-testPlan BadgerScreenshots`): every screen in Light and Dark on the sample
/// data, the empty states, the store-error recovery screen and iCloud Sync without an account.
final class VisualEvidenceUITests: ScreenshotUITestCase {
    func testScreensInLightAndDark() {
        // A launch argument, not XCUIDevice.appearance: the iOS 27.2 simulator applies a system
        // appearance change only after a reboot.
        for (offset, appearance) in ["light", "dark"].enumerated() {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            let number = { (step: Int) in String(format: "%02d", offset * 4 + step) }
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            shot(app, "\(number(1))-\(appearance)-today")
            open(app, tab: "tasks")
            shot(app, "\(number(2))-\(appearance)-tasks")
            let task = element(app, "task.row.Water the plants")
            scroll(app, to: task)
            task.tap()
            XCTAssertTrue(appears(element(app, "screen.taskDetail")))
            if appearance == "light" {
                let preset = app.buttons["detail.preset.60"]
                scroll(app, to: preset)
                preset.tap()
                XCTAssertTrue(appears(element(app, "detail.reminder")))
            }
            app.swipeUp()
            shot(app, "\(number(3))-\(appearance)-task-detail")
            app.buttons["detail.cancel"].tap()
            if appearance == "light" {
                // An undated task with its due date just turned on: presets count from it unsaved.
                let offsite = element(app, "task.row.Plan the offsite")
                scroll(app, to: offsite)
                offsite.tap()
                app.switches["detail.hasDue"].switches.firstMatch.tap()
                scroll(app, to: app.buttons["detail.preset.60"])
                shot(app, "13-light-unsaved-due-presets")
                app.buttons["detail.cancel"].tap()
            }
            open(app, tab: "settings")
            shot(app, "\(number(4))-\(appearance)-settings")
            app.terminate()
        }
    }

    func testEmptyErrorAndSyncUnavailableStates() {
        var app = launch(extraArguments: ["-badger-seed-empty", "-badger-now", Self.now])
        XCTAssertTrue(element(app, "today.tasks.empty").waitForExistence(timeout: 30))
        shot(app, "09-empty-today")
        open(app, tab: "tasks")
        XCTAssertTrue(appears(element(app, "tasks.empty")))
        shot(app, "10-empty-tasks")
        app.terminate()

        app = launch(extraArguments: ["-badger-seed-store-error"])
        XCTAssertTrue(element(app, "screen.recovery").waitForExistence(timeout: 30))
        shot(app, "11-store-error-recovery")
        app.terminate()

        // The real CloudKit transport: the simulator has no iCloud account.
        app = launchSample(sync: true)
        open(app, tab: "settings")
        app.switches["settings.syncToggle"].switches.firstMatch.tap()
        XCTAssertTrue(element(app, "settings.syncProblem").waitForExistence(timeout: 15))
        shot(app, "12-settings-icloud-unavailable")
        app.terminate()
    }
}
