import XCTest

/// Settings, and the iCloud Sync status that leads there.
final class SettingsUITests: LocalUITestCase {
    /// Theme, daily target validation (kept across a tab switch), iCloud Sync without an account, and the
    /// notification switches.
    func testSettings() {
        let app = launchSample()
        open(app, tab: "settings")

        let theme = app.segmentedControls["settings.theme"]
        XCTAssertTrue(appears(theme))
        theme.buttons["Dark"].tap()
        XCTAssertTrue(theme.buttons["Dark"].isSelected)
        theme.buttons["System"].tap()

        let target = app.textFields["settings.dailyTarget"]
        target.clearAndType("25\n")
        let targetError = element(app, "settings.dailyTargetError")
        XCTAssertTrue(appears(targetError), "no inline validation error")
        target.clearAndType("7,5\n")
        XCTAssertTrue(waitFor(target, value: "7.5"), "valid target not saved")
        XCTAssertFalse(targetError.exists)

        app.switches["settings.syncToggle"].switches.firstMatch.tap()
        XCTAssertTrue(appears(element(app, "settings.syncProblem")), "no sync explanation")
        let copySyncError = app.buttons["settings.copySyncError"]
        XCTAssertTrue(copySyncError.exists, "no Copy button for sync error")
        copySyncError.tap()
        XCTAssertTrue(waitFor(copySyncError, label: "Copied"), "Copy button did not confirm copy")
        XCTAssertTrue(app.staticTexts["settings.syncStatus"].label.hasSuffix("Off"))
        let notificationStatus = app.staticTexts["settings.notificationStatus"]
        scroll(app, to: notificationStatus)

        // Turning one on needs iOS's permission prompt: see VisualEvidenceUITests.
        for name in ["morningDigest", "handoverReminder"] {
            let daily = app.switches["settings.\(name)"]
            scroll(app, to: daily)
            XCTAssertEqual(daily.value as? String, "0", "\(name) is not off by default")
            XCTAssertFalse(app.datePickers["settings.\(name).time"].exists, "time shown while \(name) is off")
        }

        open(app, tab: "today")
        open(app, tab: "settings")
        // The tab kept its scroll position, too far down for the list to have loaded the target.
        app.swipeDown()
        XCTAssertTrue(appears(target), "daily target row not reached")
        XCTAssertEqual(target.value as? String, "7.5", "daily target did not persist across tab switch")
    }

    /// The sync icon on Today, Tasks and Notes while iCloud Sync is on (a faked offline state): its
    /// name and tap target, the popover, and Open Settings.
    func testSyncStatus() {
        let app = launchSample(extraArguments: ["-badger-sync-state", "offline"])
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")
        let indicator = app.buttons["sync.indicator"]
        XCTAssertTrue(appears(indicator), "no sync icon on Today")
        XCTAssertEqual(indicator.label, "iCloud Sync: Offline, 3 changes waiting")

        open(app, tab: "tasks")
        XCTAssertTrue(appears(indicator), "no sync icon on Tasks")
        open(app, tab: "notes")
        XCTAssertTrue(appears(indicator), "no sync icon on Notes")
        XCTAssertTrue(app.buttons["notes.edit"].exists, "Edit button gone from Notes")
        XCTAssertTrue(app.buttons["notes.newFolder"].exists, "New folder button gone from Notes")

        // Near the edge of a 44 pt target: a toolbar button's accessibility frame is only 36 pt high.
        // Opened once: with animations off (`-badger-ui-test`) a popover doesn't present again.
        indicator.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: 21.5)).tap()
        let title = app.staticTexts["sync.title"]
        XCTAssertTrue(appears(title), "no popover")
        XCTAssertEqual(title.label, "Offline")
        XCTAssertEqual(app.staticTexts["sync.lastSynced"].label, "Last synced 5 min ago")
        XCTAssertEqual(app.staticTexts["sync.pending"].label, "3 changes waiting")
        XCTAssertTrue(app.staticTexts["sync.offlineNote"].exists)
        XCTAssertTrue(app.buttons["sync.syncNow"].isEnabled)

        app.buttons["sync.openSettings"].tap()
        XCTAssertTrue(appears(element(app, "screen.settings")), "Open Settings did not switch tabs")
        let status = app.staticTexts["settings.syncStatus"]
        scroll(app, to: status)
        XCTAssertEqual(status.label, "Status, Offline")
        XCTAssertTrue(app.staticTexts["settings.syncOffline"].exists, "no offline note")
        XCTAssertFalse(app.buttons["settings.copySyncError"].exists, "offline shown as an error")

        app.switches["settings.syncToggle"].switches.firstMatch.tap()
        open(app, tab: "today")
        XCTAssertTrue(appears(element(app, "screen.today")), "Today did not open")
        XCTAssertFalse(indicator.exists, "sync icon still shown after turning sync off")
    }
}
