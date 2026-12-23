import BadgerCloudKit
import Foundation
import Testing

@testable import BadgerCore

/// Creating, linking and unlinking a note's tasks (SWF-134).
struct NoteTaskLinkTests {
    // MARK: Repository

    @Test func createLinksTheNoteOrSavesWithoutALinkWhenItIsGone() throws {
        let env = try Env()
        let note = try env.notes.createTitled("Budget")
        let linked = try env.tasks.create(TaskInput(title: "Send it"), noteSyncId: note.syncId)
        #expect(linked.noteSyncId == note.syncId)
        #expect(linked.dueDate == nil)
        #expect(try env.tasks.create(TaskInput(title: "Plain")).noteSyncId == nil)

        try env.notes.delete(id: note.id)
        let unlinked = try env.tasks.create(
            TaskInput(title: "Too late", dueDate: "2026-11-10"), reminders: [.offset(0)], noteSyncId: note.syncId)
        #expect(unlinked.noteSyncId == nil)
        #expect(unlinked.reminders.count == 1)
    }

    /// AC6: a repeating task with a snoozed and a sent reminder comes back the same but for its link.
    @Test func linkingChangesOnlyTheLink() throws {
        let env = try Env()
        let first = try env.notes.createTitled("First")
        let second = try env.notes.createTitled("Second")
        let created = try env.tasks.create(
            TaskInput(
                title: "Report", notes: "Q4", dueDate: "2026-11-10", dueTime: "15:00", repeatRule: "weekly",
                weekdays: [2, 4]),
            reminders: [.offset(60), .at("2026-11-09T10:30")])
        env.setNow("2026-11-09T11:00")
        try env.tasks.fireDueReminders()
        let relative = try #require(created.reminders.first { $0.offsetMinutes == 60 })
        let before = try env.tasks.snoozeReminder(id: relative.id, until: local("2026-11-09T18:00"))
        #expect(Set(before.reminders.map(\.state)) == [.pending, .sent])
        #expect(before.reminders.contains { $0.snoozedUntil != nil })

        func ignoringLink(_ task: TaskItem) -> TaskItem {
            var task = task
            task.noteSyncId = nil
            task.updatedAt = ""
            return task
        }
        let linked = try env.tasks.link(id: before.id, toNote: first.syncId)
        #expect(linked.noteSyncId == first.syncId)
        #expect(ignoringLink(linked) == ignoringLink(before))
        let moved = try env.tasks.link(id: before.id, toNote: second.syncId)
        #expect(moved.noteSyncId == second.syncId)
        #expect(try env.notes.linkedTasks(noteSyncId: first.syncId).isEmpty)

        let edited = try env.tasks.update(id: before.id, TaskInput(moved))
        #expect(edited.noteSyncId == second.syncId)

        // Already moved away from the first note: nothing to remove.
        #expect(try env.tasks.unlink(id: before.id, fromNote: first.syncId).noteSyncId == second.syncId)
        let unlinked = try env.tasks.unlink(id: before.id, fromNote: second.syncId)
        #expect(unlinked.noteSyncId == nil)
        #expect(ignoringLink(unlinked) == ignoringLink(before))
    }

    @Test func linkingToADeletedNoteFailsAndKeepsTheOldLink() throws {
        let env = try Env()
        let kept = try env.notes.createTitled("Kept")
        let gone = try env.notes.createTitled("Gone")
        let task = try env.tasks.create(TaskInput(title: "Call"), noteSyncId: kept.syncId)
        try env.notes.delete(id: gone.id)
        expectError("This note was deleted, so tasks can't be linked to it") {
            try env.tasks.link(id: task.id, toNote: gone.syncId)
        }
        #expect(try env.tasks.task(id: task.id).noteSyncId == kept.syncId)
    }

    // MARK: Sync

    @Test func linksAndUnlinksReachICloud() async throws {
        let h = try SyncHarness()
        let note = try h.env.notes.createTitled("Budget")
        let created = try h.env.tasks.create(TaskInput(title: "New"), noteSyncId: note.syncId)
        let existing = try h.env.tasks.create(TaskInput(title: "Existing", dueDate: "2026-11-12"))
        try await h.sync.syncOnce()
        #expect(await h.remote(.task, created.syncId)?.string("noteSyncId") == note.syncId)
        #expect(await h.remote(.task, existing.syncId)?.string("noteSyncId") == nil)

        try h.env.tasks.link(id: existing.id, toNote: note.syncId)
        #expect(try h.env.outbox() == ["BadgerTask:\(existing.syncId)"])
        try await h.sync.syncOnce()
        let linked = try #require(await h.remote(.task, existing.syncId))
        #expect(linked.string("noteSyncId") == note.syncId)
        #expect(linked.string("dueDate") == "2026-11-12")

        // Linking it again sends nothing.
        try h.env.tasks.link(id: existing.id, toNote: note.syncId)
        #expect(try h.env.outbox().isEmpty)

        try h.env.tasks.unlink(id: existing.id, fromNote: note.syncId)
        #expect(try h.env.outbox() == ["BadgerTask:\(existing.syncId)"])
        try await h.sync.syncOnce()
        let unlinked = try #require(await h.remote(.task, existing.syncId))
        #expect(unlinked.string("noteSyncId") == nil)
        #expect(unlinked.string("title") == "Existing")
    }

