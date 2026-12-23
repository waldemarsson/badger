import XCTest

/// The PR tier (`BadgerCI`): only what no lower tier can catch. At most 3 tests and 4 launches; a new
/// check belongs in `BadgerCore`, or in the journeys of its screen (`BadgerFull`, on `main`).
final class SmokeUITests: LocalUITestCase {
    /// The app launches, every tab opens, and a task that is added and then edited survives a relaunch.
    func testTabsOpenAndATaskSurvivesARelaunch() {
        let clock = ["-badger-now", Self.now]
        let app = launch(extraArguments: clock)
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")
        for name in ["today", "notes", "settings", "search", "tasks"] {
            open(app, tab: name)
            XCTAssertTrue(app.buttons["quickAdd.button"].exists, "Quick Add FAB missing on \(name)")
        }

        app.buttons["quickAdd.button"].tap()
        let newTask = app.buttons["quickAdd.newTask"]
        XCTAssertTrue(appears(newTask), "New Task menu item missing")
        newTask.tap()
        let field = app.textFields["quickAdd.task.title"]
        XCTAssertTrue(appears(field), "New task sheet did not open")
        field.typeText("Pay rent")
        app.buttons["quickAdd.task.save"].tap()
        let added = app.otherElements["task.row.Pay rent"]
        XCTAssertTrue(appears(added), "task not added")

        added.tap()
        let title = app.textFields["detail.title"]
        XCTAssertTrue(appears(title), "no detail sheet")
        title.clearAndType("Pay the rent")
        app.buttons["detail.save"].tap()
        XCTAssertTrue(appears(app.otherElements["task.row.Pay the rent"]), "edit not saved")
        app.terminate()

        let relaunched = launch(extraArguments: clock, reset: false)
        XCTAssertTrue(element(relaunched, "screen.today").waitForExistence(timeout: 30), "app did not relaunch")
        open(relaunched, tab: "tasks")
        XCTAssertTrue(appears(relaunched.otherElements["task.row.Pay the rent"]), "task lost on relaunch")
        XCTAssertFalse(relaunched.otherElements["task.row.Pay rent"].exists, "edit lost on relaunch")
    }

    /// A store that can't open shows the recovery screen (with Retry), not a crash or an empty app.
    func testStoreErrorShowsRecovery() {
        let app = launch(extraArguments: ["-badger-seed-store-error"])
        XCTAssertTrue(element(app, "screen.recovery").waitForExistence(timeout: 30), "no recovery screen")
        XCTAssertTrue(app.staticTexts["recovery.diagnostics"].label.contains("-badger-seed-store-error"))
        XCTAssertTrue(app.buttons["recovery.copy"].exists, "no Copy for the diagnostics")
        app.buttons["recovery.retry"].tap()
        XCTAssertTrue(appears(element(app, "screen.recovery")), "retry left recovery")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "tabs shown without a store")
    }
}
