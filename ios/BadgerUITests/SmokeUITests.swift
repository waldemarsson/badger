import XCTest

/// PR smoke journeys (in `BadgerCI`). Each test is one cold launch; logic is covered in `BadgerCore`.
final class SmokeUITests: LocalUITestCase {
    /// The sync icon on Today, Tasks and Notes while iCloud Sync is on (a faked offline state): its
    /// name and tap target, the popover, and Open Settings.
    func testSyncStatusJourney() {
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

    /// Today (reminders strip, complete + Undo, quick add, handover checkboxes, history, dismiss,
    /// autosaved handover, no gear or Hours section), then Settings tab (theme, daily target
    /// validation & persistence, iCloud Sync off, notification status).
    func testTodayAndSettingsJourney() {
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

        open(app, tab: "today")
        scroll(app, to: editor)
        XCTAssertEqual(editor.value as? String, "Ship it", "handover not autosaved")
        XCTAssertFalse(app.buttons["today.settings"].exists, "Settings gear still on Today")
        XCTAssertFalse(app.staticTexts["today.hours.target"].exists, "Hours section still on Today")

        open(app, tab: "settings")
        // Turning one on needs iOS's permission prompt: see VisualEvidenceUITests.
        for name in ["morningDigest", "handoverReminder"] {
            let daily = app.switches["settings.\(name)"]
            scroll(app, to: daily)
            XCTAssertEqual(daily.value as? String, "0", "\(name) is not off by default")
            XCTAssertFalse(app.datePickers["settings.\(name).time"].exists, "time shown while \(name) is off")
        }
        // The tab kept its scroll position, too far down for the list to have loaded the target.
        app.swipeDown()
        XCTAssertTrue(appears(target), "daily target row not reached")
        XCTAssertEqual(target.value as? String, "7.5", "daily target did not persist across tab switch")
    }

    /// Notes (AC1): the tree in Mac order, expand/collapse, new folder and note, rename, pin, move,
    /// duplicate, delete, reorder; the note (AC2): Read view checkboxes, task chip, backlinks,
    /// calc results, wikilinks (existing and new), Edit with the keyboard bar, autosave on Back, JSON Format and
    /// lint, and a `#tag` opening Search.
    func testNotesJourney() {
        let app = launchSample()
        open(app, tab: "notes")

        let reading = row(app, "notes.note.Reading list")
        let clients = row(app, "notes.folder.Clients")
        let redesign = row(app, "notes.note.Checkout redesign notes")
        let webhook = row(app, "notes.note.Webhook payload")
        let northwind = row(app, "notes.folder.Northwind")
        XCTAssertTrue(appears(webhook), "seeded tree missing")
        // Mac order: notes first (pinned, then unpinned), then folders, at every level.
        XCTAssertLessThan(reading.frame.minY, clients.frame.minY)
        XCTAssertLessThan(row(app, "notes.note.Northwind contacts").frame.minY, northwind.frame.minY)
        XCTAssertLessThan(redesign.frame.minY, webhook.frame.minY, "pinned note not first")
        // 16 pt deeper per level (row buttons report the whole cell, so compare their titles).
        let x = { (row: XCUIElement, title: String) in row.staticTexts[title].frame.minX }
        XCTAssertEqual(
            x(northwind, "Northwind") - x(clients, "Clients"), 16, accuracy: 1, "Northwind not nested")
        XCTAssertEqual(
            x(webhook, "Webhook payload") - x(row(app, "notes.note.Northwind contacts"), "Northwind contacts"), 16,
            accuracy: 1, "Webhook payload not nested")
        XCTAssertTrue(webhook.images["badge.json"].exists || element(app, "badge.json").exists, "no JSON badge")
        XCTAssertEqual(northwind.value as? String, "expanded")
        northwind.tap()
        XCTAssertTrue(waitForAbsence(webhook), "collapse did not hide the folder's notes")
        XCTAssertEqual(northwind.value as? String, "collapsed")
        northwind.tap()
        XCTAssertTrue(appears(webhook), "expand did not show the folder's notes")

        // New folder, named in the alert.
        app.buttons["notes.newFolder"].tap()
        let name = app.alerts.firstMatch.textFields.firstMatch
        XCTAssertTrue(appears(name), "no name prompt for the new folder")
        name.clearAndType("Projects")
        app.alerts.firstMatch.buttons["Rename"].firstMatch.tap()
        let projects = row(app, "notes.folder.Projects")
        XCTAssertTrue(appears(projects), "folder not created")

        // New note via global Quick Add FAB: opens in Edit; FAB hides in NoteDetailView.
        XCTAssertFalse(app.buttons["notes.newNote"].exists, "Duplicate toolbar + still on Notes")
        XCTAssertTrue(app.buttons["quickAdd.button"].exists, "Quick Add FAB missing on Notes")
        app.buttons["quickAdd.button"].tap()
        let newNoteItem = app.buttons["quickAdd.newNote"]
        XCTAssertTrue(appears(newNoteItem), "New Note menu item missing")
        newNoteItem.tap()
        let title = app.textFields["note.title"]
        XCTAssertTrue(appears(title), "new note not pushed")
        XCTAssertFalse(app.buttons["quickAdd.button"].exists, "Quick Add FAB visible inside NoteDetailView")
        XCTAssertEqual(title.value as? String, "Untitled")
        title.clearAndType("Smoke note\n")
        let editor = textInput(app, "note.editor")
        XCTAssertTrue(appears(editor), "new note not in Edit")
        editor.tap()
        app.buttons["keyboard.checkbox"].tap()
        editor.typeText("Call Ana")
        XCTAssertEqual(editor.value as? String, "- [ ] Call Ana", "keyboard bar did not insert")
        // A suggestion replaces what was typed; the keyboard stays, so typing goes on behind the link.
        editor.typeText(" [[Week")
        let suggestion = app.buttons["suggestion.Weekly sync"]
        XCTAssertTrue(appears(suggestion), "no note suggested")
        XCTAssertLessThanOrEqual(
            suggestion.frame.maxY, app.buttons["keyboard.checkbox"].frame.minY + 1, "suggestions not above the bar")
        suggestion.tap()
        XCTAssertTrue(waitForAbsence(suggestion), "suggestions still shown after choosing")
        editor.typeText(" today")
        XCTAssertEqual(editor.value as? String, "- [ ] Call Ana [[Weekly sync]] today", "suggestion not inserted")
        app.buttons["keyboard.hide"].tap()
        goBack(app)
        let smoke = row(app, "notes.note.Smoke note")
        XCTAssertTrue(appears(smoke), "renamed note not in the tree")
        XCTAssertTrue(app.buttons["quickAdd.button"].exists, "Quick Add FAB did not return after Back")
        XCTAssertTrue(smoke.staticTexts["Call Ana [[Weekly sync]] today"].exists, "body not autosaved on Back")

        // Pin, move into Projects, duplicate, delete the copy.
        menu(app, smoke, "Pin")
        XCTAssertTrue(appears(smoke.images["Pinned"]), "pin failed")
        menu(app, smoke, "Move to folder…")
        app.buttons["move.target.Projects"].tap()
        XCTAssertTrue(waitForAbsence(smoke), "move did not leave the top level")
        projects.tap()
        XCTAssertTrue(appears(smoke), "note not in Projects")
        menu(app, smoke, "Duplicate")
        let copy = row(app, "notes.note.Smoke note (2)")
        XCTAssertTrue(appears(copy), "duplicate failed")
        menu(app, copy, "Delete")
        let confirmDelete = app.buttons["notes.confirmDelete"].firstMatch
        XCTAssertTrue(appears(confirmDelete), "no delete confirmation")
        confirmDelete.tap()
        XCTAssertTrue(waitForAbsence(copy), "delete failed")
        menu(app, projects, "Rename")
        XCTAssertTrue(appears(name))
        name.clearAndType("Work")
        app.alerts.firstMatch.buttons["Rename"].firstMatch.tap()
        XCTAssertTrue(appears(row(app, "notes.folder.Work")), "folder rename failed")

        // Edit mode: drag Meetings above Clients (siblings at the top level).
        app.buttons["notes.edit"].tap()
        let meetingsHandle = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Reorder' AND label CONTAINS 'Meetings'")
        ).firstMatch
        let clientsHandle = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Reorder' AND label CONTAINS 'Clients'")
        ).firstMatch
        XCTAssertTrue(appears(meetingsHandle), "no reorder handles")
        meetingsHandle.press(forDuration: 0.6, thenDragTo: clientsHandle)
        app.buttons["notes.edit"].tap()
        let meetings = row(app, "notes.folder.Meetings")
        XCTAssertTrue(appears(meetings))
        XCTAssertLessThan(meetings.frame.minY, row(app, "notes.folder.Clients").frame.minY, "reorder not saved")

