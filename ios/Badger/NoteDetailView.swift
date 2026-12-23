import BadgerCore
import SwiftUI
import UIKit

/// One note, pushed over the tab bar (DESIGN-CONTRACT §3 "Note reader" / "Note editor"): title,
/// toolbar `Edit`/`Done` (Markdown) and `⋯` kind switch, then the Read view or a plain `TextEditor`.
/// Edits save after a pause and right away on Back, `Done`, another note or the app leaving the
/// foreground.
struct NoteDetailView: View {
    let store: AppStore
    let route: NoteRoute
    /// Pushes another note on this tab's stack (wikilinks, backlinks).
    let push: (NoteRoute) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let editor = store.editor, editor.note.id == route.id, let tasks = store.tasks,
                let search = store.search
            {
                NoteEditorScreen(
                    store: store, editor: editor, folderPath: store.notes?.folderPath(editor.note.folderId) ?? [],
                    tasks: tasks,
                    search: search, push: push)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.theme.bg)
        .toolbar(.hidden, for: .tabBar)
        // Runs again when a pushed note is popped, so this one reopens.
        .onAppear {
            guard store.editor?.note.id != route.id else { return }
            Task {
                if await store.openNote(id: route.id, mode: route.mode) == nil { dismiss() }
            }
        }
        .onDisappear {
            Task { await store.editor?.flush() }
        }
        .onChange(of: store.editor?.isMissing) { _, missing in
            if missing == true { dismiss() }
        }
    }
}

private struct NoteEditorScreen: View {
    let store: AppStore
    @Bindable var editor: NoteEditorViewModel
    let folderPath: [String]
    let tasks: TasksViewModel
    let search: SearchViewModel
    let push: (NoteRoute) -> Void
    @Environment(AppNavigator.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var titleError: String?
    @State private var isRenaming = false
    @State private var confirmDelete = false
    @State private var moving = false
    @FocusState private var titleFocused: Bool

    init(
        store: AppStore, editor: NoteEditorViewModel, folderPath: [String], tasks: TasksViewModel,
        search: SearchViewModel, push: @escaping (NoteRoute) -> Void
    ) {
        self.store = store
        self.editor = editor
        self.folderPath = folderPath
        self.tasks = tasks
        self.search = search
        self.push = push
        _title = State(initialValue: editor.note.title)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if editor.kind == .json, editor.text.utf8.count <= NoteRepository.maxJSONBytes {
                HStack {
                    JSONTools(format: editor.format, minify: editor.minify, prefix: "note")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.rowX)
                .padding(.bottom, Spacing.sm)
            }
            if let titleError {
                ErrorBanner(message: titleError, identifier: "note.titleError")
                    .padding(.horizontal, Spacing.rowX)
                    .padding(.bottom, Spacing.sm)
            } else if let error = editor.errorMessage, editor.kind == .markdown {
                ErrorBanner(message: error, identifier: "note.error")
                    .padding(.horizontal, Spacing.rowX)
                    .padding(.bottom, Spacing.sm)
            }
            content
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .onAppear { title = editor.note.title }
        .onDisappear {
            let wanted = title
            let ed = editor
            Task {
                if !ed.isMissing, wanted != ed.note.title {
                    await ed.rename(to: wanted)
                }
                await ed.flush()
            }
        }
        .onChange(of: editor.note.id) { _, _ in
            title = editor.note.title
            titleError = nil
        }
        .onChange(of: editor.note.title) { _, fresh in
            if !titleFocused { title = fresh }
        }
        .onChange(of: titleFocused) { _, focused in
            if !focused { Task { await commitTitle() } }
        }
        .onChange(of: editor.mode) {
            Task { await editor.flush() }
        }
        .confirmationDialog("Delete “\(editor.note.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    await editor.delete()
                    dismiss()
                }
            }
            .accessibilityIdentifier("note.confirmDelete")
        }
        .sheet(isPresented: $moving) {
            MoveFolderSheet(folders: store.notes?.folders ?? [], moving: .note(NoteSummary(editor.note))) { target in
                Task {
                    await editor.flush()
                    await store.notes?.moveNote(NoteSummary(editor.note), to: target)
                }
            }
            .presentationDetents([.medium])
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            MicroText(eyebrow)
                .foregroundStyle(editor.note.pinned ? Color.theme.pin : Color.theme.ink2)
                .accessibilityIdentifier("note.eyebrow")
            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                if editor.kind == .markdown, editor.mode == .read {
                    Text(editor.note.title)
                        .font(.theme.largeTitle)
                        .foregroundStyle(Color.theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("note.title")
                } else {
                    TextField("Title", text: $title)
                        .font(.theme.largeTitle)
                        .foregroundStyle(Color.theme.ink)
                        .focused($titleFocused)
                        .submitLabel(.done)
                        .onSubmit { Task { await commitTitle() } }
                        .accessibilityIdentifier("note.title")
                }
                if editor.kind == .json { JSONBadge() }
            }
        }
        .padding(.horizontal, Spacing.rowX)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `Clients / Northwind · Edited Today 10:00`, or `Pinned · …`.
    private var eyebrow: String {
        let place = editor.note.pinned ? "Pinned" : folderPath.last ?? "Notes"
        return "\(place) · Edited \(TaskLists.formatWhen(editor.note.updatedAt, now: tasks.now))"
    }

