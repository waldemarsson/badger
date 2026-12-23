import XCTest

/// Opt-in screenshots (`-testPlan BadgerScreenshots`): every screen in Light and Dark on the sample
/// data (Notes and Search too), the empty states, the store-error recovery screen and iCloud Sync without an account.
final class VisualEvidenceUITests: ScreenshotUITestCase {
    func testScreensInLightAndDark() {
        // A launch argument, not XCUIDevice.appearance: the iOS 27.2 simulator applies a system
        // appearance change only after a reboot.
        for (offset, appearance) in ["light", "dark"].enumerated() {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            let number = { (step: Int) in String(format: "%02d", offset * 5 + step) }
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            shot(app, "\(number(1))-\(appearance)-today")
            open(app, tab: "tasks")
            shot(app, "\(number(2))-\(appearance)-tasks")
            let task = element(app, "task.row.Water the plants")
            scroll(app, to: task)
            task.tap()
            XCTAssertTrue(appears(element(app, "screen.taskDetail")))
            if appearance == "light" {
                let preset = app.buttons["detail.preset.60"]
                scroll(app, to: preset)
                preset.tap()
                XCTAssertTrue(appears(element(app, "detail.reminder")))
            }
            app.swipeUp()
            shot(app, "\(number(3))-\(appearance)-task-detail")
            app.buttons["detail.cancel"].tap()
            open(app, tab: "settings")
            XCTAssertTrue(appears(app.collectionViews["screen.settings"]))
            shot(app, "\(number(4))-\(appearance)-settings")
            open(app, tab: "notes")
            shot(app, "\(number(5))-\(appearance)-notes")
            app.terminate()
        }
    }

    /// Stage 3 in Light and Dark: Today's handover Save as note, the Notes tree, a note's Read view
    /// and backlinks, the plain Markdown editor with its keyboard bar, a JSON note with the lint
    /// banner, Search hits and the empty state.
    func testNotesAndSearchInLightAndDark() {
        for (offset, appearance) in ["light", "dark"].enumerated() {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            let number = { (step: Int) in String(30 + offset * 10 + step) }
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            let save = app.buttons["handover.saveAsNote"]
            scroll(app, to: save)
            save.tap()
            XCTAssertTrue(appears(app.buttons["handover.saved"]))
            shot(app, "\(number(0))-\(appearance)-today-handover-saved")

            open(app, tab: "notes")
            XCTAssertTrue(appears(app.buttons["notes.note.Webhook payload"]))
            shot(app, "\(number(2))-\(appearance)-notes-tree")

            app.buttons["notes.note.Checkout redesign notes"].tap()
            XCTAssertTrue(appears(element(app, "note.reader")))
            shot(app, "\(number(3))-\(appearance)-note-read")
            app.swipeUp()
            XCTAssertTrue(appears(app.buttons["note.backlink.Weekly sync"]))
            shot(app, "\(number(4))-\(appearance)-note-read-backlinks")

            app.buttons["note.toggleMode"].tap()
            let editor = textInput(app, "note.editor")
            XCTAssertTrue(appears(editor))
            editor.tap()
            XCTAssertTrue(appears(app.buttons["keyboard.checkbox"]))
            shot(app, "\(number(5))-\(appearance)-note-edit-markdown")
            app.buttons["keyboard.hide"].tap()
            goBack(app)

            app.buttons["notes.note.Webhook payload"].tap()
            let json = textInput(app, "note.jsonEditor")
            XCTAssertTrue(appears(json))
            app.buttons["note.format"].tap()
            json.tap()
            json.typeText(",")
            XCTAssertTrue(appears(element(app, "note.jsonError")))
            shot(app, "\(number(6))-\(appearance)-note-json-lint")
            goBack(app)

            open(app, tab: "search")
            let field = app.searchFields.firstMatch
            XCTAssertTrue(appears(field))
            field.tap()
            field.typeText("checkout")
            XCTAssertTrue(appears(app.buttons["search.hit.Checkout redesign notes"]))
            shot(app, "\(number(7))-\(appearance)-search-results")
            field.clearAndType("zzqqy")
            XCTAssertTrue(appears(element(app, "search.empty")))
            shot(app, "\(number(8))-\(appearance)-search-empty")
            app.terminate()
        }
    }

