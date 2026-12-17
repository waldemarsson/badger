import Foundation
import Observation

/// How long typing must pause before a note or the scratchpad saves itself.
public let autosaveDelay: Duration = .milliseconds(800)

/// One pending save that restarts on every edit; `flush()` runs it now.
@MainActor
final class Debouncer {
    var delay: Duration
    private(set) var pending: Task<Void, Never>?

    init(delay: Duration) {
        self.delay = delay
    }

    func schedule(_ save: @escaping @MainActor () async -> Void) {
        pending?.cancel()
        let delay = delay
        pending = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            await save()
        }
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

/// `text` formatted or minified for the JSON toolbar; `nil` with the reason when it isn't valid.
private func reformat(_ text: String, minify: Bool) -> Result<String, JsonFormatter.SyntaxError> {
    minify ? JsonFormatter.minify(text) : JsonFormatter.format(text)
}

/// The Notes screen: the folder tree (pinned notes, notes, then folders at each level), its
/// expanded folders, and note and folder edits.
@MainActor @Observable
public final class NotesViewModel {
    public private(set) var notes: [NoteSummary] = []
    public private(set) var folders: [Folder] = []
    public private(set) var expanded: Set<Int64> = []
    public var errorMessage: String?

    private let services: AppServices
    private weak var store: AppStore?

    init(services: AppServices, store: AppStore) {
        self.services = services
        self.store = store
    }

    /// The visible tree rows: children of expanded folders only.
    public var rows: [NoteTree.Row] {
        NoteTree.rows(notes: notes, folders: folders, expanded: expanded)
    }

    public var isEmpty: Bool { notes.isEmpty && folders.isEmpty }

    /// `Clients / Northwind` for a note or folder in that folder; empty at the root.
    public func folderPath(_ folderId: Int64?) -> [String] {
        FolderRepository.path(of: folderId, in: folders)
    }

    func reload() {
        do {
            notes = try services.notes.listSummaries()
            folders = try services.folders.list()
            expanded = Set(try services.folders.expandedFolderIds())
        } catch {
            errorMessage = message(error)
        }
    }

    public func toggleExpanded(_ folder: Folder) {
        var ids = expanded
        if ids.remove(folder.id) == nil { ids.insert(folder.id) }
        do {
            expanded = Set(try services.folders.setExpandedFolderIds(folders.map(\.id).filter(ids.contains)))
        } catch {
            errorMessage = message(error)
        }
    }

    /// A new `Untitled` note in `folderId` (expanded so it shows); `nil` when it failed.
    @discardableResult
    public func createNote(in folderId: Int64? = nil) async -> Note? {
        await run {
            let note = try self.services.notes.create(folderId: folderId)
            if let folderId { try self.expand(folderId) }
            return note
        }
    }

    @discardableResult
    public func createFolder(named name: String? = nil, in parentId: Int64? = nil) async -> Folder? {
        await run {
            let folder = try self.services.folders.create(name: name, parentId: parentId)
            if let parentId { try self.expand(parentId) }
            return folder
        }
    }

    @discardableResult
    public func renameFolder(_ folder: Folder, to name: String) async -> Bool {
        await run { try self.services.folders.rename(id: folder.id, to: name) } != nil
    }

    /// Deletes a folder; its notes and subfolders move up to its parent.
    public func deleteFolder(_ folder: Folder) async {
        await run { try self.services.folders.delete(id: folder.id) }
    }

    public func moveFolder(_ folder: Folder, to parentId: Int64?, index: Int? = nil) async {
        await run { try self.services.folders.move(id: folder.id, toParent: parentId, index: index) }
    }

    public func moveNote(_ note: NoteSummary, to folderId: Int64?, index: Int? = nil) async {
        await run { try self.services.notes.move(id: note.id, toFolder: folderId, index: index) }
    }

    public func setPinned(_ note: NoteSummary, _ pinned: Bool) async {
        await run { try self.services.notes.setPinned(id: note.id, pinned) }
    }

    @discardableResult
    public func renameNote(_ note: NoteSummary, to title: String) async -> Bool {
        await run { try self.services.notes.rename(id: note.id, to: title) } != nil
    }

    /// Switches a note between Markdown and JSON; the text is kept as it is.
    public func setKind(_ note: NoteSummary, _ kind: NoteKind) async {
        await run { try self.services.notes.setKind(id: note.id, kind) }
    }

    /// The note's full text (Copy as Markdown); `nil` when it is gone.
    public func body(of note: NoteSummary) -> String? {
        try? services.notes.note(id: note.id).body
    }

    @discardableResult
    public func duplicate(_ note: NoteSummary) async -> Note? {
        await run { try self.services.notes.duplicate(id: note.id) }
    }

    public func delete(_ note: NoteSummary) async {
        await run { try self.services.notes.delete(id: note.id) }
    }

    private func expand(_ folderId: Int64) throws {
        expanded = Set(try services.folders.setExpandedFolderIds(Array(expanded) + [folderId]))
    }

