import XCTest

/// Tasks: reminders strip, quick add, the edit sheet, and completing.
final class TasksUITests: LocalUITestCase {
    /// Reminders strip (+N more, snooze) and rescheduling from the row and from the strip.
    func testRemindersAndReschedule() {
        let app = launchSample()
        open(app, tab: "tasks")

        let snooze = app.buttons["reminder.snooze.Call the bank"]
        XCTAssertTrue(appears(snooze), "no sent-reminder banner")
        XCTAssertFalse(app.buttons["reminder.snooze.Review pull request"].exists, "strip not capped at two")
        app.buttons["reminders.more"].tap()
        XCTAssertTrue(appears(app.buttons["reminder.snooze.Review pull request"]), "+N more did not expand")
        XCTAssertFalse(
            app.buttons["reminder.reschedule.Review pull request"].exists,
            "non-overdue custom reminder should omit Reschedule")
        XCTAssertTrue(app.staticTexts["tasks.group.overdue"].exists, "Overdue group missing")

        // Trailing overdue reschedule button opens the menu instead of the row tap's edit sheet.
        let rowReschedule = app.buttons["task.reschedule.Send the invoice"]
        XCTAssertTrue(rowReschedule.exists, "overdue row reschedule button missing")
        rowReschedule.tap()
        let oneHour = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '+1 hour'")).firstMatch
        XCTAssertTrue(appears(oneHour), "row reschedule menu did not open")
        XCTAssertFalse(app.buttons["detail.save"].exists, "row reschedule opened edit sheet instead of menu")
        // Dismiss the menu, then reschedule from the ReminderStrip button.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        let stripReschedule = app.buttons["reminder.reschedule.Send the invoice"]
        XCTAssertTrue(appears(stripReschedule), "strip reschedule button missing for overdue task")
        stripReschedule.tap()
        let nextWeek = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next week'")).firstMatch
        XCTAssertTrue(appears(nextWeek), "strip reschedule menu did not show Next week")
        nextWeek.tap()
        XCTAssertTrue(
            waitForAbsence(stripReschedule),
            "rescheduling overdue task with sent custom reminder did not clear strip row")
        XCTAssertFalse(app.staticTexts["tasks.group.overdue"].exists, "Overdue group should clear after reschedule")

        snooze.tap()
        app.buttons["1 hour"].tap()
        XCTAssertTrue(waitForAbsence(snooze), "snooze did not clear the banner")
    }

    /// Quick add with a live preview, a phrase kept as text, a date cleared by hand, and scopes.
    func testQuickAdd() {
        let app = launchSample()
        open(app, tab: "tasks")

        let add = app.textFields["tasks.addField"]
        add.tap()
        add.typeText("Standup")
        let hint = app.staticTexts["tasks.addHint"]
        XCTAssertTrue(appears(hint), "NLP live preview missing")
        XCTAssertTrue(wait(forLabel: hint, contains: "No due date"), hint.label)
        add.typeText(" tomorrow at 9")
        XCTAssertTrue(wait(forLabel: hint, contains: "Tomorrow · 09:00"), hint.label)
        XCTAssertTrue(hint.label.contains("Reminder at due time"), hint.label)
        add.typeText("\n")
        let standup = app.buttons["task.complete.Standup"]
        scroll(app, to: standup)
        XCTAssertTrue(app.otherElements["task.reminder.Standup"].exists, "due-time reminder not created")

        // Tapping a lit phrase quotes it, and the cursor lands behind the closing quote.
        for _ in 0..<4 where !add.isHittable { app.swipeDown() }
        add.tap()
        add.typeText("Ship 10.15 friday")
        XCTAssertTrue(wait(forLabel: hint, contains: "Fri 13 Nov · 10:15"), hint.label)
        tap("10.15", after: "Ship ", in: add)
        XCTAssertTrue(waitFor(add, value: "Ship \"10.15\" friday"), "tap did not quote: \(add.value ?? "")")
        XCTAssertFalse(hint.label.contains("10:15"), hint.label)
        add.typeText(" build")
        XCTAssertEqual(add.value as? String, "Ship \"10.15\" build friday")
        add.typeText("\n")
        scroll(app, to: app.buttons["task.complete.Ship 10.15 build"])

        // New task: a date cleared by hand wins over the typed one, which still leaves the title.
        app.buttons["quickAdd.button"].tap()
        XCTAssertTrue(appears(app.buttons["quickAdd.newTask"]))
        app.buttons["quickAdd.newTask"].tap()
        let sheetField = app.textFields["quickAdd.task.title"]
        XCTAssertTrue(appears(sheetField))
        sheetField.typeText("Water plants friday")
        let preview = app.staticTexts["quickAdd.task.preview"]
        XCTAssertTrue(wait(forLabel: preview, contains: "Fri 13 Nov"), preview.label)
        // Held briefly: on the loaded CI runner a plain tap here did not flip the switch.
        let hasDue = app.switches["quickAdd.task.hasDue"].switches.firstMatch
        hasDue.press(forDuration: 0.1)
        XCTAssertTrue(
            wait(forLabel: preview, contains: "No due date"),
            "\(preview.label), switch \(String(describing: hasDue.value))")
        app.buttons["quickAdd.task.save"].tap()
        XCTAssertTrue(waitForAbsence(sheetField))
        scroll(app, to: app.buttons["task.complete.Water plants"])
        XCTAssertTrue(app.staticTexts["tasks.group.none"].exists, "No date group missing")
        let scope = app.segmentedControls["tasks.scope"]
        for _ in 0..<4 where !scope.isHittable { app.swipeDown() }
        scope.buttons["Tomorrow"].tap()
        XCTAssertTrue(appears(app.buttons["task.complete.Book dentist"]))
        XCTAssertFalse(app.buttons["task.complete.Water plants"].exists, "Tomorrow scope shows undated tasks")
        scope.buttons["All"].tap()
    }