    /// SWF-134 evidence: a note's `⋯` menu, New task with the linked note, the Link a task picker
    /// (ticked, linked elsewhere, no match, no open tasks), the chips and the row on Tasks.
    func testNoteTasksInLight() { noteTasks("light") }
    func testNoteTasksInDark() { noteTasks("dark") }

    private func noteTasks(_ appearance: String) {
        let app = launchSample(extraArguments: ["-badger-appearance", appearance])
        open(app, tab: "notes")
        app.buttons["notes.folder.Meetings"].tap()
        app.buttons["notes.note.Weekly sync"].tap()
        XCTAssertTrue(appears(element(app, "note.reader")))
        app.buttons["note.menu"].tap()
        XCTAssertTrue(appears(app.buttons["note.newTask"]))
        shot(app, "ac1-\(appearance)-menu")
        app.buttons["note.newTask"].tap()
        let title = app.textFields["quickAdd.task.title"]
        XCTAssertTrue(appears(title))
        shot(app, "ac2-\(appearance)-new-task")
        title.typeText("Send the agenda")
        app.buttons["quickAdd.task.save"].tap()
        XCTAssertTrue(appears(app.buttons["note.task.Send the agenda"]))

        app.buttons["note.menu"].tap()
        app.buttons["note.linkTask"].tap()
        let row = app.buttons["linkTask.row.Send the agenda"]
        XCTAssertTrue(appears(row))
        shot(app, "ac3-\(appearance)-picker")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("zzqqy")
        XCTAssertTrue(appears(app.staticTexts["No tasks match “zzqqy”"]))
        shot(app, "ac8-\(appearance)-no-match")
        field.clearAndType("review")
        // Linked to Checkout redesign notes: the tap moves the link here.
        app.buttons["linkTask.row.Review pull request"].tap()
        shot(app, "ac4-\(appearance)-moved-while-searching")
        app.buttons["linkTask.done"].tap()
        XCTAssertTrue(appears(app.buttons["note.task.Review pull request"]))
        shot(app, "ac5-\(appearance)-chips")
        goBack(app)
        open(app, tab: "tasks")
        scroll(app, to: element(app, "task.row.Send the agenda"))
        shot(app, "ac5-\(appearance)-tasks-row")
        app.terminate()

        let empty = launch(extraArguments: [
            "-badger-seed-empty", "-badger-now", Self.now, "-badger-appearance", appearance,
        ])
        XCTAssertTrue(element(empty, "screen.today").waitForExistence(timeout: 30))
        empty.buttons["quickAdd.button"].tap()
        empty.buttons["quickAdd.newNote"].tap()
        XCTAssertTrue(appears(empty.buttons["note.menu"]))
        empty.buttons["note.menu"].tap()
        empty.buttons["note.linkTask"].tap()
        let newTask = empty.buttons["linkTask.newTask"]
        XCTAssertTrue(appears(newTask))
        shot(empty, "ac8-\(appearance)-no-open-tasks")
        newTask.tap()
        XCTAssertTrue(
            appears(empty.staticTexts["quickAdd.task.linkedNote"]), "New task… did not replace the picker")
        empty.terminate()
    }