    @discardableResult
    private func run<T>(_ write: () throws -> T) async -> T? {
        var result: T?
        do {
            result = try write()
            errorMessage = nil
        } catch {
            errorMessage = message(error)
        }
        await store?.changed()
        return result
    }
}

/// One open note: the text being edited (saved after a pause or on `flush()`), Read or Edit,
/// Markdown or JSON, its backlinks and the tasks linking it.
@MainActor @Observable
public final class NoteEditorViewModel {
    public enum Mode: Sendable {
        case read, edit
    }

    public private(set) var note: Note
    /// The editor's text; setting it schedules a save.
    public var text: String {
        didSet {
            guard text != oldValue else { return }
            autosave.schedule { [weak self] in await self?.flush() }
        }
    }
    public var mode: Mode
    public private(set) var backlinks: [Backlink] = []
    public private(set) var linkedTasks: [LinkedTask] = []
    /// The note was deleted (here or on another device); the editor should close.
    public private(set) var isMissing = false
    public var errorMessage: String?

    let autosave = Debouncer(delay: autosaveDelay)
    private var savedText: String
    private let services: AppServices
    private weak var store: AppStore?

    init(note: Note, mode: Mode, services: AppServices, store: AppStore) {
        self.note = note
        self.mode = mode
        self.services = services
        self.store = store
        text = note.body
        savedText = note.body
        loadRelated()
    }

    public var kind: NoteKind { note.kind }

    /// Unsaved edits are waiting for the autosave.
    public var isDirty: Bool { text != savedText }

    /// The Read view of a Markdown note.
    public var document: MarkdownDocument { MarkdownDocument(parsing: text) }

    /// Why a JSON note isn't valid JSON (`Invalid JSON: line L, col C`); `nil` when it is, or for Markdown.
    public var jsonError: JsonFormatter.SyntaxError? {
        kind == .json ? JsonFormatter.lint(text) : nil
    }

    /// Reloads from the store; unsaved edits are kept.
    func reload() {
        do {
            let fresh = try services.notes.note(id: note.id)
            note = fresh
            if !isDirty, fresh.body != savedText {
                savedText = fresh.body
                text = fresh.body
                autosave.cancel()
            }
            if fresh.body == text { savedText = text }
            loadRelated()
        } catch {
            isMissing = true
            autosave.cancel()
        }
    }

    /// Saves pending edits now (leaving the editor, backgrounding, before other note writes).
    public func flush() async {
        autosave.cancel()
        guard isDirty, !isMissing else { return }
        let body = text
        do {
            try services.notes.updateBody(id: note.id, body)
            savedText = body
            errorMessage = nil
        } catch {
            errorMessage = message(error)
            return
        }
        await store?.changed()
    }

    /// Pretty-prints the JSON text (2-space indent, every token kept as written).
    public func format() { applyReformat(minify: false) }

    /// Puts the JSON text on one line.
    public func minify() { applyReformat(minify: true) }

    /// Switches between Markdown and JSON; the text is kept as it is.
    public func setKind(_ kind: NoteKind) async {
        autosave.cancel()
        let body = text
        await write {
            try self.services.notes.setKind(id: self.note.id, kind, body: body)
            self.savedText = body
        }
    }

    @discardableResult
    public func rename(to title: String) async -> Bool {
        await flush()
        return await write { try self.services.notes.rename(id: self.note.id, to: title) }
    }

    public func setPinned(_ pinned: Bool) async {
        await write { try self.services.notes.setPinned(id: self.note.id, pinned) }
    }

    /// Ticks or unticks the `index`th checkbox in the Read view.
    public func toggleCheckbox(_ index: Int) async {
        await flush()
        await write { try self.services.notes.toggleCheckbox(noteId: self.note.id, index: index) }
    }

    /// The note a `[[wikilink]]` opens: the one with that title or alias, else a new note with
    /// that title in this note's folder (as on the Mac). `nil` when it couldn't be created.
    public func follow(wikilink title: String) async -> Note? {
        await flush()
        do {
            if let found = try services.notes.resolve(title: title) {
                return try services.notes.note(id: found.id)
            }
        } catch {
            errorMessage = message(error)
            return nil
        }
        var created: Note?
        await write {
            created = try self.services.notes.createTitled(
                title.trimmingCharacters(in: .whitespacesAndNewlines), folderId: self.note.folderId)
        }
        return created
    }

    public func delete() async {
        autosave.cancel()
        await write {
            try self.services.notes.delete(id: self.note.id)
            self.isMissing = true
        }
    }

    private func applyReformat(minify: Bool) {
        switch reformat(text, minify: minify) {
        case .success(let output):
            errorMessage = nil
            text = output
        case .failure(let error):
            errorMessage = error.message
        }
    }

    private func loadRelated() {
        backlinks = (try? services.notes.backlinks(noteId: note.id)) ?? []
        linkedTasks = note.syncId.isEmpty ? [] : (try? services.notes.linkedTasks(noteSyncId: note.syncId)) ?? []
    }

