import BadgerCore
import SwiftUI
import UIKit

/// Notes (DESIGN-CONTRACT §3 "Notes tree row"): the folder tree in the Mac's manual order — in
/// each folder its pinned notes, its other notes, then its subfolders — with create, rename, pin,
/// move, sibling reorder, duplicate, copy and delete.
struct NotesView: View {
    let store: AppStore
    let notes: NotesViewModel
    let sync: () async -> Void
    @Environment(AppNavigator.self) private var nav
    @State private var renaming: NoteTree.Node?
    @State private var newName = ""
    @State private var moving: NoteTree.Node?
    @State private var deleting: NoteTree.Node?

    var body: some View {
        @Bindable var nav = nav
        NavigationStack(path: $nav.notesPath) {
            Group {
                if notes.isEmpty {
                    emptyState
                        .accessibilityIdentifier("screen.notes")
                        .overlay(alignment: .bottom) {
                            TabBottomOverlay()
                        }
                } else {
                    tree
                        .accessibilityIdentifier("screen.notes")
                        .contentMargins(.bottom, TabBottomOverlay.scrollClearance, for: .scrollContent)
                        .overlay(alignment: .bottom) {
                            TabBottomOverlay()
                        }
                }
            }
            .background(Color.theme.bg)
            .navigationTitle("Notes")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !notes.isEmpty {
                        EditButton().accessibilityIdentifier("notes.edit")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await createFolder(in: nil) }
                    } label: {
                        Image(systemName: "folder.badge.plus").minimumHitTarget()
                    }
                    .accessibilityLabel("New folder")
                    .accessibilityIdentifier("notes.newFolder")
                }
                SyncStatusToolbarItem(settings: store.settings)
            }
            .navigationDestination(for: NoteRoute.self) { route in
                NoteDetailView(store: store, route: route) { nav.notesPath.append($0) }
            }
            .alert(renameTitle, isPresented: isPresent($renaming), presenting: renaming) { node in
                TextField("Name", text: $newName)
                    .accessibilityIdentifier("notes.renameField")
                Button("Rename") { Task { await rename(node) } }
                    .accessibilityIdentifier("notes.renameSave")
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                deleteTitle, isPresented: isPresent($deleting), titleVisibility: .visible, presenting: deleting
            ) { node in
                Button("Delete", role: .destructive) { Task { await delete(node) } }
                    .accessibilityIdentifier("notes.confirmDelete")
            } message: { node in
                if case .folder = node {
                    Text("Its notes and folders move up a level.")
                }
            }
            .sheet(item: $moving) { node in
                MoveFolderSheet(folders: notes.folders, moving: node) { target in
                    Task { await move(node, to: target) }
                }
                .presentationDetents([.medium])
            }
        }
    }

    private var tree: some View {
        List {
            ErrorBanner(message: notes.errorMessage, identifier: "notes.error")
                .flatRow(separator: false)
            ForEach(notes.rows) { row in
                // Padding, not row insets: `flatRow`'s own insets would win.
                rowView(row)
                    .padding(.leading, CGFloat(row.depth) * 16)
                    .flatRow(top: 0, bottom: 0)
            }
            .onMove(perform: reorder)
        }
        .flatList()
        .refreshable { await sync() }
    }

    @ViewBuilder private func rowView(_ row: NoteTree.Row) -> some View {
        switch row.node {
        case .note(let note):
            NavigationLink(value: NoteRoute(id: note.id)) {
                NoteRow(note: note)
            }
            .contextMenu { noteMenu(note) }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = row.node }
                Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin") {
                    Task { await notes.setPinned(note, !note.pinned) }
                }
                .tint(Color.theme.pin)
            }
            .accessibilityIdentifier("notes.note.\(note.title)")
        case .folder(let folder):
            Button {
                notes.toggleExpanded(folder)
            } label: {
                FolderRow(
                    folder: folder, expanded: notes.expanded.contains(folder.id),
                    count: NoteTree.children(of: folder.id, notes: notes.notes, folders: notes.folders).count)
            }
            .buttonStyle(.plain)
            .contextMenu { folderMenu(folder) }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = row.node }
            }
            .accessibilityValue(notes.expanded.contains(folder.id) ? "expanded" : "collapsed")
            .accessibilityIdentifier("notes.folder.\(folder.name)")
        }
    }

    @ViewBuilder private func noteMenu(_ note: NoteSummary) -> some View {
        Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin") {
            Task { await notes.setPinned(note, !note.pinned) }
        }
        Button("Move to folder…", systemImage: "folder") { moving = .note(note) }
        Button("Rename", systemImage: "pencil") { startRename(.note(note)) }
        Button("Duplicate", systemImage: "plus.square.on.square") { Task { await notes.duplicate(note) } }
        Button("Copy as Markdown", systemImage: "doc.on.doc") {
            if let body = notes.body(of: note) { UIPasteboard.general.string = body }
        }
        let other: NoteKind = note.kind == .json ? .markdown : .json
        Button(other == .json ? "Switch to JSON" : "Switch to Markdown", systemImage: "arrow.left.arrow.right") {
            Task { await notes.setKind(note, other) }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = .note(note) }
    }

    @ViewBuilder private func folderMenu(_ folder: Folder) -> some View {
        Button("New note here", systemImage: "plus") { Task { await createNote(in: folder.id) } }
        Button("New folder here", systemImage: "folder.badge.plus") { Task { await createFolder(in: folder.id) } }
        Button("Move to folder…", systemImage: "folder") { moving = .folder(folder) }
        Button("Rename", systemImage: "pencil") { startRename(.folder(folder)) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = .folder(folder) }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text("No notes yet").font(.theme.headline).foregroundStyle(Color.theme.ink)
            } icon: {
                Image(systemName: "note.text").font(.system(size: 34)).foregroundStyle(Color.theme.ink3)
            }
        } description: {
            Text("Notes and folders from your Mac sync here.")
                .font(.theme.subhead)
                .foregroundStyle(Color.theme.ink2)
        } actions: {
            HStack {
                Button("New note") { Task { await createNote(in: nil) } }
                    .buttonStyle(.compactFilled)
                    .accessibilityIdentifier("notes.empty.newNote")
                Button("New folder") { Task { await createFolder(in: nil) } }
                    .buttonStyle(.compactBordered)
                    .accessibilityIdentifier("notes.empty.newFolder")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notes.empty")
    }

    private var renameTitle: String {
        if case .folder? = renaming { "Folder name" } else { "Note title" }
    }

    private var deleteTitle: String {
        switch deleting {
        case .note(let note)?: "Delete “\(note.title)”?"
        case .folder(let folder)?: "Delete folder “\(folder.name)”?"
        case nil: ""
        }
    }

    // MARK: Actions

    private func createNote(in folderId: Int64?) async {
        if let note = await notes.createNote(in: folderId) {
            nav.notesPath.append(NoteRoute(id: note.id, mode: .edit))
        }
    }

    /// A `New folder` named right away.
    private func createFolder(in parentId: Int64?) async {
        if let folder = await notes.createFolder(in: parentId) { startRename(.folder(folder)) }
    }

    private func startRename(_ node: NoteTree.Node) {
        switch node {
        case .note(let note): newName = note.title
        case .folder(let folder): newName = folder.name
        }
        renaming = node
    }

    private func rename(_ node: NoteTree.Node) async {
        switch node {
        case .note(let note): await notes.renameNote(note, to: newName)
        case .folder(let folder): await notes.renameFolder(folder, to: newName)
        }
    }

    private func move(_ node: NoteTree.Node, to folderId: Int64?) async {
        switch node {
        case .note(let note): await notes.moveNote(note, to: folderId)
        case .folder(let folder): await notes.moveFolder(folder, to: folderId)
        }
    }

    private func delete(_ node: NoteTree.Node) async {
        switch node {
        case .note(let note): await notes.delete(note)
        case .folder(let folder): await notes.deleteFolder(folder)
        }
    }

    /// A drag in Edit mode reorders the row among its siblings of the same kind (and, for notes,
    /// the same pin group); it never changes the folder (that is Move to folder…).
    private func reorder(from source: IndexSet, to destination: Int) {
        var rows = notes.rows
        guard let first = source.first, source.count == 1 else { return }
        let moved = rows[first].node
        rows.move(fromOffsets: source, toOffset: destination)
        switch moved {
        case .note(let note):
            let siblings = rows.compactMap { row -> Int64? in
                guard case .note(let other) = row.node, other.folderId == note.folderId, other.pinned == note.pinned
                else { return nil }
                return other.id
            }
            guard let index = siblings.firstIndex(of: note.id) else { return }
            Task { await notes.moveNote(note, to: note.folderId, index: index) }
        case .folder(let folder):
            let siblings = rows.compactMap { row -> Int64? in
                guard case .folder(let other) = row.node, other.parentId == folder.parentId else { return nil }
                return other.id
            }
            guard let index = siblings.firstIndex(of: folder.id) else { return }
            Task { await notes.moveFolder(folder, to: folder.parentId, index: index) }
        }
    }
}