    @discardableResult
    private func commitTitle() async -> Bool {
        guard !editor.isMissing, !isRenaming else { return titleError == nil }
        guard title != editor.note.title else {
            titleError = nil
            return true
        }
        isRenaming = true
        defer { isRenaming = false }
        let wanted = title
        if await editor.rename(to: wanted) {
            titleError = nil
            return true
        } else {
            titleError = editor.errorMessage
            editor.errorMessage = nil
            return false
        }
    }

    /// Saves the title and text, then opens a sheet; when they can't be saved, the error shows instead.
    private func openSaved(_ open: @escaping () -> Void) {
        Task {
            let titleSaved = await commitTitle()
            await editor.flush()
            if titleSaved, !editor.isDirty { open() }
        }
    }

    private func toggleMode() {
        Task {
            if editor.mode == .edit {
                let ok = await commitTitle()
                await editor.flush()
                if ok {
                    titleFocused = false
                    editor.mode = .read
                }
            } else {
                title = editor.note.title
                titleError = nil
                editor.mode = .edit
            }
        }
    }

    // MARK: Body

    @ViewBuilder private var content: some View {
        switch (editor.kind, editor.mode) {
        case (.json, _):
            if editor.text.utf8.count > NoteRepository.maxJSONBytes {
                oversized
            } else {
                JSONEditor(
                    text: $editor.text, error: editor.errorMessage ?? editor.jsonError?.message, prefix: "note")
            }
        case (.markdown, .edit):
            MarkdownEditor(text: $editor.text, identifier: "note.editor")
        case (.markdown, .read):
            NoteReaderView(
                document: editor.document, backlinks: editor.backlinks, linkedTasks: editor.linkedTasks,
                toggle: { index in Task { await editor.toggleCheckbox(index) } },
                openTag: { tag in nav.search(tag: tag, in: search) },
                openWikilink: { target in
                    Task {
                        if let note = await editor.follow(wikilink: target) {
                            push(NoteRoute(id: note.id, mode: note.body.isEmpty ? .edit : .read))
                        }
                    }
                },
                openBacklink: { push(NoteRoute(id: $0)) },
                openTask: { nav.openTask(id: $0.id) })
        }
    }

    /// A synced JSON note over the 5 MB limit: no editor, a way back to Markdown.
    private var oversized: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Banner(
                message: "\(NoteRepository.jsonTooLarge). Switch it to Markdown to read and edit it here.",
                systemImage: "exclamationmark.triangle.fill", tone: .danger
            )
            .accessibilityIdentifier("note.jsonTooLarge")
            Button("Switch to Markdown") { Task { await editor.setKind(.markdown) } }
                .buttonStyle(.compactFilled)
                .accessibilityIdentifier("note.switchToMarkdown")
            Spacer()
        }
        .padding(.horizontal, Spacing.rowX)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            saveState
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if editor.kind == .markdown {
                Button(editor.mode == .edit ? "Done" : "Edit", action: toggleMode)
                    .fontWeight(editor.mode == .edit ? .semibold : .regular)
                    .accessibilityIdentifier("note.toggleMode")
            }
            Button {
                Task { await editor.setPinned(!editor.note.pinned) }
            } label: {
                Image(systemName: editor.note.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(editor.note.pinned ? Color.theme.pin : Color.theme.ink2)
                    .minimumHitTarget()
            }
            .accessibilityLabel(editor.note.pinned ? "Unpin" : "Pin")
            .accessibilityIdentifier("note.pin")
            Menu {
                Button("New task…", systemImage: "plus.circle") {
                    openSaved { nav.newTask(noteSyncId: editor.note.syncId) }
                }
                .accessibilityIdentifier("note.newTask")
                Button("Link a task…", systemImage: "checklist") {
                    openSaved { nav.sheet = .linkTask(noteSyncId: editor.note.syncId) }
                }
                .accessibilityIdentifier("note.linkTask")
                Divider()
                Button(
                    editor.kind == .markdown ? "Switch to JSON" : "Switch to Markdown",
                    systemImage: editor.kind == .markdown ? "curlybraces" : "doc.text"
                ) {
                    let target: NoteKind = editor.kind == .markdown ? .json : .markdown
                    Task { await editor.setKind(target) }
                }
                .accessibilityIdentifier("note.switchKind")
                Button("Move to folder…", systemImage: "folder") { moving = true }
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    Task {
                        await editor.flush()
                        if let copy = await store.notes?.duplicate(NoteSummary(editor.note)) {
                            push(NoteRoute(id: copy.id))
                        }
                    }
                }
                Button("Copy as Markdown", systemImage: "doc.on.doc") { UIPasteboard.general.string = editor.text }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .accessibilityIdentifier("note.delete")
            } label: {
                Image(systemName: "ellipsis").minimumHitTarget()
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("note.menu")
        }
    }

    private var saveState: some View {
        Group {
            if editor.errorMessage != nil, editor.isDirty {
                Label("Not saved", systemImage: "exclamationmark.triangle").foregroundStyle(Color.theme.danger)
            } else if editor.isDirty {
                Label("Saving…", systemImage: "ellipsis").foregroundStyle(Color.theme.ink2)
            } else {
                Label("Saved", systemImage: "checkmark").foregroundStyle(Color.theme.success)
            }
        }
        .font(.theme.footnote)
        .labelStyle(.titleAndIcon)
        .accessibilityIdentifier("note.saveState")
    }
}

