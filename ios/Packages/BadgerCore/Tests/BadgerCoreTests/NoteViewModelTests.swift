import BadgerCloudKit
import Foundation
import Testing

@testable import BadgerCore

/// Notes, note editor, search and scratchpad view models. Now is Wednesday 2026-11-11 10:00.
@MainActor
struct NoteViewModelTests {
    private func make(seed: LaunchConfig.Seed? = nil) async throws -> AppStore {
        let database = try BadgerDatabase.inMemory()
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")), openDatabase: { database },
            transport: FakeCloudKitTransport(server: FakeCloudKitServer()), seed: seed)
        await store.bootstrap()
        #expect(store.phase == .ready)
        return store
    }

    private func services(_ store: AppStore) throws -> AppServices { try #require(store.services) }

    private func open(_ store: AppStore, _ note: Note) async throws -> NoteEditorViewModel {
        try #require(await store.openNote(id: note.id, mode: .edit))
    }

    // MARK: Sample data

    @Test func sampleSeedAddsNotesFoldersALinkedTaskAndScratchpad() async throws {
        let store = try await make(seed: .sample)
        let notes = try #require(store.notes)
        #expect(
            notes.folders.map { notes.folderPath($0.id).joined(separator: " / ") } == [
                "Clients", "Clients / Northwind", "Meetings",
            ])
        func noteRow(_ title: String) -> String {
            "note-\(notes.notes.first { $0.title == title }?.id ?? -1)"
        }
        let folderRows = notes.folders.map { "folder-\($0.id)" }
        #expect(
            notes.rows.map(\.id) == [
                noteRow("Reading list"), folderRows[0], noteRow("Northwind contacts"), folderRows[1],
                noteRow("Checkout redesign notes"), noteRow("Webhook payload"), folderRows[2],
            ])
        let redesign = try #require(notes.notes.first { $0.title == "Checkout redesign notes" })
        #expect(redesign.pinned)
        #expect(notes.notes.first { $0.title == "Webhook payload" }?.kind == .json)

        let tasks = try #require(store.tasks)
        let review = try #require(tasks.all.first { $0.title == "Review pull request" })
        #expect(tasks.linkedNoteTitle(review) == "Checkout redesign notes")
        #expect(store.today?.linkedNoteTitle(review) == "Checkout redesign notes")
        #expect(TaskLists.rowMeta(review, in: nil, now: tasks.now).linkedNote)

        let editor = try #require(await store.openNote(id: redesign.id))
        #expect(editor.mode == .read)
        #expect(editor.backlinks.map(\.title).sorted() == ["Northwind contacts", "Weekly sync"])
        #expect(editor.linkedTasks.map(\.title) == ["Review pull request"])
        let blocks = editor.document.blocks
        #expect(blocks.contains { if case .code(language: "sql", _) = $0 { true } else { false } })
        #expect(blocks.contains { if case .frontmatter = $0 { true } else { false } })

        let search = try #require(store.search)
        #expect(search.tags.contains("northwind/checkout"))
        search.query = "#northwind"
        #expect(Set(search.hits.map(\.note.title)) == ["Checkout redesign notes", "Northwind contacts"])
        #expect(store.scratchpad?.text.hasPrefix("Call Northwind back") == true)
    }

    @Test func storeOpenFailureClearsTheNotesScreens() async throws {
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")),
            openDatabase: { throw StoreError.cannotOpen(path: "badger.db", reason: "test") })
        await store.bootstrap()
        #expect(store.notes == nil && store.search == nil && store.scratchpad == nil && store.editor == nil)
    }

    // MARK: Notes tree

    @Test func createInAFolderExpandsItAndDeletingTheFolderMovesItsNotesUp() async throws {
        let store = try await make()
        let notes = try #require(store.notes)
        #expect(notes.isEmpty)
        let folder = try #require(await notes.createFolder(named: "Work"))
        let note = try #require(await notes.createNote(in: folder.id))
        #expect(note.title == "Untitled")
        #expect(notes.expanded == [folder.id])
        #expect(notes.rows.map(\.depth) == [0, 1])

        notes.toggleExpanded(folder)
        #expect(notes.rows.map(\.id) == ["folder-\(folder.id)"])
        #expect(try services(store).folders.expandedFolderIds().isEmpty)

        #expect(await notes.createFolder(named: "work") == nil)
        #expect(notes.errorMessage == "A folder named \"work\" already exists here")

        await notes.deleteFolder(folder)
        #expect(notes.errorMessage == nil)
        #expect(notes.folders.isEmpty)
        #expect(notes.notes.map(\.folderId) == [nil])
    }

    @Test func pinAndDuplicateReorderTheTree() async throws {
        let store = try await make()
        let notes = try #require(store.notes)
        let first = try #require(await notes.createNote())
        let second = try #require(await notes.createNote())
        #expect(second.title == "Untitled 2")
        let firstSummary = try #require(notes.notes.first { $0.id == first.id })
        let unpinnedOrder = notes.notes.map(\.id)
        await notes.setPinned(firstSummary, true)
        #expect(notes.notes.map(\.id) == [first.id, second.id])
        #expect(unpinnedOrder != notes.notes.map(\.id))
        let copy = try #require(await notes.duplicate(firstSummary))
        #expect(copy.title == "Untitled (2)")
        await notes.delete(try #require(notes.notes.first { $0.id == copy.id }))
        #expect(notes.notes.count == 2)
    }

    // MARK: Note editor

    @Test func editsSaveAfterThePauseOrOnFlush() async throws {
        let store = try await make()
        let services = try services(store)
        let editor = try await open(store, try services.notes.createTitled("Draft"))
        editor.autosave.delay = .seconds(60)
        editor.text = "one"
        #expect(editor.isDirty)
        #expect(try services.notes.note(id: editor.note.id).body == "")
        await editor.flush()
        #expect(!editor.isDirty)
        #expect(try services.notes.note(id: editor.note.id).body == "one")

        editor.autosave.delay = .milliseconds(1)
        editor.text = "two"
        await editor.autosave.pending?.value
        #expect(try services.notes.note(id: editor.note.id).body == "two")
        #expect(!editor.isDirty)
    }

    @Test func refreshKeepsUnsavedEditsButShowsOtherChangesWhenClean() async throws {
        let store = try await make()
        let services = try services(store)
        let editor = try await open(store, try services.notes.createTitled("Shared", body: "base"))
        editor.autosave.delay = .seconds(60)

        try services.notes.updateBody(id: editor.note.id, "from sync")
        await store.refresh()
        #expect(editor.text == "from sync" && !editor.isDirty)
        #expect(editor.autosave.pending == nil)

        editor.text = "mine"
        try services.notes.updateBody(id: editor.note.id, "from sync again")
        await store.refresh()
        #expect(editor.text == "mine" && editor.isDirty)
        await store.flushEdits()
        #expect(try services.notes.note(id: editor.note.id).body == "mine")
    }

    @Test func closeNoteSavesAndOpeningAMissingNoteFails() async throws {
        let store = try await make()
        let services = try services(store)
        let note = try services.notes.createTitled("Closing")
        let editor = try await open(store, note)
        editor.autosave.delay = .seconds(60)
        editor.text = "saved on close"
        await store.closeNote()
        #expect(store.editor == nil)
        #expect(try services.notes.note(id: note.id).body == "saved on close")
        #expect(await store.openNote(id: 999) == nil)
    }

    @Test func jsonFormatMinifyLintAndKindSwitch() async throws {
        let store = try await make()
        let services = try services(store)
        let editor = try await open(store, try services.notes.createTitled("Payload"))
        editor.autosave.delay = .seconds(60)
        editor.text = #"{"a":1.0,"b":[]}"#
        #expect(editor.jsonError == nil)  // Markdown is never linted.
        await editor.setKind(.json)
        #expect(editor.kind == .json && !editor.isDirty)
        #expect(try services.notes.note(id: editor.note.id).body == #"{"a":1.0,"b":[]}"#)

        editor.format()
        #expect(editor.text == "{\n  \"a\": 1.0,\n  \"b\": []\n}")
        editor.minify()
        #expect(editor.text == #"{"a":1.0,"b":[]}"#)

        editor.text = "{\n  \"a\": }"
        #expect(editor.jsonError?.message == "Invalid JSON: line 2, col 8")
        editor.format()
        #expect(editor.errorMessage == "Invalid JSON: line 2, col 8")
        #expect(editor.text == "{\n  \"a\": }")
    }

    @Test func checkboxToggleSavesPendingTextFirst() async throws {
        let store = try await make()
        let services = try services(store)
        let editor = try await open(store, try services.notes.createTitled("List", body: "- [ ] a"))
        editor.autosave.delay = .seconds(60)
        editor.text = "- [ ] a\n- [ ] b"
        await editor.toggleCheckbox(1)
        #expect(editor.text == "- [ ] a\n- [x] b" && !editor.isDirty)
        #expect(try services.notes.note(id: editor.note.id).body == "- [ ] a\n- [x] b")
        await editor.toggleCheckbox(5)
        #expect(editor.errorMessage == "Checkbox not found")
    }

    @Test func followingAWikilinkResolvesTitlesAndAliasesOrCreatesInTheSameFolder() async throws {
        let store = try await make()
        let services = try services(store)
        let folder = try services.folders.create(name: "Work")
        let target = try services.notes.createTitled("Target", body: "---\naliases: Goal\n---\n")
        let editor = try await open(
            store, try services.notes.createTitled("Source", folderId: folder.id, body: "[[goal]] [[New idea]]"))
        #expect(await editor.follow(wikilink: "target")?.id == target.id)
        #expect(await editor.follow(wikilink: "goal")?.id == target.id)
        let created = try #require(await editor.follow(wikilink: " New idea "))
        #expect(created.title == "New idea" && created.folderId == folder.id)
        #expect(await editor.follow(wikilink: "a|b") == nil)
        #expect(editor.errorMessage == "Title can't contain [ ] | # or `")
    }

    @Test func renameRewritesLinksAndReloadsBacklinks() async throws {
        let store = try await make()
        let services = try services(store)
        let target = try services.notes.createTitled("Old")
        let linking = try services.notes.createTitled("Linking", body: "See [[old|it]]")
        let editor = try await open(store, target)
        #expect(editor.backlinks.map(\.id) == [linking.id])
        #expect(await editor.rename(to: "New"))
        #expect(editor.note.title == "New")
        #expect(try services.notes.note(id: linking.id).body == "See [[New|it]]")
        #expect(editor.backlinks.map(\.id) == [linking.id])
        #expect(await editor.rename(to: "Linking") == false)
        #expect(editor.errorMessage == "A note named \"Linking\" already exists")
    }

    @Test func deletingTheOpenNoteMarksItMissing() async throws {
        let store = try await make()
        let services = try services(store)
        let editor = try await open(store, try services.notes.createTitled("Gone"))
        await editor.delete()
        #expect(editor.isMissing)
        #expect(try services.notes.listSummaries().isEmpty)

        let other = try await open(store, try services.notes.createTitled("Remote gone"))
        try services.notes.delete(id: other.note.id)
        await store.refresh()
        #expect(other.isMissing)
    }

    // MARK: Search

    @Test func searchFindsNotesAndOpenTasksAndTogglesTagChips() async throws {
        let store = try await make()
        let services = try services(store)
        try services.notes.createTitled("Invoice template", body: "Net 30 #billing")
        try services.notes.createTitled("Ideas", body: "Send the invoice early #billing/later")
        try services.tasks.create(TaskInput(title: "Send the invoice"))
        let done = try services.tasks.create(TaskInput(title: "Old invoice"))
        _ = try services.tasks.complete(id: done.id)
        try services.tasks.create(TaskInput(title: "Call Ana", notes: "about the INVOICE"))
        await store.refresh()
        let search = try #require(store.search)
        #expect(search.hits.isEmpty && search.tasks.isEmpty)
        #expect(search.tags == ["billing", "billing/later"])

        search.query = "invoice"
        #expect(search.hits.map(\.note.title) == ["Invoice template", "Ideas"])
        #expect(search.tasks.map(\.title).sorted() == ["Call Ana", "Send the invoice"])

        search.toggleTag("billing")
        #expect(search.query == "invoice #billing")
        #expect(search.activeTags == ["billing"])
        #expect(search.hits.count == 2)
        #expect(search.tasks.isEmpty)
        search.toggleTag("billing")
        #expect(search.query == "invoice")

        search.query = "#billing/later"
        #expect(search.hits.map(\.note.title) == ["Ideas"])
    }

    // MARK: Scratchpad

    @Test func scratchpadAutosavesClearsAndKeepsItsKind() async throws {
        let store = try await make()
        let services = try services(store)
        let pad = try #require(store.scratchpad)
        #expect(pad.text.isEmpty && pad.kind == .markdown)
        pad.autosave.delay = .milliseconds(1)
        pad.text = "jot"
        await pad.autosave.pending?.value
        #expect(try services.scratchpad.get().body == "jot")

        pad.autosave.delay = .seconds(60)
        pad.text = #"{"b":[1,2]}"#
        await pad.setKind(.json)
        #expect(pad.kind == .json && !pad.isDirty)
        pad.format()
        #expect(pad.text == "{\n  \"b\": [\n    1,\n    2\n  ]\n}")
        pad.minify()
        pad.text = "{"
        #expect(pad.jsonError?.message == "Invalid JSON: line 1, col 2")
        pad.minify()
        #expect(pad.errorMessage == "Invalid JSON: line 1, col 2")

        await pad.clear()
        #expect(pad.text.isEmpty && pad.kind == .json && pad.autosave.pending == nil)
        #expect(
            try services.scratchpad.get() == Scratchpad(body: "", updatedAt: "2026-11-11T10:00:00.000", kind: .json))
    }

    @Test func scratchpadSaveAsNoteClearsOnlyOnSuccess() async throws {
        let store = try await make()
        let services = try services(store)
        try services.notes.createTitled("Taken")
        let pad = try #require(store.scratchpad)
        pad.autosave.delay = .seconds(60)
        pad.text = "keep me"

        #expect(await pad.saveAsNote(title: "taken") == nil)
        #expect(pad.errorMessage == "A note named \"taken\" already exists")
        #expect(pad.text == "keep me" && pad.isDirty && pad.autosave.pending != nil)

        let note = try #require(await pad.saveAsNote(title: "Kept"))
        #expect(note.body == "keep me" && note.folderId == nil && note.kind == .markdown)
        #expect(pad.text.isEmpty && !pad.isDirty)
        #expect(try services.scratchpad.get().body == "")
        #expect(store.notes?.notes.map(\.title).sorted() == ["Kept", "Taken"])
    }

    @Test func treeRenameKindSwitchAndCopyBody() async throws {
        let store = try await make(seed: .sample)
        let notes = try #require(store.notes)
        let reading = try #require(notes.notes.first { $0.title == "Reading list" })
        #expect(notes.body(of: reading)?.hasPrefix("- *Designing") == true)

        #expect(await notes.renameNote(reading, to: "Books"))
        #expect(notes.notes.contains { $0.id == reading.id && $0.title == "Books" })
        #expect(!(await notes.renameNote(reading, to: "Weekly sync")))
        #expect(notes.errorMessage == "A note named \"Weekly sync\" already exists")

        await notes.setKind(reading, .json)
        #expect(notes.notes.first { $0.id == reading.id }?.kind == .json)
        #expect(notes.notes.first { $0.id == reading.id }?.excerpt == "")
    }

    @Test func handoverSavesAsANoteOnceAndKeepsTheHandover() async throws {
        let store = try await make(seed: .sample)
        let today = try #require(store.today)
        let date = try #require(today.shownHandover?.date)

        let saved = try (await today.saveShownHandoverAsNote()).get()
        #expect(saved.title == "Handover \(date)")
        #expect(saved.folderId == nil)
        #expect(saved.body == today.shownHandover?.body)
        #expect(store.notes?.notes.contains { $0.title == "Handover \(date)" } == true)

        let again = await today.saveShownHandoverAsNote()
        #expect(again == .failure(BadgerError("A note named \"Handover \(date)\" already exists")))
        #expect(today.shownHandover?.date == date)
    }

    /// CI regression (SWF-99 H2): a write's result must not wait for notifications or sync. With a
    /// notification center that never answers, creating a folder and saving the handover as a note
    /// still return their results, and the screens show them.
    @Test func writesReturnWithoutWaitingForNotifications() async throws {
        let database = try BadgerDatabase.inMemory()
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")), openDatabase: { database },
            notificationCenter: StalledNotificationCenter(), seed: .sample)
        // Bootstrap's own refresh stalls on the center; the screens are loaded before it.
        let boot = Task { await store.bootstrap() }
        defer { boot.cancel() }
        let notes = try await waitFor { store.notes }
        let today = try #require(store.today)

        let folder = try #require(await notes.createFolder(named: "Projects"))
        #expect(notes.folders.contains { $0.id == folder.id })
        let saved = try (await today.saveShownHandoverAsNote()).get()
        #expect(notes.notes.contains { $0.id == saved.id })
    }

    /// Regression (SWF-107): `bootstrap()` must return immediately even when `UNUserNotificationCenter`
    /// stalls (CI simulator behavior), so deep-link handling in `RootView` and `AppDelegate` runs.
    @Test func bootstrapAndDeepLinkReturnWithoutWaitingForNotifications() async throws {
        let database = try BadgerDatabase.inMemory()
        let store = AppStore(
            clock: FixedClock(instant("2026-11-11T10:00")), openDatabase: { database },
            notificationCenter: StalledNotificationCenter(), seed: .sample)
        await store.bootstrap()
        defer { store.followUp?.cancel() }
        #expect(store.phase == .ready)
        let task = try #require(store.tasks?.all.first { $0.title == "Review pull request" })

        store.requestOpenTask(title: "Review pull request")
        #expect(store.consumePendingTaskId() == task.id)

        store.requestOpenTask(syncId: task.syncId)
        #expect(store.consumePendingTaskId() == task.id)
    }

    /// Polls (on the main actor) until `value` is non-nil.
    private func waitFor<T>(_ value: () -> T?) async throws -> T {
        for _ in 0..<200 {
            if let found = value() { return found }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(value())
    }
}

/// A notification center that never answers (what the H2 CI simulator looked like).
private struct StalledNotificationCenter: NotificationCenterClient {
    func pendingIdentifiers() async -> [String] {
        try? await Task.sleep(for: .seconds(3600))
        return []
    }
    func deliveredIdentifiers() async -> [String] { [] }
    func add(_ notification: ReminderNotification) async throws {}
    func removePending(_ identifiers: [String]) async {}
    func removeDelivered(_ identifiers: [String]) async {}
    func setBadgeCount(_ count: Int) async throws {}
}
