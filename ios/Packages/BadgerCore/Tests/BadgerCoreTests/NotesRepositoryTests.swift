import Foundation
import GRDB
import Testing

@testable import BadgerCore

struct NotesRepositoryTests {
    // MARK: Titles and tree order

    @Test func titlesAreValidatedAndUniqueCaseInsensitivelyIncludingNonASCII() throws {
        let env = try Env()
        expectError("Title is required") { try env.notes.createTitled("   ") }
        expectError("Title is too long") { try env.notes.createTitled(String(repeating: "é", count: 201)) }
        for bad in ["a[b", "a]b", "a|b", "a#b", "a`b"] {
            expectError("Title can't contain [ ] | # or `") { try env.notes.createTitled(bad) }
        }
        let long = try env.notes.createTitled("  \(String(repeating: "é", count: 200))  ")
        #expect(long.title == String(repeating: "é", count: 200))
        try env.notes.createTitled("Åsa")
        expectError("A note named \"åsa\" already exists") { try env.notes.createTitled("åsa") }
        expectError("A note named \"ÅSA\" already exists") { try env.notes.createTitled("ÅSA") }
        let other = try env.notes.createTitled("Other")
        expectError("A note named \"åsa\" already exists") { try env.notes.rename(id: other.id, to: "åsa") }
        // Its own case change is fine.
        #expect(try env.notes.rename(id: other.id, to: "OTHER").note.title == "OTHER")
    }

    @Test func untitledNotesPickTheFirstFreeName() throws {
        let env = try Env()
        #expect(try env.notes.create().title == "Untitled")
        #expect(try env.notes.create().title == "Untitled 2")
        try env.notes.createTitled("untitled 3")
        #expect(try env.notes.create().title == "Untitled 4")
    }

