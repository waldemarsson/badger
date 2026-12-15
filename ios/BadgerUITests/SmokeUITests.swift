import XCTest

/// PR smoke journeys (in `BadgerCI`). Each test is one cold launch; logic is covered in `BadgerCore`.
final class SmokeUITests: LocalUITestCase {
    /// Today (reminders strip, complete + Undo, quick add, handover checkboxes, history, dismiss,
    /// autosaved handover, Hours), Settings pushed from Today's gear (theme, daily target validation,
    /// iCloud Sync off, notification status), then the shell: More › Settings, Notes and Search
    /// placeholders.
    func testTodayAndSettingsJourney() {
        let app = launchSample()
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")

        let invoice = app.buttons["task.complete.Send the invoice"]
        XCTAssertTrue(appears(invoice))
        XCTAssertTrue(app.buttons["task.complete.Call the bank"].exists, "sent reminder task missing")
        XCTAssertTrue(app.buttons["reminder.snooze.Call the bank"].exists, "no reminders strip on Today")
        XCTAssertTrue(app.buttons["reminders.more"].exists, "strip shows more than two rows")
        invoice.tap()
        XCTAssertTrue(appears(app.buttons["undo.button"]), "no Undo toast")
        app.buttons["undo.button"].tap()
        XCTAssertTrue(appears(app.buttons["task.complete.Send the invoice"]), "Undo failed")

        app.buttons["today.add"].tap()
        let field = app.textFields["today.addField"]
        XCTAssertTrue(appears(field))
        field.typeText("Pay rent\n")
        XCTAssertTrue(appears(app.buttons["task.complete.Pay rent"]), "quick add failed")

        let checkbox = app.buttons["handover.checkbox.1"]
        scroll(app, to: checkbox)
        XCTAssertEqual(checkbox.value as? String, "unchecked")
        checkbox.tap()
        XCTAssertTrue(waitFor(checkbox, value: "checked"), "checkbox did not persist")

        let title = app.staticTexts["handover.title"]
        XCTAssertEqual(title.label, "from Tue 10 Nov")
        app.buttons["handover.older"].tap()
        XCTAssertTrue(waitFor(title, label: "Mon 9 Nov"), "← did not show the older handover")
        app.buttons["handover.newer"].tap()
        XCTAssertTrue(waitFor(title, label: "from Tue 10 Nov"))
        let dismiss = app.buttons["handover.dismiss"]
        scroll(app, to: dismiss)
        dismiss.tap()
        XCTAssertTrue(appears(app.staticTexts["handover.none"]), "dismiss failed")
        app.buttons["handover.older"].tap()
        XCTAssertTrue(appears(app.descendants(matching: .any)["handover.dismissedBadge"]))

        let editor = textInput(app, "handover.editor")
        scroll(app, to: editor)
        editor.tap()
        editor.typeText("Ship it")
        // Scrolling hides the keyboard; leaving the field (and the screen) saves the draft.
        app.swipeDown()
        for _ in 0..<6 where !app.buttons["today.settings"].isHittable { app.swipeDown() }
        openSettingsFromToday(app)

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
        XCTAssertTrue(app.staticTexts["settings.syncStatus"].label.hasSuffix("Off"))
        let notificationStatus = app.staticTexts["settings.notificationStatus"]
        scroll(app, to: notificationStatus)

        goBack(app)
        XCTAssertTrue(appears(app.buttons["today.settings"]), "back did not return to Today")
        scroll(app, to: editor)
        XCTAssertEqual(editor.value as? String, "Ship it", "handover not autosaved")
        let hours = app.staticTexts["today.hours.target"]
        scroll(app, to: hours)
        XCTAssertEqual(hours.label, "7.5 h", "Hours does not show the synced target")

        open(app, tab: "more")
        app.buttons["more.settings"].tap()
        XCTAssertTrue(appears(app.collectionViews["screen.settings"]), "More › Settings not pushed")
        goBack(app)
        XCTAssertTrue(appears(app.buttons["more.settings"]), "back did not return to More")
        open(app, tab: "notes")
        XCTAssertTrue(app.staticTexts["Notes arrive with the next update"].exists)
        open(app, tab: "search")
        XCTAssertTrue(app.staticTexts["Search arrives with Notes"].exists)
    }