        // Read view: title renders immediately as static Text; no segmented mode bar.
        redesign.tap()
        XCTAssertTrue(appears(element(app, "note.reader")), "note did not open in Read")
        let readTitle = app.staticTexts["note.title"]
        XCTAssertTrue(readTitle.exists, "read-mode note title not rendered as static text")
        XCTAssertEqual(readTitle.label, "Checkout redesign notes")
        XCTAssertFalse(app.segmentedControls["note.mode"].exists, "mode bar still rendered")
        XCTAssertFalse(app.segmentedControls["note.kind"].exists, "kind picker still rendered")
        XCTAssertFalse(app.buttons["note.format"].exists, "Format shown on Markdown note")
        XCTAssertFalse(app.buttons["note.minify"].exists, "Minify shown on Markdown note")
        XCTAssertTrue(element(app, "note.frontmatter").exists, "no frontmatter card")
        XCTAssertTrue(app.buttons["note.task.Review pull request"].exists, "no linked task chip")
        let checkbox = app.buttons["note.checkbox.1"]
        XCTAssertEqual(checkbox.value as? String, "unchecked")
        checkbox.tap()
        XCTAssertTrue(waitFor(checkbox, value: "checked"), "checkbox did not persist")
        // The last row on screen: the end of the note can't scroll above `scroll`'s margin.
        let backlink = app.buttons["note.backlink.Weekly sync"]
        XCTAssertTrue(appears(backlink), "no backlinks")
        if !backlink.isHittable { app.swipeUp() }
        backlink.tap()
        XCTAssertTrue(waitFor(readTitle, label: "Weekly sync"), "backlink did not open the note")
        // A calc row is one element: its expression, then its result. Tapping the result copies it.
        let rooms = element(app, "note.calc").descendants(matching: .any)["rooms = 9 * 1 380,50, 12\u{a0}424,50"]
        XCTAssertTrue(appears(rooms), "no calc result")
        scroll(app, to: rooms)
        XCTAssertNotEqual(rooms.value as? String, "Copied")
        rooms.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(waitFor(rooms, value: "Copied"), "copying a result was not confirmed")
        // Its expressions are one text: a selection runs over several rows, the blank one too, and
        // copies them without results. A tap elsewhere ends it.
        let total = element(app, "note.calc").descendants(matching: .any)["total = fixed + sum, 21\u{a0}090,54 ⚠"]
        let unselected = total.screenshot().pngRepresentation
        selectCalc(app, from: rooms, to: total)
        XCTAssertTrue(appears(app.menuItems["Copy"]), "no edit menu for the selection")
        app.menuItems["Copy"].tap()
        XCTAssertNotEqual(total.screenshot().pngRepresentation, unselected, "the last row isn't highlighted")
        readTitle.tap()
        // By its looks: UIKit leaves the hidden handles in the hierarchy.
        XCTAssertTrue(waitFor(total, toLookLike: unselected), "a tap elsewhere kept the selection")
        // An unresolved wikilink creates the note in the same folder and opens it in Edit.
        let retro = app.links["Retro ideas"]
        XCTAssertTrue(appears(retro), "no wikilink")
        retro.tap()
        XCTAssertTrue(waitFor(title, value: "Retro ideas"), "wikilink did not create the note")
        XCTAssertTrue(appears(editor), "new note not in Edit")
        editor.tap()
        editor.press(forDuration: 1)
        XCTAssertTrue(appears(app.menuItems["Paste"]), "nothing to paste")
        app.menuItems["Paste"].tap()
        let copied = """
            rooms = 9 * 1 380,50
            train = 2 * 9 * 245 kr
            dinner = (6 * 425 + 3 * 189) + 12% // menus and drinks, tip included
            fixed = sum

            venue = 4 500 + deposit
            snacks = 9 * 85
            total = fixed + sum
            """
        XCTAssertTrue(waitFor(editor, value: copied), "copied: \(editor.value ?? "")")
        goBack(app)
        XCTAssertTrue(waitFor(readTitle, label: "Weekly sync"), "Back did not reopen the linking note")
        goBack(app)
        XCTAssertTrue(waitFor(readTitle, label: "Checkout redesign notes"))