    @discardableResult
    private func write(_ change: () throws -> Void) async -> Bool {
        do {
            try change()
            errorMessage = nil
        } catch {
            errorMessage = message(error)
            return false
        }
        await store?.changed()
        return true
    }
}

/// Search: notes (full-text, `#tag` filters) and the open tasks matching the same words.
@MainActor @Observable
public final class SearchViewModel {
    public var query = "" {
        didSet { if query != oldValue { run() } }
    }
    public private(set) var hits: [NoteHit] = []
    public private(set) var tasks: [TaskItem] = []
    /// Tags in use, for the filter chips.
    public private(set) var tags: [String] = []
    public var errorMessage: String?

    private let services: AppServices

    init(services: AppServices) {
        self.services = services
    }

    /// The `#tag` filters in the query, normalized.
    public var activeTags: [String] {
        Self.terms(query).compactMap(NoteLinksExtractor.tagTerm)
    }

    /// Adds `#tag` to the query, or removes it when it is already there.
    public func toggleTag(_ tag: String) {
        let terms = Self.terms(query)
        if terms.contains(where: { NoteLinksExtractor.tagTerm($0) == tag }) {
            query = terms.filter { NoteLinksExtractor.tagTerm($0) != tag }.joined(separator: " ")
        } else {
            query = (terms + ["#\(tag)"]).joined(separator: " ")
        }
    }

    func reload() {
        tags = (try? services.notes.tagSuggestions()) ?? []
        run()
    }

    private func run() {
        do {
            hits = try services.notes.search(query)
            tasks = Self.matchingTasks(try services.tasks.list(), query: query)
            errorMessage = nil
        } catch {
            errorMessage = message(error)
        }
    }

    /// Open tasks whose title or notes contain every word (case-insensitively). Tasks have no
    /// tags, so a `#tag` filter or a blank query matches none.
    static func matchingTasks(_ all: [TaskItem], query: String) -> [TaskItem] {
        let terms = terms(query)
        guard !terms.isEmpty, !terms.contains(where: { NoteLinksExtractor.tagTerm($0) != nil }) else { return [] }
        return all.filter { task in
            !task.done
                && terms.allSatisfy { term in
                    task.title.localizedCaseInsensitiveContains(term)
                        || (task.notes?.localizedCaseInsensitiveContains(term) ?? false)
                }
        }
    }

    private static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}

/// The scratchpad: one local text, saved after a pause or on `flush()`, that can become a note.
@MainActor @Observable
public final class ScratchpadViewModel {
    /// The pad's text; setting it schedules a save.
    public var text = "" {
        didSet {
            guard text != oldValue else { return }
            autosave.schedule { [weak self] in await self?.flush() }
        }
    }
    public private(set) var kind: NoteKind = .markdown
    public var errorMessage: String?

    let autosave = Debouncer(delay: autosaveDelay)
    private var savedText = ""
    private let services: AppServices
    private weak var store: AppStore?

    init(services: AppServices, store: AppStore) {
        self.services = services
        self.store = store
    }

    public var isDirty: Bool { text != savedText }

    public var jsonError: JsonFormatter.SyntaxError? {
        kind == .json ? JsonFormatter.lint(text) : nil
    }

    /// Reloads from the store; unsaved edits are kept.
    func reload() {
        guard let pad = try? services.scratchpad.get() else { return }
        kind = pad.kind
        if !isDirty, pad.body != savedText {
            savedText = pad.body
            text = pad.body
            autosave.cancel()
        }
    }

    public func flush() async {
        autosave.cancel()
        guard isDirty else { return }
        let body = text
        await write {
            try self.services.scratchpad.setBody(body)
            self.savedText = body
        }
    }

    public func format() { applyReformat(minify: false) }

    public func minify() { applyReformat(minify: true) }

    public func setKind(_ kind: NoteKind) async {
        autosave.cancel()
        let body = text
        await write {
            self.kind = try self.services.scratchpad.setKind(kind, body: body).kind
            self.savedText = body
        }
    }

    public func clear() async {
        autosave.cancel()
        await write {
            try self.services.scratchpad.clear()
            self.savedText = ""
            self.text = ""
            self.autosave.cancel()
        }
    }

    /// Turns the text into a root note titled `title` and empties the pad; on any error (a taken
    /// or invalid title, JSON over 5 MB) the pad is left as it is.
    @discardableResult
    public func saveAsNote(title: String) async -> Note? {
        autosave.cancel()
        var note: Note?
        await write {
            note = try self.services.scratchpad.saveAsNote(title: title, body: self.text)
            self.savedText = ""
            self.text = ""
            self.autosave.cancel()
        }
        if note == nil, isDirty { autosave.schedule { [weak self] in await self?.flush() } }
        return note
    }

    private func applyReformat(minify: Bool) {
        switch reformat(text, minify: minify) {
        case .success(let output):
            errorMessage = nil
            text = output
        case .failure(let error):
            errorMessage = error.message
        }
    }

    private func write(_ change: () throws -> Void) async {
        do {
            try change()
            errorMessage = nil
        } catch {
            errorMessage = message(error)
            return
        }
        await store?.changed()
    }
}
