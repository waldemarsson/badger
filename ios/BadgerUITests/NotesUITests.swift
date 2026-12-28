import XCTest

/// Notes: the tree, and a note in Read, Edit and JSON.
final class NotesUITests: LocalUITestCase {
    /// The tree in Mac order, expand/collapse, new folder, folder rename and reorder.
    func testTree() {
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
    }

    /// A new note through Quick Add (keyboard bar, a suggested link, autosave on Back), then pin, move,
    /// duplicate and delete from its menu.
    func testNewNoteAndItsMenu() {
        let app = launchSample()
        open(app, tab: "notes")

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

        // Pin, move into Meetings, duplicate, delete the copy.
        menu(app, smoke, "Pin")
        XCTAssertTrue(appears(smoke.images["Pinned"]), "pin failed")
        menu(app, smoke, "Move to folder…")
        app.buttons["move.target.Meetings"].tap()
        XCTAssertTrue(waitForAbsence(smoke), "move did not leave the top level")
        row(app, "notes.folder.Meetings").tap()
        XCTAssertTrue(appears(smoke), "note not in Meetings")
        menu(app, smoke, "Duplicate")
        let copy = row(app, "notes.note.Smoke note (2)")
        XCTAssertTrue(appears(copy), "duplicate failed")
        menu(app, copy, "Delete")
        let confirmDelete = app.buttons["notes.confirmDelete"].firstMatch
        XCTAssertTrue(appears(confirmDelete), "no delete confirmation")
        confirmDelete.tap()
        XCTAssertTrue(waitForAbsence(copy), "delete failed")
    }

    /// Read view: checkbox, backlink, calc results and selection, and a wikilink that creates its note.
    func testReadView() {
        let app = launchSample()
        open(app, tab: "notes")
        row(app, "notes.note.Checkout redesign notes").tap()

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
        let title = app.textFields["note.title"]
        let editor = textInput(app, "note.editor")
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
    }

    /// Edit with a rename, a new and a linked task, switching to JSON and back, and a `#tag` opening Search.
    func testEditView() {
        let app = launchSample()
        open(app, tab: "notes")
        row(app, "notes.note.Checkout redesign notes").tap()
        XCTAssertTrue(appears(element(app, "note.reader")), "note did not open in Read")
        let readTitle = app.staticTexts["note.title"]

        // Edit and back to Read via the toolbar Edit/Done button, saving a rename on Done.
        let toggleMode = app.buttons["note.toggleMode"]
        XCTAssertEqual(toggleMode.label, "Edit")
        toggleMode.tap()
        XCTAssertTrue(appears(textInput(app, "note.editor")), "no Markdown editor")
        XCTAssertEqual(toggleMode.label, "Done")
        let title = app.textFields["note.title"]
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

        // Notes still has the note open (no tab bar there), so Back to the tree.
        tab(app, "Notes").tap()
        XCTAssertTrue(waitFor(readTitle, label: "Checkout redesign notes"), "Notes lost its open note")
        goBack(app)
        XCTAssertTrue(appears(row(app, "notes.note.Webhook payload")), "Back did not show the tree")
    }

    /// Format and its undo, then an edit that breaks the JSON shows the lint banner.
    func testJSONNote() {
        let app = launchSample()
        open(app, tab: "notes")
        row(app, "notes.note.Webhook payload").tap()

        let json = textInput(app, "note.jsonEditor")
        XCTAssertTrue(appears(json), "no JSON editor")
        XCTAssertEqual(app.textFields["note.title"].value as? String, "Webhook payload")
        app.buttons["note.format"].tap()
        XCTAssertTrue(
            wait(for: json, contains: "\n  \"event\": \"order.paid\""), "Format did not pretty-print")
        // Nothing has focus yet: undo must reach the editor anyway.
        shake()
        let undo = app.alerts.buttons["Undo"]
        XCTAssertTrue(appears(undo), "shake offers no undo")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Format opened the keyboard")
        undo.tap()
        dismissUndoTip(app)
        XCTAssertTrue(wait(for: json, contains: "{\"event\":\"order.paid\""), "undo did not bring back the text")
        app.buttons["note.format"].tap()
        XCTAssertTrue(wait(for: json, contains: "\n  \"event\""), "Format did not work again after undo")
        json.tap()
        json.typeText("x")
        let lint = element(app, "note.jsonError")
        XCTAssertTrue(appears(lint), "no lint banner")
        XCTAssertTrue(lint.label.contains("Invalid JSON: line"), lint.label)
    }
}