        // Edit and back to Read via the toolbar Edit/Done button, saving a rename on Done.
        let toggleMode = app.buttons["note.toggleMode"]
        XCTAssertEqual(toggleMode.label, "Edit")
        toggleMode.tap()
        XCTAssertTrue(appears(textInput(app, "note.editor")), "no Markdown editor")
        XCTAssertEqual(toggleMode.label, "Done")
        XCTAssertEqual(title.value as? String, "Checkout redesign notes")
        title.clearAndType("Checkout redesign v2")
        toggleMode.tap()
        XCTAssertTrue(appears(element(app, "note.reader")))
        XCTAssertTrue(waitFor(readTitle, label: "Checkout redesign v2"), "Done did not save title rename")
        XCTAssertEqual(toggleMode.label, "Edit")
        // Restore original title for the rest of the journey: opening New task from the `⋯` menu
        // saves it first, and the new task shows as a chip.
        toggleMode.tap()
        XCTAssertTrue(appears(title))
        title.clearAndType("Checkout redesign notes")
        app.buttons["note.menu"].tap()
        let newTask = app.buttons["note.newTask"]
        XCTAssertTrue(appears(newTask), "no New task… menu item")
        newTask.tap()
        let taskTitle = app.textFields["quickAdd.task.title"]
        XCTAssertTrue(appears(taskTitle), "New task sheet did not open")
        XCTAssertEqual(
            app.staticTexts["quickAdd.task.linkedNote"].label, "Linked to “Checkout redesign notes”")
        taskTitle.typeText("Email the draft")
        app.buttons["quickAdd.task.save"].tap()
        XCTAssertTrue(waitForAbsence(taskTitle), "New task sheet did not close")
        toggleMode.tap()
        XCTAssertTrue(waitFor(readTitle, label: "Checkout redesign notes"))
        let chip = app.buttons["note.task.Email the draft"]
        XCTAssertTrue(appears(chip), "new task not among the note's chips")