/// Bold one-line title and excerpt; `pin.fill` when pinned; JSON notes show a badge, no excerpt.
private struct NoteRow: View {
    let note: NoteSummary

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if note.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(Color.theme.pin)
                            .accessibilityLabel("Pinned")
                    }
                    Text(note.title)
                        .font(.theme.headline)
                        .foregroundStyle(Color.theme.ink)
                        .lineLimit(1)
                    if note.kind == .json { JSONBadge() }
                }
                if note.kind == .markdown, !note.excerpt.isEmpty {
                    Text(note.excerpt)
                        .font(.theme.footnote)
                        .foregroundStyle(Color.theme.ink2)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Spacing.rowY)
        .frame(minHeight: HitTarget.minimum)
        .contentShape(.rect)
    }
}

/// Disclosure chevron, `folder` in `accent`, name and how many items it holds.
private struct FolderRow: View {
    let folder: Folder
    let expanded: Bool
    let count: Int

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(Color.theme.ink3)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 12)
                .accessibilityHidden(true)
            Image(systemName: "folder")
                .foregroundStyle(Color.theme.accent)
                .accessibilityHidden(true)
            Text(folder.name)
                .font(.theme.body)
                .foregroundStyle(Color.theme.ink)
                .lineLimit(1)
            Text("\(count)")
                .font(.theme.caption)
                .foregroundStyle(Color.theme.ink2)
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .background(Color.theme.surfaceAlt, in: .capsule)
            Spacer(minLength: 0)
        }
        .frame(minHeight: HitTarget.minimum)
        .contentShape(.rect)
    }
}

