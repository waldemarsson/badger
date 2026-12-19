import XCTest

/// Opt-in screenshots (`-testPlan BadgerScreenshots`): every screen in Light and Dark on the sample
/// data (Notes, Search and the Scratchpad too), the empty states, the store-error recovery screen and iCloud Sync without an account.
final class VisualEvidenceUITests: ScreenshotUITestCase {
    func testScreensInLightAndDark() {
        // A launch argument, not XCUIDevice.appearance: the iOS 27.2 simulator applies a system
        // appearance change only after a reboot.
        for (offset, appearance) in ["light", "dark"].enumerated() {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            let number = { (step: Int) in String(format: "%02d", offset * 7 + step) }
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            shot(app, "\(number(1))-\(appearance)-today")
            let hours = app.staticTexts["today.hours.target"]
            scroll(app, to: hours)
            shot(app, "\(number(2))-\(appearance)-today-hours")
            open(app, tab: "tasks")
            shot(app, "\(number(3))-\(appearance)-tasks")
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
            shot(app, "\(number(4))-\(appearance)-task-detail")
            app.buttons["detail.cancel"].tap()
            open(app, tab: "more")
            shot(app, "\(number(5))-\(appearance)-more")
            app.buttons["more.settings"].tap()
            XCTAssertTrue(appears(app.collectionViews["screen.settings"]))
            shot(app, "\(number(6))-\(appearance)-settings")
            open(app, tab: "notes")
            shot(app, "\(number(7))-\(appearance)-notes")
            app.terminate()
        }
    }

    /// Stage 3 in Light and Dark: Today's handover Save as note, the Scratchpad, the Notes tree, a
    /// note's Read view and backlinks, the plain Markdown editor with its keyboard bar, a JSON note
    /// with the lint banner, Search hits and the empty state.
    func testNotesSearchAndScratchpadInLightAndDark() {
        for (offset, appearance) in ["light", "dark"].enumerated() {
            let app = launchSample(extraArguments: ["-badger-appearance", appearance])
            let number = { (step: Int) in String(30 + offset * 10 + step) }
            XCTAssertTrue(element(app, "screen.today").waitForExistence(timeout: 30))
            let save = app.buttons["handover.saveAsNote"]
            scroll(app, to: save)
            save.tap()
            XCTAssertTrue(appears(app.buttons["handover.saved"]))
            shot(app, "\(number(0))-\(appearance)-today-handover-saved")

            app.swipeDown()
            app.buttons["toolbar.scratchpad"].tap()
            XCTAssertTrue(appears(element(app, "screen.scratchpad")))
            shot(app, "\(number(1))-\(appearance)-scratchpad")
            app.buttons["scratchpad.done"].tap()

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
            openSettingsFromToday(app)
            app.switches["settings.syncToggle"].switches.firstMatch.tap()
            XCTAssertTrue(element(app, "settings.syncProblem").waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["settings.copySyncError"].exists)
            shot(app, "23-\(appearance)-settings-icloud-unavailable")
            app.terminate()
        }
    }
}
