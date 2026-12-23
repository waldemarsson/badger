import XCTest

/// Where notification taps lead.
final class DeepLinkUITests: LocalUITestCase {
    /// Cold-launching with `-badger-open-task` (the Debug stand-in for tapping a notification)
    /// switches to Tasks (scope All) and opens that task's detail sheet; with `-badger-open-daily
    /// handoverReminder` it opens Today, scrolled to today's handover.
    func testNotificationDeepLinks() {
        let app = launchSample(extraArguments: ["-badger-open-task", "Review pull request"])
        let title = app.textFields["detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "deep-linked task detail did not open")
        XCTAssertEqual(title.value as? String, "Review pull request")
        app.buttons["detail.cancel"].tap()
        XCTAssertTrue(waitForAbsence(title), "detail sheet did not dismiss")
        XCTAssertTrue(appears(element(app, "screen.tasks")), "deep link did not switch to Tasks tab")
        XCTAssertTrue(app.segmentedControls["tasks.scope"].buttons["All"].isSelected, "Tasks scope not set to All")
        app.terminate()

        let today = launchSample(extraArguments: ["-badger-open-daily", "handoverReminder"])
        let editor = textInput(today, "handover.editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 30), "deep link did not reach today's handover")
        XCTAssertTrue(editor.isHittable, "Today did not scroll to today's handover")
    }
}