    /// Edit sheet (due, weekly repeat, reminder preset) shown on the row, then delete.
    func testEditAndDelete() {
        let app = launchSample()
        open(app, tab: "tasks")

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
        // Editing moved offsite up into Today, which may now be scrolled off the top.
        for _ in 0..<4 where !offsite.exists { app.swipeDown() }
        scroll(app, to: offsite)
        let repeatGlyph = app.images["task.repeat.Plan the offsite"]
        XCTAssertTrue(appears(repeatGlyph), "repeat not saved")
        XCTAssertEqual(repeatGlyph.label, "Weekly · Mon, Fri")
        // Its preset fired at 09:00, before now, so it is done and the row shows no bell; a sent
        // reminder shows as a glyph only.
        XCTAssertFalse(element(app, "task.reminder.Plan the offsite").exists, "done reminder shown as a glyph")

        // Editing moved offsite up into Today, where a full swipe overshoots past the navigation bar.
        let list = app.collectionViews["screen.tasks"]
        let navBottom = app.navigationBars["Tasks"].frame.maxY + 8
        for _ in 0..<4 where offsite.exists && offsite.frame.minY < navBottom {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(
                    forDuration: 0.05,
                    thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)))
        }
        scroll(app, to: offsite)
        offsite.tap()
        XCTAssertTrue(appears(app.buttons["detail.save"]), "no detail sheet")
        let delete = app.buttons["detail.delete"]
        scroll(app, to: delete)
        XCTAssertTrue(element(app, "detail.reminder").exists, "reminder not kept")
        delete.tap()
        app.buttons["detail.confirmDelete"].firstMatch.tap()
        XCTAssertTrue(waitForAbsence(app.buttons["detail.save"]), "delete did not close the sheet")
        XCTAssertFalse(app.buttons["task.complete.Plan the offsite"].exists, "task not deleted")
    }

    /// A sent reminder's glyph, completing a repeating task by swipe, Undo, and reopening from Completed.
    func testCompleteAndReopen() {
        let app = launchSample()
        open(app, tab: "tasks")

        let reviewReminder = app.images["task.reminder.Review pull request"]
        for _ in 0..<4 where !reviewReminder.exists { app.swipeDown() }
        XCTAssertTrue(reviewReminder.exists, "sent reminder glyph missing")
        XCTAssertEqual(reviewReminder.label, "Reminder sent")

        // Repeating task completed by leading swipe shows the "next due" toast and stays visible in the list.
        let standupRow = element(app, "task.row.Standup notes")
        scroll(app, to: standupRow)
        revealLeadingSwipe(standupRow)
        let swipeComplete = app.buttons["Complete"]
        XCTAssertTrue(appears(swipeComplete), "leading Complete swipe action did not appear on Tasks")
        swipeComplete.tap()
        XCTAssertTrue(appears(app.staticTexts["undo.message"]), "no next-due toast after swipe complete on Tasks")
        XCTAssertEqual(app.staticTexts["undo.message"].label, "“Standup notes” is next due Thu 12 Nov")
        XCTAssertTrue(standupRow.exists, "repeating task disappeared from Tasks list after swipe complete")
        app.buttons["undo.button"].tap()

        // Complete with Undo, then expand Completed and check horizontal alignment against ongoing rows.
        let ongoingCheckbox = app.buttons["task.complete.Water the plants"]
        scroll(app, to: ongoingCheckbox)
        let ongoingMinX = ongoingCheckbox.frame.minX
        let dentist = app.buttons["task.complete.Book dentist"]
        scroll(app, to: dentist)
        dentist.tap()
        XCTAssertTrue(appears(app.staticTexts["undo.message"]), "no Undo toast")
        XCTAssertEqual(app.staticTexts["undo.message"].label, "Completed “Book dentist”")
        let completed = app.buttons["tasks.completed"]
        scroll(app, to: completed)
        completed.tap()
        let reopen = app.buttons["task.reopen.Renew passport"]
        scroll(app, to: reopen)
        XCTAssertEqual(reopen.frame.minX, ongoingMinX, accuracy: 1, "completed task checkbox not aligned")
        revealLeadingSwipe(element(app, "task.row.Renew passport"))
        XCTAssertFalse(app.buttons["Complete"].exists, "completed row should not have a leading Complete action")
        reopen.tap()
        XCTAssertTrue(waitForAbsence(reopen), "reopen failed")
        XCTAssertTrue(waitFor(completed, label: "Completed (1)"), "reopened task still in Completed")
    }
}