        // Link a task…: search, unlink the new task, link another; the sheet stays until Done.
        app.buttons["note.menu"].tap()
        app.buttons["note.linkTask"].tap()
        let linkedRow = app.buttons["linkTask.row.Email the draft"]
        XCTAssertTrue(appears(linkedRow), "picker did not open")
        XCTAssertTrue(linkedRow.isSelected, "linked task not ticked")
        let taskSearch = app.searchFields.firstMatch
        taskSearch.tap()
        taskSearch.typeText("e")
        linkedRow.tap()
        let dentistRow = app.buttons["linkTask.row.Book dentist"]
        dentistRow.tap()
        XCTAssertTrue(dentistRow.isSelected, "tapped task not ticked")
        XCTAssertFalse(linkedRow.isSelected, "unlinked task still ticked")
        app.buttons["linkTask.done"].tap()
        XCTAssertTrue(waitForAbsence(linkedRow), "picker did not close")
        XCTAssertTrue(appears(app.buttons["note.task.Book dentist"]), "linked task not among the chips")
        XCTAssertFalse(chip.exists, "unlinked task still among the chips")

        // Switch to JSON and back via the `⋯` toolbar menu.
        app.buttons["note.menu"].tap()
        let switchKind = app.buttons["note.switchKind"]
        XCTAssertTrue(appears(switchKind), "no Switch to JSON menu item")
        XCTAssertEqual(switchKind.label, "Switch to JSON")
        switchKind.tap()
        XCTAssertTrue(appears(textInput(app, "note.jsonEditor")), "switch to JSON failed")
        XCTAssertTrue(app.buttons["note.format"].exists, "Format missing on JSON note")
        XCTAssertFalse(app.buttons["note.toggleMode"].exists, "Edit/Done shown on JSON note")
        app.buttons["note.menu"].tap()
        XCTAssertTrue(appears(switchKind))
        XCTAssertTrue(app.buttons["note.newTask"].exists, "no New task… on a JSON note")
        XCTAssertTrue(app.buttons["note.linkTask"].exists, "no Link a task… on a JSON note")
        XCTAssertEqual(switchKind.label, "Switch to Markdown")
        switchKind.tap()
        XCTAssertTrue(appears(element(app, "note.reader")), "switch back to Markdown failed")