    /// Tasks: reminders strip (+N more, snooze), quick add, scopes, edit sheet (repeat + reminder shown
    /// as row glyphs), delete, Undo, reopen.
    func testTasksJourney() {
        let app = launchSample()
        open(app, tab: "tasks")

        let snooze = app.buttons["reminder.snooze.Call the bank"]
        XCTAssertTrue(appears(snooze), "no sent-reminder banner")
        XCTAssertFalse(app.buttons["reminder.snooze.Review pull request"].exists, "strip not capped at two")
        app.buttons["reminders.more"].tap()
        XCTAssertTrue(appears(app.buttons["reminder.snooze.Review pull request"]), "+N more did not expand")
        snooze.tap()
        app.buttons["1 hour"].tap()
        XCTAssertTrue(waitForAbsence(snooze), "snooze did not clear the banner")

        XCTAssertTrue(app.staticTexts["tasks.group.overdue"].exists, "Overdue group missing")
        let add = app.textFields["tasks.addField"]
        add.tap()
        add.typeText("Buy milk\n")
        let milk = app.buttons["task.complete.Buy milk"]
        scroll(app, to: milk)
        XCTAssertTrue(app.staticTexts["tasks.group.none"].exists, "No date group missing")
        let scope = app.segmentedControls["tasks.scope"]
        for _ in 0..<4 where !scope.isHittable { app.swipeDown() }
        scope.buttons["Tomorrow"].tap()
        XCTAssertTrue(appears(app.buttons["task.complete.Book dentist"]))
        XCTAssertFalse(app.buttons["task.complete.Buy milk"].exists, "Tomorrow scope shows undated tasks")
        scope.buttons["All"].tap()

        // Edit: due date, weekly on Mon + Fri, and a reminder counted from the still unsaved due.
        let offsite = app.otherElements["task.row.Plan the offsite"]
        scroll(app, to: offsite)
        offsite.tap()
        XCTAssertTrue(appears(app.buttons["detail.save"]), "no detail sheet")
        app.switches["detail.hasDue"].switches.firstMatch.tap()
        XCTAssertTrue(appears(element(app, "detail.dueDate")), "due date did not turn on")
        app.buttons["detail.repeat"].tap()
        app.buttons["Weekly"].tap()
        let monday = app.buttons["detail.weekday.1"]
        XCTAssertTrue(appears(monday))
        monday.tap()
        app.buttons["detail.weekday.5"].tap()
        let preset = app.buttons["detail.preset.0"]
        scroll(app, to: preset)
        XCTAssertTrue(preset.isEnabled, "presets ignore the unsaved due date")
        preset.tap()
        XCTAssertTrue(appears(element(app, "detail.reminder")), "reminder not added")
        app.buttons["detail.save"].tap()
        XCTAssertTrue(waitForAbsence(app.buttons["detail.save"]), "save did not close the sheet")
        scroll(app, to: offsite)
        let repeatGlyph = app.images["task.repeat.Plan the offsite"]
        XCTAssertTrue(appears(repeatGlyph), "repeat not saved")
        XCTAssertEqual(repeatGlyph.label, "Weekly · Mon, Fri")
        // Its preset fired at 09:00, before now, so it is done and the row shows no bell; a sent
        // reminder shows as a glyph only.
        XCTAssertFalse(element(app, "task.reminder.Plan the offsite").exists, "done reminder shown as a glyph")
        XCTAssertEqual(app.images["task.reminder.Review pull request"].label, "Reminder sent")

        offsite.tap()
        XCTAssertTrue(appears(app.buttons["detail.save"]), "no detail sheet")
        let delete = app.buttons["detail.delete"]
        scroll(app, to: delete)
        XCTAssertTrue(element(app, "detail.reminder").exists, "reminder not kept")
        delete.tap()
        app.buttons["detail.confirmDelete"].firstMatch.tap()
        XCTAssertTrue(waitForAbsence(app.buttons["detail.save"]), "delete did not close the sheet")
        XCTAssertFalse(app.buttons["task.complete.Plan the offsite"].exists, "task not deleted")

        // Complete with Undo, then reopen from Completed.
        scroll(app, to: milk)
        milk.tap()
        XCTAssertTrue(appears(app.staticTexts["undo.message"]), "no Undo toast")
        XCTAssertEqual(app.staticTexts["undo.message"].label, "Completed “Buy milk”")
        let completed = app.buttons["tasks.completed"]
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
        XCTAssertTrue(app.buttons["recovery.copy"].exists, "no Copy for the diagnostics")
        app.buttons["recovery.retry"].tap()
        XCTAssertTrue(appears(element(app, "screen.recovery")), "retry left recovery")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "tabs shown without a store")
    }
}