    /// The sample calc block (sum, comment, blank line, long expression, error, ⚠) in Light, Dark and
    /// at an accessibility text size, then a copied result.
    func testCalcBlock() {
        let accessibilityText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        for (name, arguments) in [
            ("light", ["-badger-appearance", "light"]), ("dark", ["-badger-appearance", "dark"]),
            ("accessibility-text", ["-badger-appearance", "light"] + accessibilityText),
        ] {
            let app = launchSample(extraArguments: arguments)
            open(app, tab: "search")
            let field = app.searchFields.firstMatch
            XCTAssertTrue(appears(field))
            field.tap()
            field.typeText("Weekly")
            let hit = app.buttons["search.hit.Weekly sync"]
            XCTAssertTrue(appears(hit))
            hit.tap()
            let calc = element(app, "note.calc")
            XCTAssertTrue(appears(calc))
            if name == "accessibility-text" { app.swipeUp() }
            shot(app, "calc-\(name)")
            if name == "accessibility-text" { app.swipeUp() }
            let row = calc.descendants(matching: .any)["snacks = 9 * 85, 765"]
            scroll(app, to: row)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: name == "accessibility-text" ? 0.8 : 0.5)).tap()
            XCTAssertTrue(waitFor(row, value: "Copied"))
            shot(app, "calc-\(name)-copied")
            app.terminate()
        }
    }

    /// A calc block's selection over several lines, with its handles and edit menu, then without it: a
    /// tap on a result copies that and ends the selection.
    func testCalcSelection() {
        for appearance in ["light", "dark"] {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            open(app, tab: "search")
            let field = app.searchFields.firstMatch
            XCTAssertTrue(appears(field))
            field.tap()
            field.typeText("Weekly")
            let hit = app.buttons["search.hit.Weekly sync"]
            XCTAssertTrue(appears(hit))
            hit.tap()
            let calc = element(app, "note.calc")
            XCTAssertTrue(appears(calc))
            let rooms = calc.descendants(matching: .any)["rooms = 9 * 1 380,50, 12\u{a0}424,50"]
            let snacks = calc.descendants(matching: .any)["snacks = 9 * 85, 765"]
            scroll(app, to: snacks)
            selectCalc(app, from: rooms, to: snacks)
            XCTAssertTrue(appears(app.menuItems["Copy"]))
            shot(app, "calc-\(appearance)-selection")
            snacks.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            XCTAssertTrue(waitFor(snacks, value: "Copied"))
            shot(app, "calc-\(appearance)-selection-ended")
            app.terminate()
        }
    }

    /// The note editor's keys at both ends of the bar, and its note, tag and `Create “…”` suggestions.
    func testNoteEditorKeysAndSuggestionsInLightAndDark() {
        for appearance in ["light", "dark"] {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            open(app, tab: "notes")
            app.buttons["quickAdd.button"].tap()
            app.buttons["quickAdd.newNote"].tap()
            let editor = textInput(app, "note.editor")
            XCTAssertTrue(appears(editor))
            editor.tap()
            editor.typeText("Agenda for Thursday")
            shot(app, "ac1-\(appearance)-bar-start")
            for key in [
                "checkbox", "tag", "wikilink", "code", "bold", "italic", "heading", "list", "quote", "calc", "date",
                "hide",
            ] {
                let frame = app.buttons["keyboard.\(key)"].frame
                XCTAssertGreaterThanOrEqual(min(frame.width, frame.height).rounded(), 44, "\(key) is too small")
            }
            app.buttons["keyboard.bold"].swipeLeft()
            shot(app, "ac1-\(appearance)-bar-end")
            app.buttons["keyboard.list"].swipeRight()

            editor.typeText("\n[[We")
            XCTAssertTrue(appears(app.buttons["suggestion.Weekly sync"]))
            shot(app, "ac5-\(appearance)-notes")
            editor.typeText("dnesday plan")
            XCTAssertTrue(appears(app.buttons["suggestion.Create “Wednesday plan”"]))
            shot(app, "ac6-\(appearance)-create")
            app.buttons["suggestion.Create “Wednesday plan”"].tap()
            editor.typeText("\n")
            app.buttons["keyboard.tag"].tap()
            XCTAssertTrue(appears(app.buttons["suggestion.#meeting"]))
            shot(app, "ac7-\(appearance)-tags")
            app.terminate()
        }
    }

    /// Light: the reminders strip expanded, a task detail at 10 of 10 reminders, presets counted
    /// from an unsaved due date, and the Undo toast.
    func testStatesInLight() {
        let app = launchSample(extraArguments: ["-badger-appearance", "light"])
        open(app, tab: "tasks")
        app.buttons["reminders.more"].tap()
        XCTAssertTrue(appears(app.buttons["reminder.snooze.Review pull request"]))
        shot(app, "15-light-tasks-strip-expanded")

        let review = element(app, "task.row.Review pull request")
        scroll(app, to: review)
        // The title: the row's centre is its linked-note pill, which opens the note.
        review.staticTexts["Review pull request"].tap()
        XCTAssertTrue(appears(element(app, "screen.taskDetail")))
        for offset in [0, 60, 1440, 10080] {
            let preset = app.buttons["detail.preset.\(offset)"]
            scroll(app, to: preset)
            preset.tap()
        }
        let custom = app.buttons["detail.addCustomReminder"]
        for _ in 0..<4 {
            scroll(app, to: custom)
            custom.tap()
        }
        let full = element(app, "detail.remindersFull")
        XCTAssertTrue(appears(full), "10 of 10 note missing")
        scroll(app, to: full)
        shot(app, "16-light-task-detail-10-of-10")
        app.buttons["detail.cancel"].tap()

        // An undated task with its due date just turned on: presets count from it unsaved.
        let offsite = element(app, "task.row.Plan the offsite")
        scroll(app, to: offsite)
        offsite.tap()
        app.switches["detail.hasDue"].switches.firstMatch.tap()
        scroll(app, to: app.buttons["detail.preset.60"])
        shot(app, "17-light-unsaved-due-presets")
        app.buttons["detail.cancel"].tap()

        let dentist = app.buttons["task.complete.Book dentist"]
        scroll(app, to: dentist)
        dentist.tap()
        XCTAssertTrue(appears(app.buttons["undo.button"]))
        shot(app, "18-light-undo-toast")
        app.terminate()
    }

    func testEmptyErrorAndSyncUnavailableStates() {
        for appearance in ["light", "dark"] {
            var app = launch(extraArguments: [
                "-badger-seed-empty", "-badger-now", Self.now, "-badger-appearance", appearance,
            ])
            XCTAssertTrue(element(app, "today.tasks.empty").waitForExistence(timeout: 30))
            shot(app, "20-\(appearance)-empty-today")
            open(app, tab: "tasks")
            app.segmentedControls["tasks.scope"].buttons["Today"].tap()
            XCTAssertTrue(appears(app.buttons["tasks.showAll"]))
            shot(app, "21-\(appearance)-empty-tasks")
            app.terminate()

            app = launch(extraArguments: ["-badger-seed-store-error", "-badger-appearance", appearance])
            XCTAssertTrue(element(app, "screen.recovery").waitForExistence(timeout: 30))
            shot(app, "22-\(appearance)-store-error-recovery")
            app.terminate()

            // The real CloudKit transport: the simulator has no iCloud account.
            app = launchSample(extraArguments: ["-badger-appearance", appearance], sync: true)
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            open(app, tab: "settings")
            app.switches["settings.syncToggle"].switches.firstMatch.tap()
            XCTAssertTrue(element(app, "settings.syncProblem").waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["settings.copySyncError"].exists)
            shot(app, "23-\(appearance)-settings-icloud-unavailable")
            app.terminate()
        }
    }

    /// SWF-135 evidence: the daily notifications in Settings, off and on (allowing the permission
    /// prompt when iOS shows it). Fails when notifications were denied on this simulator.
    func testDailyNotificationsInLightAndDark() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        for appearance in ["light", "dark"] {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            open(app, tab: "settings")
            let reminder = app.switches["settings.handoverReminder"]
            app.swipeUp()
            XCTAssertTrue(appears(reminder))
            shot(app, "ac1-\(appearance)-settings-off")
            for name in ["morningDigest", "handoverReminder"] {
                app.switches["settings.\(name)"].switches.firstMatch.tap()
                let time = app.datePickers["settings.\(name).time"]
                if !time.waitForExistence(timeout: 5), allow.exists { allow.tap() }
                XCTAssertTrue(appears(time), "no time for \(name)")
            }
            app.swipeUp()
            shot(app, "ac1-\(appearance)-settings-on")
            app.terminate()
        }
    }

    /// SWF-147 evidence: lit phrases in both quick-add fields, before and after a tap, and in text
    /// longer than the field. The clock is the mockup's (Tuesday 22 December 2026).
    func testQuickAddHighlightsInLightAndDark() {
        let long = "ask the neighbour about the spare key before we leave on friday 15.00"
        for appearance in ["light", "dark"] {
            let app = launch(extraArguments: [
                "-badger-seed-empty", "-badger-now", "2026-12-22T10:00:00+13:00", "-badger-appearance", appearance,
            ])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            open(app, tab: "tasks")
            let add = app.textFields["tasks.addField"]
            add.tap()
            add.typeText("handla 27e")
            shot(app, "ac3-\(appearance)-tasks-recognised")
            add.clearAndType("fix version 10.15 fredag")
            tap("10.15", after: "fix version ", in: add)
            XCTAssertTrue(waitFor(add, value: "fix version \"10.15\" fredag"))
            shot(app, "ac3-\(appearance)-tasks-after-tap")
            add.clearAndType(long)
            shot(app, "ac3-\(appearance)-tasks-long")
            add.typeText("\n")

            app.buttons["quickAdd.button"].tap()
            app.buttons["quickAdd.newTask"].tap()
            let field = app.textFields["quickAdd.task.title"]
            XCTAssertTrue(appears(field))
            field.typeText("handla on the 27th 15.00")
            shot(app, "ac3-\(appearance)-sheet-recognised")
            field.clearAndType("fix version 10.15 fredag")
            tap("10.15", after: "fix version ", in: field)
            XCTAssertTrue(waitFor(field, value: "fix version \"10.15\" fredag"))
            app.switches["quickAdd.task.hasDue"].switches.firstMatch.tap()
            shot(app, "ac7-\(appearance)-sheet-date-cleared")
            // Last: clearing a field taps its right edge, which here is a lit phrase.
            field.clearAndType(long)
            shot(app, "ac3-\(appearance)-sheet-long")
            app.terminate()
        }
    }

    /// SWF-105 evidence: Quick Add FAB on Today/Tasks/Notes, Quick Add Task modal with NLP preview,
    /// inline NLP preview on Tasks, expanded Completed alignment, and FAB shifted above UndoToast.
    func testQuickAddAndCompletedAlignmentInLightAndDark() {
        for appearance in ["light", "dark"] {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            shot(app, "ac4-\(appearance)-today-fab")

            app.buttons["quickAdd.button"].tap()
            let newTask = app.buttons["quickAdd.newTask"]
            XCTAssertTrue(appears(newTask))
            newTask.tap()
            let title = app.textFields["quickAdd.task.title"]
            XCTAssertTrue(appears(title))
            title.typeText("Standup tomorrow at 9")
            XCTAssertTrue(appears(element(app, "quickAdd.task.preview")))
            shot(app, "ac4-\(appearance)-quick-add-modal")
            app.buttons["quickAdd.task.cancel"].tap()
            XCTAssertTrue(waitForAbsence(title))

            open(app, tab: "notes")
            XCTAssertTrue(appears(app.buttons["quickAdd.button"]))
            shot(app, "ac4-\(appearance)-notes-fab")

            open(app, tab: "tasks")
            XCTAssertTrue(appears(app.buttons["quickAdd.button"]))
            shot(app, "ac4-\(appearance)-tasks-fab")

            let add = app.textFields["tasks.addField"]
            add.tap()
            add.typeText("Call Martin on Sunday")
            XCTAssertTrue(appears(element(app, "tasks.addHint")))
            shot(app, "ac3-\(appearance)-tasks-nlp-preview")
            app.typeText("\n")
            let dentist = app.buttons["task.complete.Book dentist"]
            scroll(app, to: dentist)
            if appearance == "light" {
                dentist.tap()
                XCTAssertTrue(appears(app.buttons["undo.button"]))
                shot(app, "ac4-light-undo-toast-fab")
            }

            let completed = app.buttons["tasks.completed"]
            scroll(app, to: completed)
            completed.tap()
            XCTAssertTrue(appears(app.buttons["task.reopen.Renew passport"]))
            scroll(app, to: app.buttons["task.reopen.Renew passport"])
            shot(app, "ac1-\(appearance)-tasks-completed-aligned")
            app.terminate()
        }
    }

    /// SWF-109 evidence: 2-line ReminderStrip (with Reschedule on overdue and omitted on early/custom
    /// non-overdue), overdue row trailing calendar menu, and snoozed overdue row + ` · snoozed` detail.
    func testSnoozeAndQuickRescheduleInLightAndDark() {
        for appearance in ["light", "dark"] {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            shot(app, "ac3-\(appearance)-today-strip-and-overdue")

            open(app, tab: "tasks")
            app.buttons["reminders.more"].tap()
            XCTAssertTrue(appears(app.buttons["reminder.snooze.Review pull request"]))
            shot(app, "ac3-\(appearance)-tasks-strip-expanded")

            let rowReschedule = app.buttons["task.reschedule.Send the invoice"]
            scroll(app, to: rowReschedule)
            rowReschedule.tap()
            let oneHour = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '+1 hour'")).firstMatch
            XCTAssertTrue(appears(oneHour))
            shot(app, "ac4-\(appearance)-overdue-reschedule-menu")
            oneHour.tap()
            app.terminate()

            // Fresh launch: snooze overdue "Send the invoice" to show relaxed circle + red date + detail.
            let snoozedApp = launchSample(extraArguments: ["-badger-appearance", appearance])
            XCTAssertTrue(element(snoozedApp, "screen.today").waitForExistence(timeout: 30))
            let snooze = snoozedApp.buttons["reminder.snooze.Send the invoice"]
            XCTAssertTrue(appears(snooze))
            snooze.tap()
            snoozedApp.buttons["1 hour"].tap()
            XCTAssertTrue(waitForAbsence(snooze))
            open(snoozedApp, tab: "tasks")
            let invoiceRow = element(snoozedApp, "task.row.Send the invoice")
            scroll(snoozedApp, to: invoiceRow)
            shot(snoozedApp, "ac4-\(appearance)-tasks-overdue-snoozed")
            invoiceRow.staticTexts["Send the invoice"].tap()
            XCTAssertTrue(appears(element(snoozedApp, "detail.reminder")))
            shot(snoozedApp, "ac4-\(appearance)-detail-snoozed")
            snoozedApp.terminate()
        }
    }

    /// SWF-124 evidence: the sync icon and popover in each state, Settings, and sync off.
    func testSyncStatusInLightAndDark() {
        for appearance in ["light", "dark"] {
            for state in ["synced", "offline", "attention", "first"] {
                let app = launchSample(extraArguments: [
                    "-badger-appearance", appearance, "-badger-sync-state", state,
                ])
                XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
                let indicator = app.buttons["sync.indicator"]
                XCTAssertTrue(appears(indicator))
                shot(app, "sync-\(appearance)-\(state)-today")
                indicator.tap()
                XCTAssertTrue(appears(app.staticTexts["sync.title"]))
                shot(app, "sync-\(appearance)-\(state)-popover")
                if state == "offline" || state == "attention" {
                    app.buttons["sync.openSettings"].tap()
                    XCTAssertTrue(appears(element(app, "screen.settings")))
                    scroll(app, to: app.buttons["settings.syncNow"])
                    shot(app, "sync-\(appearance)-\(state)-settings")
                }
                app.terminate()
            }

            // The real clock, so the icon changes once the changes have waited 10 s.
            let app = launch(extraArguments: [
                "-badger-seed-sample", "-badger-appearance", appearance, "-badger-sync-state", "waiting",
            ])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            let indicator = app.buttons["sync.indicator"]
            XCTAssertTrue(appears(indicator))
            XCTAssertTrue(
                waitFor(indicator, label: "iCloud Sync: Changes waiting, 3 changes waiting"), indicator.label)
            shot(app, "sync-\(appearance)-waiting-today")
            open(app, tab: "tasks")
            XCTAssertTrue(appears(indicator))
            shot(app, "sync-\(appearance)-waiting-tasks")
            open(app, tab: "notes")
            XCTAssertTrue(appears(indicator))
            shot(app, "sync-\(appearance)-waiting-notes")
            indicator.tap()
            XCTAssertTrue(appears(app.staticTexts["sync.title"]))
            shot(app, "sync-\(appearance)-waiting-popover")
            app.terminate()
        }

        let off = launchSample()
        XCTAssertTrue(element(off, "screen.today").waitForExistence(timeout: 30))
        XCTAssertFalse(off.buttons["sync.indicator"].exists)
        shot(off, "sync-off-today")
        off.terminate()
    }

    /// SWF-126 evidence: leading Complete swipe action revealed on Today and Tasks in Light and Dark.
    func testCompleteSwipeInLightAndDark() {
        for appearance in ["light", "dark"] {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            let todayRow = element(app, "task.row.Send the invoice")
            todayRow.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
                .press(
                    forDuration: 0.05,
                    thenDragTo: todayRow.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
            XCTAssertTrue(appears(app.buttons["Complete"]), "leading Complete action missing on Today")
            shot(app, "ac1-\(appearance)-today-complete-swipe")

            open(app, tab: "tasks")
            let tasksRow = element(app, "task.row.Standup notes")
            scroll(app, to: tasksRow)
            tasksRow.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
                .press(
                    forDuration: 0.05,
                    thenDragTo: tasksRow.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
            XCTAssertTrue(appears(app.buttons["Complete"]), "leading Complete action missing on Tasks")
            shot(app, "ac1-\(appearance)-tasks-complete-swipe")
            app.terminate()
        }
    }
}