        // A #tag opens Search filtered to it.
        let tag = app.links["#northwind/checkout"]
        scroll(app, to: tag)
        tag.tap()
        XCTAssertTrue(appears(element(app, "screen.search")), "tag did not open Search")
        XCTAssertTrue(appears(app.buttons["search.hit.Checkout redesign notes"]), "tag filter shows no hit")

        // JSON: Format, then an edit that breaks it shows the lint banner.
        // Notes still has the note open (no tab bar there), so Back to the tree.
        tab(app, "tab.notes").tap()
        XCTAssertTrue(waitFor(readTitle, label: "Checkout redesign notes"), "Notes lost its open note")
        goBack(app)
        XCTAssertTrue(appears(webhook))
        webhook.tap()
        let json = textInput(app, "note.jsonEditor")
        XCTAssertTrue(appears(json), "no JSON editor")
        XCTAssertEqual(title.value as? String, "Webhook payload")
        app.buttons["note.format"].tap()
        XCTAssertTrue(
            wait(for: json, contains: "\n  \"event\": \"order.paid\""), "Format did not pretty-print")
        json.tap()
        json.typeText("x")
        let lint = element(app, "note.jsonError")
        XCTAssertTrue(appears(lint), "no lint banner")
        XCTAssertTrue(lint.label.contains("Invalid JSON: line"), lint.label)
    }

    /// Handover Save as note (and its duplicate error); Quick Add on every tab;
    /// the task row's linked note; Search (AC3): tag chips, note hits, task rows, empty state.
    func testSearchAndHandoverJourney() {
        let app = launchSample()
        XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30), "app did not launch")

        let save = app.buttons["handover.saveAsNote"]
        scroll(app, to: save)
        save.tap()
        let saved = app.buttons["handover.saved"]
        XCTAssertTrue(appears(saved), "handover not saved as a note")
        XCTAssertTrue(saved.label.contains("Handover 2026-11-10"), saved.label)
        save.tap()
        XCTAssertTrue(appears(element(app, "handover.saveError")), "duplicate handover note not refused")

        for name in ["today", "tasks", "notes", "settings", "search"] {
            open(app, tab: name)
            XCTAssertTrue(app.buttons["quickAdd.button"].exists, "Quick Add FAB missing on \(name)")
        }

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
        let field2 = app.searchFields.firstMatch
        field2.tap()
        field2.typeText("Handover 2026-11-10")
        XCTAssertTrue(appears(app.buttons["search.hit.Handover 2026-11-10"]), "saved handover note not indexed")
        field2.clearAndType("invoice")
        XCTAssertTrue(appears(element(app, "task.row.Send the invoice")), "no task hit")
        XCTAssertTrue(element(app, "search.tasks").exists)
        field2.clearAndType("checkout")
        XCTAssertTrue(appears(app.buttons["search.hit.Checkout redesign notes"]), "no note hit")
        XCTAssertTrue(element(app, "search.notes").exists, "no Notes section")
        field2.clearAndType("zzqqy")
        XCTAssertTrue(appears(element(app, "search.empty")), "no empty state")
        // The empty state's "Try a tag" chip replaces the query (the chip row above adds to it).
        element(app, "search.empty").buttons["search.tag.meeting"].tap()
        XCTAssertTrue(appears(app.buttons["search.hit.Weekly sync"]), "tag suggestion found nothing")
        app.buttons["search.hit.Weekly sync"].tap()
        XCTAssertTrue(waitFor(app.staticTexts["note.title"], label: "Weekly sync"), "hit did not open the note")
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

        let add = app.textFields["tasks.addField"]
        add.tap()
        add.typeText("Call Martin on Sunday")
        let hint = app.staticTexts["tasks.addHint"]
        XCTAssertTrue(appears(hint), "NLP live preview missing")
        XCTAssertTrue(wait(forLabel: hint, contains: "Sun 15 Nov"), hint.label)
        add.typeText("\n")
        let callMartin = app.buttons["task.complete.Call Martin"]
        scroll(app, to: callMartin)

        for _ in 0..<4 where !add.isHittable { app.swipeDown() }
        add.tap()
        add.typeText("Standup tomorrow at 9")
        XCTAssertTrue(wait(forLabel: hint, contains: "Tomorrow · 09:00"), hint.label)
        XCTAssertTrue(hint.label.contains("Reminder at due time"), hint.label)
        add.typeText("\n")
        let standup = app.buttons["task.complete.Standup"]
        scroll(app, to: standup)
        XCTAssertTrue(app.otherElements["task.reminder.Standup"].exists, "due-time reminder not created")

        for _ in 0..<4 where !add.isHittable { app.swipeDown() }
        add.tap()
        add.typeText("Buy milk")
        XCTAssertTrue(wait(forLabel: hint, contains: "No due date"), hint.label)
        add.typeText("\n")
        let milk = app.buttons["task.complete.Buy milk"]
        scroll(app, to: milk)
        XCTAssertTrue(app.staticTexts["tasks.group.none"].exists, "No date group missing")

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
        scroll(app, to: milk)
        milk.tap()
        XCTAssertTrue(appears(app.staticTexts["undo.message"]), "no Undo toast")
        XCTAssertEqual(app.staticTexts["undo.message"].label, "Completed “Buy milk”")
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

    /// A tree row (a `NavigationLink` note or a folder button).
    private func row(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.buttons[identifier]
    }

    /// Long-presses `row` and picks `item` from its context menu.
    private func menu(_ app: XCUIApplication, _ row: XCUIElement, _ item: String) {
        row.press(forDuration: 1.2)
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(appears(button), "no \(item) in the context menu")
        button.tap()
    }

    /// A short right drag on a list row to reveal its leading swipe action without triggering full swipe.
    private func revealLeadingSwipe(_ row: XCUIElement) {
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
    }

    private func wait(for element: XCUIElement, contains text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: Self.patience) == .completed
    }

    private func wait(forLabel element: XCUIElement, contains text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: Self.patience) == .completed
    }
}
