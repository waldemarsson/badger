import XCTest

/// Today: attention tasks, reminders strip, Quick Add from here, and the handover cards.
final class TodayUITests: LocalUITestCase {
    /// Reminders strip, complete + Undo by button and by swipe, and Quick Add with Today as its default.
    func testTasksOnToday() {
        let app = launchSample()
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")
        XCTAssertFalse(app.buttons["sync.indicator"].exists, "sync icon shown while iCloud Sync is off")
        XCTAssertFalse(app.buttons["today.settings"].exists, "Settings gear still on Today")
        XCTAssertFalse(app.buttons["today.add"].exists, "Duplicate + still on Today")
        XCTAssertFalse(app.staticTexts["today.hours.target"].exists, "Hours section still on Today")
        XCTAssertFalse(app.staticTexts["today.hours.sync"].exists, "Hours sync row still on Today")
        XCTAssertFalse(tab(app, "tab.more").exists, "More tab still present")
        XCTAssertTrue(app.buttons["quickAdd.button"].exists, "Quick Add FAB missing on Today")

        let invoice = app.buttons["task.complete.Send the invoice"]
        XCTAssertTrue(appears(invoice))
        XCTAssertTrue(app.buttons["task.complete.Call the bank"].exists, "sent reminder task missing")
        XCTAssertTrue(app.buttons["reminder.snooze.Call the bank"].exists, "no reminders strip on Today")
        XCTAssertFalse(
            app.buttons["reminder.reschedule.Call the bank"].exists,
            "non-overdue custom reminder should omit Reschedule")
        XCTAssertTrue(
            app.buttons["reminder.reschedule.Send the invoice"].exists,
            "overdue reminder should show Reschedule")
        XCTAssertTrue(
            app.buttons["task.reschedule.Send the invoice"].exists,
            "overdue row should show trailing quick-reschedule button")
        XCTAssertFalse(
            app.buttons["task.reschedule.Call the bank"].exists,
            "non-overdue row should omit trailing quick-reschedule button")
        XCTAssertTrue(app.buttons["reminders.more"].exists, "strip shows more than two rows")
        invoice.tap()
        XCTAssertTrue(appears(app.buttons["undo.button"]), "no Undo toast")
        XCTAssertLessThanOrEqual(
            app.buttons["quickAdd.button"].frame.maxY,
            app.otherElements["undo.toast"].frame.minY + 1,
            "Quick Add FAB overlaps UndoToast")
        app.buttons["undo.button"].tap()
        XCTAssertTrue(appears(app.buttons["task.complete.Send the invoice"]), "Undo failed")

        // Leading swipe reveals Complete, completes with Undo toast, and Undo restores the row.
        let invoiceRow = element(app, "task.row.Send the invoice")
        revealLeadingSwipe(invoiceRow)
        let swipeComplete = app.buttons["Complete"]
        XCTAssertTrue(appears(swipeComplete), "leading Complete swipe action did not appear on Today")
        swipeComplete.tap()
        XCTAssertTrue(appears(app.buttons["undo.button"]), "no Undo toast after swipe complete on Today")
        XCTAssertEqual(app.staticTexts["undo.message"].label, "Completed “Send the invoice”")
        app.buttons["undo.button"].tap()
        XCTAssertTrue(appears(app.buttons["task.complete.Send the invoice"]), "Undo after swipe complete failed")

        // Global Quick Add FAB → New Task modal with Today default, date-only validation, and NLP phrase.
        app.buttons["quickAdd.button"].tap()
        let newTaskItem = app.buttons["quickAdd.newTask"]
        XCTAssertTrue(appears(newTaskItem), "New Task menu item missing")
        newTaskItem.tap()
        let field = app.textFields["quickAdd.task.title"]
        XCTAssertTrue(appears(field), "Quick Add Task modal did not open")
        let preview = app.staticTexts["quickAdd.task.preview"]
        XCTAssertTrue(preview.label.contains("Due today"), "Today default missing: \(preview.label)")
        field.typeText("tomorrow")
        app.buttons["quickAdd.task.save"].tap()
        XCTAssertTrue(
            appears(app.staticTexts["quickAdd.task.error"]), "date-only input did not show error in modal")
        field.clearAndType("Pay rent at 14")
        XCTAssertTrue(wait(forLabel: preview, contains: "Today · 14:00"), preview.label)
        XCTAssertTrue(preview.label.contains("Reminder at due time"), preview.label)
        app.buttons["quickAdd.task.save"].tap()
        XCTAssertTrue(waitForAbsence(field), "Quick Add Task modal did not dismiss")
        XCTAssertTrue(appears(app.buttons["task.complete.Pay rent"]), "quick add failed")
    }

    /// The incoming handover (checkbox, history, dismiss, Save as note and its duplicate error) and today's,
    /// autosaved on leaving the screen.
    func testHandover() {
        let app = launchSample()
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")

        let checkbox = app.buttons["handover.checkbox.1"]
        scroll(app, to: checkbox)
        XCTAssertEqual(checkbox.value as? String, "unchecked")
        checkbox.tap()
        XCTAssertTrue(waitFor(checkbox, value: "checked"), "checkbox did not persist")

        let save = app.buttons["handover.saveAsNote"]
        scroll(app, to: save)
        save.tap()
        let saved = app.buttons["handover.saved"]
        XCTAssertTrue(appears(saved), "handover not saved as a note")
        XCTAssertTrue(saved.label.contains("Handover 2026-11-10"), saved.label)
        save.tap()
        XCTAssertTrue(appears(element(app, "handover.saveError")), "duplicate handover note not refused")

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
        open(app, tab: "settings")

        open(app, tab: "today")
        scroll(app, to: editor)
        XCTAssertEqual(editor.value as? String, "Ship it", "handover not autosaved")
    }
}
