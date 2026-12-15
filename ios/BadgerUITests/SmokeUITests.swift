import XCTest

/// PR smoke journeys (in `BadgerCI`). Each test is one cold launch; logic is covered in `BadgerCore`.
final class SmokeUITests: LocalUITestCase {
    /// Today (complete + Undo, quick add, handover checkboxes, history, dismiss, autosaved handover)
    /// and Settings (theme, daily target validation, iCloud Sync off, notification status).
    func testTodayAndSettingsJourney() {
        let app = launchSample()
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")

        let invoice = app.buttons["task.complete.Send the invoice"]
        XCTAssertTrue(invoice.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["task.complete.Call the bank"].exists, "sent reminder task missing")
        invoice.tap()
        XCTAssertTrue(app.buttons["undo.button"].waitForExistence(timeout: 3), "no Undo toast")
        app.buttons["undo.button"].tap()
        XCTAssertTrue(app.buttons["task.complete.Send the invoice"].waitForExistence(timeout: 5), "Undo failed")

        app.buttons["today.add"].tap()
        let field = app.textFields["today.addField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Pay rent\n")
        XCTAssertTrue(app.buttons["task.complete.Pay rent"].waitForExistence(timeout: 5), "quick add failed")

        let checkbox = app.buttons["handover.checkbox.1"]
        scroll(app, to: checkbox)
        XCTAssertEqual(checkbox.value as? String, "unchecked")
        checkbox.tap()
        XCTAssertTrue(waitFor(checkbox, value: "checked"), "checkbox did not persist")

        let title = app.staticTexts["handover.title"]
        XCTAssertEqual(title.label, "Handover from Tue 10 Nov")
        app.buttons["handover.older"].tap()
        XCTAssertTrue(waitFor(title, label: "Mon 9 Nov"), "← did not show the older handover")
        app.buttons["handover.newer"].tap()
        XCTAssertTrue(waitFor(title, label: "Handover from Tue 10 Nov"))
        let dismiss = app.buttons["handover.dismiss"]
        scroll(app, to: dismiss)
        dismiss.tap()
        XCTAssertTrue(app.staticTexts["handover.none"].waitForExistence(timeout: 5), "dismiss failed")
        app.buttons["handover.older"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["handover.dismissedBadge"].waitForExistence(timeout: 5))

        let editor = textInput(app, "handover.editor")
        scroll(app, to: editor)
        editor.tap()
        editor.typeText("Ship it")
        // Scrolling hides the keyboard; leaving the field (and the tab) saves the draft.
        app.swipeDown()
        open(app, tab: "settings")

        let theme = app.segmentedControls["settings.theme"]
        XCTAssertTrue(theme.waitForExistence(timeout: 5))
        theme.buttons["Dark"].tap()
        XCTAssertTrue(theme.buttons["Dark"].isSelected)
        theme.buttons["System"].tap()

        let target = app.textFields["settings.dailyTarget"]
        target.clearAndType("25\n")
        let targetError = element(app, "settings.dailyTargetError")
        XCTAssertTrue(targetError.waitForExistence(timeout: 5), "no inline validation error")
        target.clearAndType("7,5\n")
        XCTAssertTrue(waitFor(target, value: "7.5"), "valid target not saved")
        XCTAssertFalse(targetError.exists)

        app.switches["settings.syncToggle"].switches.firstMatch.tap()
        XCTAssertTrue(element(app, "settings.syncProblem").waitForExistence(timeout: 5), "no sync explanation")
        XCTAssertTrue(app.staticTexts["settings.syncStatus"].label.hasSuffix("Off"))
        XCTAssertTrue(app.staticTexts["settings.notificationStatus"].exists)

        open(app, tab: "today")
        scroll(app, to: editor)
        XCTAssertEqual(editor.value as? String, "Ship it", "handover not autosaved")
    }