    // MARK: View models

    @MainActor private func makeStore() async throws -> AppStore {
        let database = try BadgerDatabase.inMemory()
        let store = AppStore(clock: FixedClock(instant("2026-11-11T10:00")), openDatabase: { database })
        await store.bootstrap()
        return store
    }

    @MainActor private func row(_ picker: LinkTaskViewModel, _ title: String) throws -> LinkTaskViewModel.Row {
        try #require(picker.rows.first { $0.task.title == title })
    }

    @MainActor @Test func pickerListsOpenTasksByDueThenDoneOnesLinkedHere() async throws {
        let store = try await makeStore()
        let services = try #require(store.services)
        let tasks = try #require(store.tasks)
        let here = try services.notes.createTitled("Here")
        let there = try services.notes.createTitled("There")
        try services.tasks.create(TaskInput(title: "Undated", notes: "Ask Åsa"))
        try services.tasks.create(TaskInput(title: "Friday", dueDate: "2026-11-13"), noteSyncId: there.syncId)
        try services.tasks.create(TaskInput(title: "Overdue", dueDate: "2026-11-09"), noteSyncId: here.syncId)
        for (title, note) in [("Done here", here.syncId), ("Done there", there.syncId)] {
            _ = try services.tasks.complete(id: services.tasks.create(TaskInput(title: title), noteSyncId: note).id)
        }
        await store.refresh()

        let picker = LinkTaskViewModel(tasks: tasks, noteSyncId: here.syncId)
        #expect(picker.rows.map(\.task.title) == ["Overdue", "Friday", "Undated", "Done here"])
        #expect(picker.rows.map(\.isLinked) == [true, false, false, true])
        #expect(picker.rows.map(\.otherNote) == [nil, "There", nil, nil])
        #expect(picker.emptyState == nil)

        picker.query = " åsa ask "
        #expect(picker.rows.map(\.task.title) == ["Undated"])
        picker.query = "zzz "
        #expect(picker.rows.isEmpty)
        #expect(picker.emptyState == .noMatch("zzz"))
    }

    /// AC3–AC5: linking, moving and unlinking show in the open note and on Tasks straight away.
    @MainActor @Test func tappingLinksMovesAndUnlinksAtOnce() async throws {
        let store = try await makeStore()
        let services = try #require(store.services)
        let tasks = try #require(store.tasks)
        let here = try services.notes.createTitled("Here")
        let there = try services.notes.createTitled("There")
        try services.tasks.create(TaskInput(title: "Free"))
        try services.tasks.create(TaskInput(title: "Taken"), noteSyncId: there.syncId)
        await store.refresh()
        let editor = try #require(await store.openNote(id: here.id))
        let picker = LinkTaskViewModel(tasks: tasks, noteSyncId: here.syncId)

        await picker.toggle(try row(picker, "Free"))
        await picker.toggle(try row(picker, "Taken"))
        #expect(editor.linkedTasks.map(\.title) == ["Free", "Taken"])
        #expect(tasks.all.map { tasks.linkedNoteTitle($0) } == ["Here", "Here"])
        #expect(try row(picker, "Taken").isLinked)
        #expect(try row(picker, "Taken").otherNote == nil)

        await picker.toggle(try row(picker, "Free"))
        #expect(editor.linkedTasks.map(\.title) == ["Taken"])
        #expect(picker.errorMessage == nil)

        #expect(await tasks.create(TaskInput(title: "New"), noteSyncId: here.syncId))
        #expect(editor.linkedTasks.map(\.title) == ["New", "Taken"])
    }

    @MainActor @Test func anUnlinkedDoneTaskStaysListedSoItCanBeLinkedAgain() async throws {
        let store = try await makeStore()
        let services = try #require(store.services)
        let note = try services.notes.createTitled("Here")
        _ = try services.tasks.complete(
            id: services.tasks.create(TaskInput(title: "Done"), noteSyncId: note.syncId).id)
        await store.refresh()
        let picker = LinkTaskViewModel(tasks: try #require(store.tasks), noteSyncId: note.syncId)
        #expect(picker.emptyState == .noOpenTasks)
        picker.query = "zzz"
        #expect(picker.emptyState == .noMatch("zzz"))
        picker.query = ""

        await picker.toggle(try row(picker, "Done"))
        #expect(try row(picker, "Done").isLinked == false)
        await picker.toggle(try row(picker, "Done"))
        #expect(try row(picker, "Done").isLinked)
        #expect(try row(picker, "Done").task.done)
    }

    @MainActor @Test func aNoteDeletedUnderThePickerShowsAnErrorInItOnly() async throws {
        let store = try await makeStore()
        let services = try #require(store.services)
        let tasks = try #require(store.tasks)
        let note = try services.notes.createTitled("Here")
        try services.tasks.create(TaskInput(title: "Call"))
        await store.refresh()
        let picker = LinkTaskViewModel(tasks: tasks, noteSyncId: note.syncId)
        try services.notes.delete(id: note.id)

        await picker.toggle(try row(picker, "Call"))
        #expect(picker.errorMessage == "This note was deleted, so tasks can't be linked to it")
        #expect(tasks.errorMessage == nil)
        #expect(try row(picker, "Call").isLinked == false)
    }
}
