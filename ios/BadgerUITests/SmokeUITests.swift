import XCTest

/// PR smoke journeys (in `BadgerCI`). Each test is one cold launch; logic is covered in `BadgerCore`.
final class SmokeUITests: LocalUITestCase {
    /// Today (reminders strip, complete + Undo, quick add, handover checkboxes, history, dismiss,
    /// autosaved handover, Hours), Settings pushed from Today's gear (theme, daily target validation,
    /// iCloud Sync off, notification status), then More › Settings.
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
        let copySyncError = app.buttons["settings.copySyncError"]
        XCTAssertTrue(copySyncError.exists, "no Copy button for sync error")
        copySyncError.tap()
        XCTAssertTrue(waitFor(copySyncError, label: "Copied"), "Copy button did not confirm copy")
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
    }

    /// Notes (AC1): the tree in Mac order, expand/collapse, new folder and note, rename, pin, move,
    /// duplicate, delete, reorder; the note (AC2): Read view checkboxes, task chip, backlinks,
    /// wikilinks (existing and new), Edit with the keyboard bar, autosave on Back, JSON Format and
    /// lint, and a `#tag` opening Search.
    func testNotesJourney() {
        let app = launchSample()
        open(app, tab: "notes")
        XCTAssertTrue(app.buttons["toolbar.scratchpad"].exists, "no Scratchpad on Notes")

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

        // New note: opens in Edit; title and body autosave on Back.
        app.buttons["notes.newNote"].tap()
        let title = app.textFields["note.title"]
        XCTAssertTrue(appears(title), "new note not pushed")
        XCTAssertEqual(title.value as? String, "Untitled")
        title.clearAndType("Smoke note\n")
        let editor = textInput(app, "note.editor")
        XCTAssertTrue(appears(editor), "new note not in Edit")
        editor.tap()
        app.buttons["keyboard.checkbox"].tap()
        editor.typeText("Call Ana")
        XCTAssertEqual(editor.value as? String, "- [ ] Call Ana", "keyboard bar did not insert")
        app.buttons["keyboard.hide"].tap()
        goBack(app)
        let smoke = row(app, "notes.note.Smoke note")
        XCTAssertTrue(appears(smoke), "renamed note not in the tree")
        XCTAssertTrue(smoke.staticTexts["Call Ana"].exists, "body not autosaved on Back")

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
        app.buttons["notes.confirmDelete"].firstMatch.tap()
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
        // An unresolved wikilink creates the note in the same folder and opens it in Edit.
        let retro = app.links["Retro ideas"]
        XCTAssertTrue(appears(retro), "no wikilink")
        retro.tap()
        XCTAssertTrue(waitFor(title, value: "Retro ideas"), "wikilink did not create the note")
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
        // Restore original title for the rest of the journey.
        toggleMode.tap()
        XCTAssertTrue(appears(title))
        title.clearAndType("Checkout redesign notes")
        toggleMode.tap()
        XCTAssertTrue(waitFor(readTitle, label: "Checkout redesign notes"))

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

    /// Scratchpad on every tab (AC4): clear, type, persist across dismiss, JSON + Format, Copy, a
    /// taken title kept the text, Save as note; Handover Save as note (and its duplicate error);
    /// the task row's linked note; Search (AC3): tag chips, note hits, task rows, empty state.
    func testSearchAndScratchpadJourney() {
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

        for name in ["today", "tasks", "more", "search", "notes"] {
            open(app, tab: name)
            XCTAssertTrue(appears(app.buttons["toolbar.scratchpad"]), "no Scratchpad on \(name)")
        }

        // Clear the seeded pad, type, dismiss, reopen from another tab.
        open(app, tab: "tasks")
        app.buttons["toolbar.scratchpad"].tap()
        let pad = textInput(app, "scratchpad.editor")
        XCTAssertTrue(appears(pad), "no scratchpad sheet")
        app.buttons["scratchpad.clear"].tap()
        app.buttons["scratchpad.confirmClear"].firstMatch.tap()
        XCTAssertTrue(waitFor(pad, value: ""), "clear failed")
        pad.tap()
        pad.typeText("Draft idea")
        app.buttons["scratchpad.done"].tap()
        XCTAssertTrue(waitForAbsence(pad))
        open(app, tab: "more")
        app.buttons["toolbar.scratchpad"].tap()
        XCTAssertTrue(appears(pad))
        XCTAssertEqual(pad.value as? String, "Draft idea", "scratchpad not kept across dismiss")

        // JSON: Format, Copy, a taken title keeps the text, then Save as note.
        app.segmentedControls["scratchpad.kind"].buttons["JSON"].tap()
        let json = textInput(app, "scratchpad.jsonEditor")
        XCTAssertTrue(appears(json), "no JSON editor")
        app.buttons["scratchpad.clear"].tap()
        app.buttons["scratchpad.confirmClear"].firstMatch.tap()
        json.tap()
        json.typeText("{\"a\":1}")
        app.buttons["scratchpad.format"].tap()
        XCTAssertTrue(wait(for: json, contains: "\n  \"a\": 1\n"), "Format did not pretty-print")
        app.buttons["scratchpad.copy"].tap()
        XCTAssertTrue(waitFor(app.buttons["scratchpad.copy"], label: "Copied"))
        app.buttons["scratchpad.saveAsNote"].tap()
        let field = app.alerts.firstMatch.textFields.firstMatch
        XCTAssertTrue(appears(field))
        field.typeText("Reading list")
        app.alerts.firstMatch.buttons["Save"].firstMatch.tap()
        let error = element(app, "scratchpad.jsonError")
        XCTAssertTrue(appears(error), "taken title not refused")
        XCTAssertTrue(error.label.contains("already exists"), error.label)
        XCTAssertTrue(json.exists && (json.value as? String ?? "").contains("\"a\": 1"), "text lost")
        app.buttons["scratchpad.saveAsNote"].tap()
        XCTAssertTrue(appears(field))
        field.typeText("Pad JSON")
        app.alerts.firstMatch.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(waitFor(app.textFields["note.title"], value: "Pad JSON"), "saved note not opened")
        goBack(app)
        open(app, tab: "today")
        app.buttons["toolbar.scratchpad"].tap()
        XCTAssertTrue(appears(json), "pad lost its JSON kind")
        XCTAssertEqual(json.value as? String ?? "", "", "pad not emptied by Save as note")
        app.buttons["scratchpad.done"].tap()
        XCTAssertTrue(waitForAbsence(json))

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
        field2.typeText("Pad JSON")
        XCTAssertTrue(appears(app.buttons["search.hit.Pad JSON"]), "saved scratchpad note not indexed")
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

    private func wait(for element: XCUIElement, contains text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: Self.patience) == .completed
    }
}
