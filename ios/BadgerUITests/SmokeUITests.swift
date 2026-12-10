import XCTest

/// PR smoke test (in `BadgerCI`): one cold launch, every tab reachable.
final class SmokeUITests: LocalUITestCase {
    func testLaunchAndSwitchTabs() {
        let app = launch()
        XCTAssertTrue(app.otherElements["placeholder.today"].waitForExistence(timeout: 15), "app did not launch")
        open(app, tab: "tasks")
        open(app, tab: "settings")
        open(app, tab: "today")
    }
}