    @Test func treeShowsPinnedNotesThenUnpinnedThenFolders() throws {
        let env = try Env()
        let folderB = try env.folders.create(name: "B")
        let folderA = try env.folders.create(name: "A")
        let first = try env.notes.createTitled("First")
        let second = try env.notes.createTitled("Second")
        let pinned = try env.notes.createTitled("Pinned")
        try env.notes.setPinned(id: pinned.id, true)
        let inside = try env.notes.createTitled("Inside", folderId: folderA.id)
        let notes = try env.notes.listSummaries()
        let root = NoteTree.children(of: nil, notes: notes, folders: try env.folders.list())
        // New notes go to the top of the unpinned group; folders keep creation order.
        #expect(
            root.map(\.id) == [
                "note-\(pinned.id)", "note-\(second.id)", "note-\(first.id)", "folder-\(folderB.id)",
                "folder-\(folderA.id)",
            ])
        let rows = NoteTree.rows(notes: notes, folders: try env.folders.list(), expanded: [folderA.id])
        #expect(rows.last == NoteTree.Row(node: .note(try #require(notes.first { $0.id == inside.id })), depth: 1))
        // Unpinning lands at the top of the unpinned notes; pinning at the bottom of the pinned.
        try env.notes.setPinned(id: first.id, true)
        try env.notes.setPinned(id: pinned.id, false)
        let reordered = NoteTree.children(of: nil, notes: try env.notes.listSummaries(), folders: [])
        #expect(reordered.map(\.id) == ["note-\(first.id)", "note-\(pinned.id)", "note-\(second.id)"])
    }

    @Test func movingANoteReordersWithinItsPinGroupWithoutAnEdit() throws {
        let env = try Env()
        let folder = try env.folders.create(name: "F")
        let a = try env.notes.createTitled("A", folderId: folder.id)
        let b = try env.notes.createTitled("B", folderId: folder.id)
        let c = try env.notes.createTitled("C")
        env.setNow("2026-11-10T10:00")
        let moved = try env.notes.move(id: c.id, toFolder: folder.id, index: 1)
        #expect(moved.updatedAt == c.updatedAt)
        let order = NoteTree.children(of: folder.id, notes: try env.notes.listSummaries(), folders: [])
        #expect(order.map(\.id) == ["note-\(b.id)", "note-\(c.id)", "note-\(a.id)"])
        expectError("Folder not found") { try env.notes.move(id: a.id, toFolder: 999) }
    }

    // MARK: Folders

    @Test func folderNamesAreValidatedAndSiblingClashesSuffixed() throws {
        let env = try Env()
        expectError("Folder name is required") { try env.folders.create(name: " ") }
        expectError("Folder name is too long") { try env.folders.create(name: String(repeating: "x", count: 101)) }
        expectError("Folder name can't contain /") { try env.folders.create(name: "a/b") }
        let work = try env.folders.create(name: "Work")
        try env.folders.create(name: "Åsa")
        expectError("A folder named \"åsa\" already exists here") { try env.folders.create(name: " åsa ") }
        #expect(try env.folders.create(name: "Work", parentId: work.id).parentId == work.id)
        #expect(try env.folders.create().name == "New folder")
        #expect(try env.folders.create().name == "New folder 2")
        // Moving into a parent with a clashing name suffixes the moved folder.
        let nested = try env.folders.create(name: "Nested", parentId: work.id)
        let movedUp = try env.folders.move(id: nested.id, toParent: nil)
        #expect(movedUp.name == "Nested")
        let clash = try env.folders.list().first { $0.parentId == work.id && $0.name == "Work" }
        #expect(try env.folders.move(id: try #require(clash).id, toParent: nil).name == "Work 2")
        expectError("Can't move a folder into itself") { try env.folders.move(id: work.id, toParent: work.id) }
    }

    @Test func folderMoveRejectsDescendantsAndReordersSiblings() throws {
        let env = try Env()
        let a = try env.folders.create(name: "A")
        let b = try env.folders.create(name: "B", parentId: a.id)
        let c = try env.folders.create(name: "C", parentId: b.id)
        expectError("Can't move a folder into itself") { try env.folders.move(id: a.id, toParent: c.id) }
        let x = try env.folders.create(name: "X")
        try env.folders.move(id: x.id, toParent: nil, index: 0)
        #expect(try env.folders.list().filter { $0.parentId == nil }.map(\.name) == ["X", "A"])
    }

    @Test func deletingAFolderMovesChildrenToItsParentStampsQueuesAndTombstones() throws {
        let env = try Env()
        let parent = try env.folders.create(name: "Parent")
        let doomed = try env.folders.create(name: "Doomed", parentId: parent.id)
        let sibling = try env.folders.create(name: "Same", parentId: parent.id)
        let childSame = try env.folders.create(name: "same", parentId: doomed.id)
        let childOther = try env.folders.create(name: "Other", parentId: doomed.id)
        let parentNote = try env.notes.createTitled("Parent note", folderId: parent.id)
        let childNote = try env.notes.createTitled("Child note", folderId: doomed.id)
        try env.folders.setExpandedFolderIds([parent.id, doomed.id])
        try env.execute("UPDATE folders SET UpdatedAtUtc = '2000-01-01T00:00:00.000Z'")
        try env.execute("UPDATE notes SET UpdatedAtUtc = '2000-01-01T00:00:00.000Z'")
        try env.clearSyncQueues()

        try env.folders.delete(id: doomed.id)

        let folders = try env.folders.list()
        #expect(folders.first { $0.id == childSame.id }?.name == "same 2")
        #expect(folders.first { $0.id == childOther.id }?.parentId == parent.id)
        let order = NoteTree.children(of: parent.id, notes: try env.notes.listSummaries(), folders: folders)
        #expect(
            order.map(\.id) == [
                "note-\(parentNote.id)", "note-\(childNote.id)", "folder-\(sibling.id)", "folder-\(childSame.id)",
                "folder-\(childOther.id)",
            ])
        for (table, id) in [("folders", childSame.id), ("folders", childOther.id), ("notes", childNote.id)] {
            let stamp: String? = try env.scalar("SELECT UpdatedAtUtc FROM \(table) WHERE id = ?", [id])
            #expect(stamp != "2000-01-01T00:00:00.000Z", "\(table) \(id)")
        }
        let outbox = try env.outbox()
        #expect(outbox.contains("BadgerFolder:\(childSame.syncId)"))
        #expect(outbox.contains("BadgerFolder:\(childOther.syncId)"))
        #expect(outbox.contains("BadgerNote:\(childNote.syncId)"))
        #expect(try env.tombstones() == ["BadgerFolder:\(doomed.syncId)"])
        #expect(try env.folders.expandedFolderIds() == [parent.id])
    }

    @Test func expandedFoldersRoundTripWithoutUnknownOrDuplicateIds() throws {
        let env = try Env()
        #expect(try env.folders.expandedFolderIds().isEmpty)
        let a = try env.folders.create(name: "A")
        let b = try env.folders.create(name: "B")
        #expect(try env.folders.setExpandedFolderIds([b.id, 99, b.id, a.id]) == [b.id, a.id])
        #expect(try env.folders.expandedFolderIds() == [b.id, a.id])
        // Local only: never queued for sync.
        #expect(!(try env.outbox().contains { $0.hasPrefix("BadgerSettings") }))
    }

    // MARK: Bodies, kinds and links

    @Test func renameRewritesWikilinksKeepingUpdatedAtButBumpingUpdatedAtUtc() throws {
        let env = try Env()
        let target = try env.notes.createTitled("Old")
        let linker = try env.notes.createTitled(
            "Linker", body: "See [[Old]], [[old|alias]] and `[[Old]]`\n\n```\n[[Old]]\n```\n<span>[[Old]]</span>")
        let unrelated = try env.notes.createTitled("Unrelated", body: "[[Other]]")
        try env.execute("UPDATE notes SET UpdatedAtUtc = '2000-01-01T00:00:00.000Z'")
        try env.clearSyncQueues()
        env.setNow("2026-11-10T09:00")

        let (renamed, rewritten) = try env.notes.rename(id: target.id, to: "New")

        #expect(renamed.title == "New")
        #expect(renamed.updatedAt == "2026-11-10T09:00:00.000")
        #expect(rewritten == [linker.id])
        let after = try env.notes.note(id: linker.id)
        #expect(after.body == "See [[New]], [[New|alias]] and `[[Old]]`\n\n```\n[[Old]]\n```\n<span>[[New]]</span>")
        #expect(after.updatedAt == linker.updatedAt)
        let stamp: String? = try env.scalar("SELECT UpdatedAtUtc FROM notes WHERE id = ?", [linker.id])
        #expect(stamp != "2000-01-01T00:00:00.000Z")
        #expect(try env.outbox().sorted() == ["BadgerNote:\(target.syncId)", "BadgerNote:\(linker.syncId)"].sorted())
        #expect(try env.notes.note(id: unrelated.id).body == "[[Other]]")
        #expect(try env.notes.backlinks(noteId: target.id).map(\.id) == [linker.id])
    }

    @Test func identicalBodyAndTitleAreNoOps() throws {
        let env = try Env()
        let note = try env.notes.createTitled("A", body: "x")
        try env.clearSyncQueues()
        env.setNow("2026-11-10T09:00")
        #expect(try env.notes.updateBody(id: note.id, "x").updatedAt == note.updatedAt)
        #expect(try env.notes.rename(id: note.id, to: " A ").rewrittenIds.isEmpty)
        #expect(try env.outbox().isEmpty)
        #expect(try env.notes.updateBody(id: note.id, "y").updatedAt == "2026-11-10T09:00:00.000")
        expectError("Note not found") { try env.notes.updateBody(id: 999, "z") }
    }

    @Test func jsonBodiesAreLimitedToFiveMegabytesOfUTF8() throws {
        let env = try Env()
        let limit = NoteRepository.maxJSONBytes
        let note = try env.notes.createTitled("Payload", kind: .json)
        let exact = String(repeating: "a", count: limit)
        try env.notes.updateBody(id: note.id, exact)
        // 3 bytes each: over the limit in bytes, not in characters.
        let multibyte = String(repeating: "€", count: limit / 3 + 1)
        expectError(NoteRepository.jsonTooLarge) { try env.notes.updateBody(id: note.id, multibyte) }
        #expect(try env.notes.note(id: note.id).body == exact)
        // Markdown has no limit; switching an oversized one to JSON is refused and changes nothing.
        let markdown = try env.notes.createTitled("Big", body: multibyte)
        expectError(NoteRepository.jsonTooLarge) { try env.notes.setKind(id: markdown.id, .json) }
        expectError(NoteRepository.jsonTooLarge) { try env.notes.setKind(id: markdown.id, .json, body: multibyte) }
        #expect(try env.notes.note(id: markdown.id).kind == .markdown)
        expectError(NoteRepository.jsonTooLarge) {
            try env.notes.createTitled("Too big", body: multibyte, kind: .json)
        }
    }

    @Test func oversizedSyncedJSONNoteStaysReadableAndCanBeTrimmedOrSwitched() throws {
        let env = try Env()
        let note = try env.notes.createTitled("Synced", kind: .json)
        let huge = String(repeating: "b", count: NoteRepository.maxJSONBytes + 10)
        try env.execute("UPDATE notes SET Body = ? WHERE id = ?", [huge, note.id])
        #expect(try env.notes.note(id: note.id).body.count == huge.count)
        expectError(NoteRepository.jsonTooLarge) { try env.notes.updateBody(id: note.id, huge + "c") }
        try env.notes.updateBody(id: note.id, "{}")
        try env.execute("UPDATE notes SET Body = ? WHERE id = ?", [huge, note.id])
        #expect(try env.notes.setKind(id: note.id, .markdown).kind == .markdown)
    }

    @Test func jsonNotesAreTitleOnlyInSearchAndLinksAndHaveNoExcerpt() throws {
        let env = try Env()
        let note = try env.notes.createTitled(
            "Webhook payload", body: ##"{"event": " #tag [[Link]] needle"}"##, kind: .json)
        #expect(try env.notes.listSummaries().first?.excerpt == "")
        #expect(try env.notes.search("needle").isEmpty)
        #expect(try env.notes.search("webhook").map(\.id) == [note.id])
        #expect(try env.notes.tagSuggestions().isEmpty)
        // Back to Markdown: the body is indexed again.
        try env.notes.setKind(id: note.id, .markdown)
        #expect(try env.notes.search("needle").map(\.id) == [note.id])
        #expect(try env.notes.tagSuggestions() == ["tag"])
    }

    @Test func checkboxToggleRewritesTheRawMarkdown() throws {
        let env = try Env()
        let note = try env.notes.createTitled("Todo", body: "- [ ] one\n- [x] two")
        let doc = MarkdownDocument(parsing: try env.notes.note(id: note.id).body)
        guard case .list(let items) = doc.blocks.first, let index = items[1].checkbox?.index else {
            Issue.record("No checkbox in \(doc.blocks)")
            return
        }
        try env.notes.toggleCheckbox(noteId: note.id, index: index)
        #expect(try env.notes.note(id: note.id).body == "- [ ] one\n- [ ] two")
        expectError("Checkbox not found") { try env.notes.toggleCheckbox(noteId: note.id, index: 5) }
    }

    @Test func duplicateCopiesIntoTheSameFolderUnderAFreeTitle() throws {
        let env = try Env()
        let folder = try env.folders.create(name: "F")
        let note = try env.notes.createTitled("Plan", folderId: folder.id, body: "{}", kind: .json)
        try env.notes.createTitled("plan (2)")
        let copy = try env.notes.duplicate(id: note.id)
        #expect((copy.title, copy.folderId, copy.body, copy.kind) == ("Plan (3)", folder.id, "{}", .json))
        let long = String(repeating: "x", count: 200)
        #expect(NoteRepository.freeTitle(long, taken: []).unicodeScalars.count == 200)
        #expect(NoteRepository.freeTitle(long, taken: []).hasSuffix("x (2)"))
    }

    @Test func deletingANoteUnlinksTasksAndDropsItsIndexRows() throws {
        let env = try Env()
        let note = try env.notes.createTitled("Spec", body: "#tag [[Other]]")
        let task = try env.tasks.create(TaskInput(title: "Linked"))
        try env.execute("UPDATE tasks SET NoteSyncId = ?", [note.syncId])
        #expect(try env.notes.linkedTasks(noteSyncId: note.syncId).map(\.id) == [task.id])
        #expect(try env.notes.noteTitle(forSyncId: note.syncId) == "Spec")
        try env.clearSyncQueues()
        try env.notes.delete(id: note.id)
        #expect(try env.tasks.task(id: task.id).noteSyncId == nil)
        #expect(try env.outbox() == ["BadgerTask:\(task.syncId)"])
        #expect(try env.tombstones() == ["BadgerNote:\(note.syncId)"])
        #expect(try env.scalar("SELECT COUNT(*) FROM notes_fts") == 0)
        #expect(try env.scalar("SELECT COUNT(*) FROM note_refs") == 0)
        expectError("Note not found") { try env.notes.delete(id: note.id) }
    }

    // MARK: Search

    @Test func searchRanksTitleHitsAboveBodyHitsAndHighlights() throws {
        let env = try Env()
        let folder = try env.folders.create(name: "Clients")
        let sub = try env.folders.create(name: "Northwind", parentId: folder.id)
        let body = try env.notes.createTitled("Weekly", body: "We discussed the migration plan in detail.")
        let title = try env.notes.createTitled("Migration", folderId: sub.id, body: "Nothing else.")
        let hits = try env.notes.search("migration")
        #expect(hits.map(\.id) == [title.id, body.id])
        let top = try #require(hits.first)
        #expect(top.folderPath == ["Clients", "Northwind"])
        #expect(top.title.text == "Migration")
        #expect(top.title.highlights.map { String(top.title.text[$0]) } == ["Migration"])
        #expect(top.snippet.text.isEmpty)
        let bodyHit = hits[1]
        #expect(bodyHit.snippet.highlights.map { String(bodyHit.snippet.text[$0]) } == ["migration"])
        #expect(try env.notes.search("   ").isEmpty)
        #expect(try env.notes.search("migration", limit: 1).count == 1)
    }

    @Test func shortTermsFallBackToUnicodeCaseFoldedSubstringMatch() throws {
        let env = try Env()
        let a = try env.notes.createTitled("Ål", body: "")
        env.setNow("2026-11-10T09:00")
        let b = try env.notes.createTitled("Notes", body: "about ål and more")
        // Title matches first, then most recently updated.
        #expect(try env.notes.search("ÅL").map(\.id) == [a.id, b.id])
        #expect(try env.notes.search("ål more").map(\.id) == [b.id])
        #expect(try env.notes.search("zz").isEmpty)
    }

    @Test func tagTermsFilterWithPrefixNesting() throws {
        let env = try Env()
        let web = try env.notes.createTitled("Web", body: "#acme/website launch")
        let root = try env.notes.createTitled("Root", body: "#Acme kickoff")
        try env.notes.createTitled("Other", body: "#acmeish launch")
        let fm = try env.notes.createTitled("Front", body: "---\ntags: [acme]\n---\nlaunch")
        #expect(Set(try env.notes.search("#acme").map(\.id)) == [web.id, root.id, fm.id])
        #expect(try env.notes.search("#acme/website").map(\.id) == [web.id])
        #expect(Set(try env.notes.search("#acme launch").map(\.id)) == [web.id, fm.id])
        #expect(try env.notes.tagSuggestions() == ["acme", "acme/website", "acmeish"])
    }

    @Test func backlinksMatchTitleAndAliasesWithSnippets() throws {
        let env = try Env()
        let target = try env.notes.createTitled("Spec", body: "---\naliases: [Specification]\n---\nBody")
        let a = try env.notes.createTitled("A", body: "Intro\n- see [[Specification]] here")
        let b = try env.notes.createTitled("B", body: "[[spec|the spec]]")
        try env.notes.createTitled("C", body: "`[[Spec]]`")
        let links = try env.notes.backlinks(noteId: target.id)
        #expect(Set(links.map(\.id)) == [a.id, b.id])
        #expect(links.first { $0.id == a.id }?.snippet == "see [[Specification]] here")
        #expect(try env.notes.resolve(title: "specification")?.id == target.id)
        #expect(try env.notes.resolve(title: "SPEC")?.id == target.id)
        #expect(try env.notes.resolve(title: "missing") == nil)
    }

    // MARK: Scratchpad and handovers

    @Test func untouchedScratchpadIsEmptyMarkdownAndWritesNothing() throws {
        let env = try Env()
        #expect(try env.scratchpad.get() == Scratchpad())
        #expect(try env.scalar("SELECT COUNT(*) FROM scratchpad") == 0)
        #expect(try env.outbox().isEmpty)
        let pad = try env.scratchpad.setBody("hello")
        #expect(pad.body == "hello" && pad.updatedAt == "2026-11-09T10:00:00.000")
        #expect(try env.outbox() == ["BadgerScratchpad:singleton"])
    }

    @Test func scratchpadKindAndClearKeepTheModeAndJSONLimit() throws {
        let env = try Env()
        let pad = try env.scratchpad.setKind(.json, body: "{\"a\": 1}")
        #expect(pad == Scratchpad(body: "{\"a\": 1}", updatedAt: "2026-11-09T10:00:00.000", kind: .json))
        expectError(NoteRepository.jsonTooLarge) {
            try env.scratchpad.setBody(String(repeating: "x", count: NoteRepository.maxJSONBytes + 1))
        }
        #expect(try env.scratchpad.clear() == Scratchpad(body: "", updatedAt: "2026-11-09T10:00:00.000", kind: .json))
        try env.scratchpad.setKind(.markdown)
        let big = String(repeating: "x", count: NoteRepository.maxJSONBytes + 1)
        try env.scratchpad.setBody(big)
        expectError(NoteRepository.jsonTooLarge) { try env.scratchpad.setKind(.json) }
        #expect(try env.scratchpad.get().kind == .markdown)
    }

    @Test func savingTheScratchpadAsANoteIsAtomic() throws {
        let env = try Env()
        try env.scratchpad.setKind(.json, body: "[1]")
        try env.notes.createTitled("Taken")
        for (title, message) in [("taken", "A note named \"taken\" already exists"), ("", "Title is required")] {
            expectError(message) { try env.scratchpad.saveAsNote(title: title, body: "[1, 2]") }
            #expect(try env.scratchpad.get().body == "[1]")
            #expect(try env.scratchpad.get().kind == .json)
        }
        let note = try env.scratchpad.saveAsNote(title: "Saved", body: "[1, 2]")
        #expect((note.title, note.body, note.kind, note.folderId) == ("Saved", "[1, 2]", .json, nil))
        #expect(try env.scratchpad.get() == Scratchpad(body: "", updatedAt: "2026-11-09T10:00:00.000", kind: .json))
    }

    @Test func savingAHandoverAsANoteKeepsTheHandover() throws {
        let env = try Env()
        try env.handovers.save(date: "2026-11-06", body: "Deploy done\n- [ ] Check #ops")
        let note = try env.handovers.saveAsNote(date: "2026-11-06")
        #expect(
            (note.title, note.body, note.kind, note.folderId) == (
                "Handover 2026-11-06", "Deploy done\n- [ ] Check #ops", .markdown, nil
            ))
        #expect(try env.handovers.handover(on: "2026-11-06")?.body == "Deploy done\n- [ ] Check #ops")
        #expect(try env.notes.tagSuggestions() == ["ops"])
        expectError("A note named \"Handover 2026-11-06\" already exists") {
            try env.handovers.saveAsNote(date: "2026-11-06")
        }
        expectError("Handover not found") { try env.handovers.saveAsNote(date: "2026-11-07") }
    }
}