    /// Tasks: reminder snooze, quick add, scopes, edit sheet (repeat + reminder), delete, Undo, reopen.
    func testTasksJourney() {
        let app = launchSample()
        open(app, tab: "tasks")

        let snooze = app.buttons["reminder.snooze.Call the bank"]
        XCTAssertTrue(snooze.waitForExistence(timeout: 5), "no sent-reminder banner")
        snooze.tap()
        app.buttons["1 hour"].tap()
        XCTAssertTrue(waitForAbsence(snooze), "snooze did not clear the banner")

        XCTAssertTrue(element(app, "tasks.group.overdue").exists, "Overdue group missing")
        let add = app.textFields["tasks.addField"]
        add.tap()
        add.typeText("Buy milk\n")
        let milk = app.buttons["task.complete.Buy milk"]
        scroll(app, to: milk)
        XCTAssertTrue(element(app, "tasks.group.none").exists, "No date group missing")
        let scope = app.segmentedControls["tasks.scope"]
        for _ in 0..<4 where !scope.isHittable { app.swipeDown() }
        scope.buttons["Tomorrow"].tap()
        XCTAssertTrue(app.buttons["task.complete.Book dentist"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["task.complete.Buy milk"].exists, "Tomorrow scope shows undated tasks")
        scope.buttons["All"].tap()

        // Edit: due date, weekly on Mon + Fri, a reminder.
        let offsite = element(app, "task.row.Plan the offsite")
        scroll(app, to: offsite)
        offsite.tap()
        XCTAssertTrue(element(app, "screen.taskDetail").waitForExistence(timeout: 5), "no detail sheet")
        app.switches["detail.hasDue"].switches.firstMatch.tap()
        XCTAssertTrue(element(app, "detail.dueDate").waitForExistence(timeout: 5), "due date did not turn on")
        app.buttons["detail.repeat"].tap()
        app.buttons["Weekly"].tap()
        let monday = app.buttons["detail.weekday.1"]
        XCTAssertTrue(monday.waitForExistence(timeout: 5))
        monday.tap()
        app.buttons["detail.weekday.5"].tap()
        app.buttons["detail.save"].tap()
        XCTAssertTrue(waitForAbsence(element(app, "screen.taskDetail")), "save did not close the sheet")
        scroll(app, to: offsite)
        XCTAssertTrue(app.staticTexts["Weekly · Mon, Fri"].waitForExistence(timeout: 5), "repeat not saved")

        offsite.tap()
        let preset = app.buttons["detail.preset.0"]
        scroll(app, to: preset)
        preset.tap()
        XCTAssertTrue(element(app, "detail.reminder").waitForExistence(timeout: 5), "reminder not added")
        let delete = app.buttons["detail.delete"]
        scroll(app, to: delete)
        delete.tap()
        app.buttons["detail.confirmDelete"].firstMatch.tap()
        XCTAssertTrue(waitForAbsence(element(app, "screen.taskDetail")), "delete did not close the sheet")
        XCTAssertFalse(app.buttons["task.complete.Plan the offsite"].exists, "task not deleted")

        // Complete with Undo, then reopen from Completed.
        scroll(app, to: milk)
        milk.tap()
        XCTAssertTrue(app.staticTexts["undo.message"].waitForExistence(timeout: 3), "no Undo toast")
        XCTAssertEqual(app.staticTexts["undo.message"].label, "Completed “Buy milk”")
        let completed = element(app, "tasks.completed")
        scroll(app, to: completed)
        completed.tap()
        let reopen = app.buttons["task.reopen.Renew passport"]
        scroll(app, to: reopen)
        reopen.tap()
        XCTAssertTrue(waitForAbsence(reopen), "reopen failed")
        XCTAssertTrue(waitFor(completed, label: "Completed (1)"), "reopened task still in Completed")
    }

    /// A store that can't open shows the recovery screen (with Retry), not a crash or an empty app.
    func testStoreErrorShowsRecovery() {
        let app = launch(extraArguments: ["-badger-seed-store-error"])
        XCTAssertTrue(element(app, "screen.recovery").waitForExistence(timeout: 30), "no recovery screen")
        XCTAssertTrue(app.staticTexts["recovery.diagnostics"].label.contains("-badger-seed-store-error"))
        app.buttons["recovery.retry"].tap()
        XCTAssertTrue(element(app, "screen.recovery").waitForExistence(timeout: 10), "retry left recovery")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "tabs shown without a store")
    }
}
