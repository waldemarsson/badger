import XCTest

/// Base class for Badger XCUITests. No network, no iCloud, fresh local state on every launch.
///
/// Keep this target small: logic and view models are tested in `BadgerCore` with `swift test`.
/// See `AGENTS.md` (iOS) for the UI test charter and budget.
@MainActor
class LocalUITestCase: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func launch(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // Debug-only: no animations, no sync (test simulators have no iCloud account), clean store.
        app.launchArguments += ["-badger-ui-test", "-badger-disable-sync", "-badger-reset-store"]
        app.launchArguments += extraArguments
        app.launch()
        return app
    }

    /// Attaches a screenshot for review. CI skips these (`TEST_RUNNER_BADGER_SKIP_SCREENSHOTS=1`):
    /// nobody reads them there, and they slow the result bundle. Failure screenshots are still taken.
    func shot(_ app: XCUIApplication, _ name: String) {
        if ProcessInfo.processInfo.environment["BADGER_SKIP_SCREENSHOTS"] == "1" { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func tab(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.tabBars.buttons[identifier]
    }

    /// Selects a tab and waits for its placeholder content. The tab wait is long because a cold CI
    /// simulator can show the first screen several seconds before the tab bar is in the accessibility tree.
    func open(_ app: XCUIApplication, tab name: String) {
        let button = tab(app, "tab.\(name)")
        XCTAssertTrue(button.waitForExistence(timeout: 30), "no \(name) tab")
        button.tap()
        XCTAssertTrue(app.otherElements["placeholder.\(name)"].waitForExistence(timeout: 10), "no \(name) content")
    }
}

/// Base class for opt-in screenshot suites. They run only under `BadgerScreenshots.xctestplan`,
/// which sets `BADGER_SCREENSHOT_RUN=1`; anywhere else they skip themselves, so a new screenshot class
/// that nobody adds to `BadgerCI`'s `skippedTests` still never runs in PR CI.
@MainActor
class ScreenshotUITestCase: LocalUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["BADGER_SCREENSHOT_RUN"] == "1",
            "Screenshot suite: run with -testPlan BadgerScreenshots"
        )
    }
}