// MARK: Editors

/// Markdown source in a plain `TextEditor` with the keyboard accessory bar: `- [ ]`, `#`, `[[`,
/// a code fence, bold and hide keyboard.
struct MarkdownEditor: View {
    @Binding var text: String
    let identifier: String
    @State private var selection: TextSelection?
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .font(.theme.body)
            .foregroundStyle(Color.theme.ink)
            .scrollContentBackground(.hidden)
            .background(Color.theme.bg)
            .focused($focused)
            .padding(.horizontal, Spacing.rowX - 5)
            .accessibilityIdentifier(identifier)
            .toolbar {
                // One item: separate items overflow into a More menu on a 402 pt wide iPhone.
                ToolbarItem(placement: .keyboard) {
                    if focused {
                        HStack(spacing: 0) {
                            key("- [ ]", label: "Checkbox", id: "checkbox") { insert("- [ ] ") }
                            key("#", label: "Tag", id: "tag") { insert("#") }
                            key("[[", label: "Wikilink", id: "wikilink") { wrap("[[", "]]") }
                            key("{ }", label: "Code block", id: "code") { wrap("```\n", "\n```") }
                            key("B", label: "Bold", id: "bold") { wrap("**", "**") }
                            Spacer(minLength: Spacing.sm)
                            Button {
                                focused = false
                            } label: {
                                Image(systemName: "keyboard.chevron.compact.down").minimumHitTarget()
                            }
                            .accessibilityLabel("Hide keyboard")
                            .accessibilityIdentifier("keyboard.hide")
                        }
                    }
                }
            }
    }

    private func key(_ title: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.theme.body.weight(title == "B" ? .bold : .regular).monospaced())
                .padding(.horizontal, Spacing.xs)
                .minimumHitTarget()
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier("keyboard.\(id)")
    }

    private func insert(_ snippet: String) { wrap(snippet, "") }

    /// Puts `before` and `after` around the selection (or at the cursor; at the end without one).
    private func wrap(_ before: String, _ after: String) {
        var range = text.endIndex..<text.endIndex
        if case .selection(let selected)? = selection?.indices, selected.upperBound <= text.endIndex {
            range = selected
        }
        let inner = String(text[range])
        text.replaceSubrange(range, with: before + inner + after)
        let lower = text.index(range.lowerBound, offsetBy: before.count + inner.count, limitedBy: text.endIndex)
        if let lower { selection = TextSelection(insertionPoint: lower) }
    }
}

/// JSON source: a full-height plain monospace `TextEditor` on `codeBg` under the lint banner.
struct JSONEditor: View {
    @Binding var text: String
    let error: String?
    let prefix: String

    var body: some View {
        VStack(spacing: Spacing.sm) {
            if let error, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ErrorBanner(message: error, identifier: "\(prefix).jsonError")
            }
            TextEditor(text: $text)
                .font(.theme.mono)
                .foregroundStyle(Color.theme.ink)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .scrollContentBackground(.hidden)
                .padding(Spacing.sm)
                .background(Color.theme.codeBg, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(Color.theme.separator, lineWidth: 1)
                )
                .accessibilityIdentifier("\(prefix).jsonEditor")
        }
        .padding(.horizontal, Spacing.rowX)
        .padding(.bottom, Spacing.sm)
    }
}

/// Bordered compact `Format` and `Minify`.
struct JSONTools: View {
    let format: () -> Void
    let minify: () -> Void
    let prefix: String

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Button("Format", action: format)
                .buttonStyle(.compactBordered)
                .accessibilityIdentifier("\(prefix).format")
            Button("Minify", action: minify)
                .buttonStyle(.compactBordered)
                .accessibilityIdentifier("\(prefix).minify")
        }
    }
}
