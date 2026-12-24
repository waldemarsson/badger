import XCTest

/// Search, and the note a task row links.
final class SearchUITests: LocalUITestCase {
    /// Tag chips, task and note hits, the empty state and opening a hit; a task row's linked note.
    func testSearch() {
        let app = launchSample()

        // The task row's linked note shows its title and opens it.
        open(app, tab: "tasks")
        let pill = app.buttons["task.note.Review pull request"]
        scroll(app, to: pill)
        XCTAssertTrue(pill.label.contains("Checkout redesign notes"), pill.label)
        pill.tap()
        XCTAssertTrue(
            waitFor(app.staticTexts["note.title"], label: "Checkout redesign notes"), "pill did not open the note")
        goBack(app)

        // Search.
        open(app, tab: "search")
        XCTAssertTrue(appears(app.buttons["search.tag.northwind"]), "no tag suggestions")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("invoice")
        XCTAssertTrue(appears(element(app, "task.row.Send the invoice")), "no task hit")
        XCTAssertTrue(element(app, "search.tasks").exists)
        field.clearAndType("checkout")
        XCTAssertTrue(appears(app.buttons["search.hit.Checkout redesign notes"]), "no note hit")
        XCTAssertTrue(element(app, "search.notes").exists, "no Notes section")
        field.clearAndType("zzqqy")
        XCTAssertTrue(appears(element(app, "search.empty")), "no empty state")
        // The empty state's "Try a tag" chip replaces the query (the chip row above adds to it).
        element(app, "search.empty").buttons["search.tag.meeting"].tap()
        XCTAssertTrue(appears(app.buttons["search.hit.Weekly sync"]), "tag suggestion found nothing")
        app.buttons["search.hit.Weekly sync"].tap()
        XCTAssertTrue(waitFor(app.staticTexts["note.title"], label: "Weekly sync"), "hit did not open the note")
    }
}