/// `JSON` on `accentTint`.
struct JSONBadge: View {
    var body: some View {
        Text("JSON")
            .font(.theme.caption)
            .foregroundStyle(Color.theme.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.theme.accentTint, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
            .accessibilityIdentifier("badge.json")
    }
}

/// Picks the folder a note or folder moves to: the top level or any folder (a folder can't move
/// into itself or below itself).
struct MoveFolderSheet: View {
    let folders: [Folder]
    let moving: NoteTree.Node
    let pick: (Int64?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                choice(nil, name: "Notes (top level)", depth: 0)
                ForEach(targets, id: \.folder.id) { target in
                    choice(target.folder.id, name: target.folder.name, depth: target.depth)
                }
            }
            .flatList()
            .accessibilityIdentifier("screen.moveFolder")
            .navigationTitle("Move to folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("move.cancel")
                }
            }
        }
    }

    private var current: Int64? {
        switch moving {
        case .note(let note): note.folderId
        case .folder(let folder): folder.parentId
        }
    }

    /// Every folder in tree order with its depth, minus the moving folder's subtree.
    private var targets: [(folder: Folder, depth: Int)] {
        var out: [(Folder, Int)] = []
        var skip: Int64?
        if case .folder(let folder) = moving { skip = folder.id }
        func walk(_ parentId: Int64?, _ depth: Int) {
            for folder in folders.filter({ $0.parentId == parentId }).sorted(by: {
                ($0.position, $0.id) < ($1.position, $1.id)
            })
            where folder.id != skip {
                out.append((folder, depth))
                walk(folder.id, depth + 1)
            }
        }
        walk(nil, 0)
        return out
    }

    private func choice(_ id: Int64?, name: String, depth: Int) -> some View {
        Button {
            pick(id)
            dismiss()
        } label: {
            HStack(spacing: Spacing.sm) {
                Image(systemName: id == nil ? "tray" : "folder").foregroundStyle(Color.theme.accent)
                Text(name).font(.theme.body).foregroundStyle(Color.theme.ink)
                Spacer(minLength: 0)
                if id == current {
                    Image(systemName: "checkmark").foregroundStyle(Color.theme.accent)
                }
            }
            .padding(.leading, CGFloat(depth) * 16)
            .frame(minHeight: HitTarget.minimum)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .flatRow()
        .accessibilityIdentifier("move.target.\(name)")
    }
}

/// A binding that is true while `item` is set (alerts and dialogs that present an item).
func isPresent<T>(_ item: Binding<T?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}
