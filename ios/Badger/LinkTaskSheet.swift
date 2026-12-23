import BadgerCore
import SwiftUI

/// Links existing tasks to a note, or unlinks them (DESIGN-CONTRACT §3 "Link a task"). Every tap
/// saves at once; the sheet stays open until `Done`.
struct LinkTaskSheet: View {
    let tasks: TasksViewModel
    let newTask: () -> Void
    @State private var picker: LinkTaskViewModel
    @Environment(\.dismiss) private var dismiss

    init(tasks: TasksViewModel, noteSyncId: String, newTask: @escaping () -> Void) {
        self.tasks = tasks
        self.newTask = newTask
        _picker = State(initialValue: LinkTaskViewModel(tasks: tasks, noteSyncId: noteSyncId))
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = picker.errorMessage {
                    ErrorBanner(message: error, identifier: "linkTask.error")
                        .flatRow(top: Spacing.xs, bottom: Spacing.xs, separator: false)
                }
                ForEach(picker.rows) { row in
                    Button {
                        Task { await picker.toggle(row) }
                    } label: {
                        LinkTaskRow(row: row, now: tasks.now)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(row.isLinked ? .isSelected : [])
                    .accessibilityIdentifier("linkTask.row.\(row.task.title)")
                    .flatRow()
                }
                if let state = picker.emptyState { empty(state).flatRow(separator: false) }
            }
            .flatList()
            .accessibilityIdentifier("screen.linkTask")
            .navigationTitle("Link a task")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $picker.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search tasks"
            )
            // Keeps Done on screen while searching.
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("linkTask.done")
                }
            }
        }
    }

    private func empty(_ state: LinkTaskViewModel.EmptyState) -> some View {
        let (title, icon) =
            switch state {
            case .noOpenTasks: ("No open tasks", "checklist")
            case .noMatch(let query): ("No tasks match “\(query)”", "magnifyingglass")
            }
        return ContentUnavailableView {
            Label {
                Text(title).font(.theme.headline).foregroundStyle(Color.theme.ink)
            } icon: {
                Image(systemName: icon).font(.system(size: 34)).foregroundStyle(Color.theme.ink3)
            }
        } actions: {
            if state == .noOpenTasks {
                Button("New task…", action: newTask)
                    .buttonStyle(.compactFilled)
                    .accessibilityIdentifier("linkTask.newTask")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("linkTask.empty")
    }
}

/// Title, then due and the other note it links; ticked when linked to this note.
private struct LinkTaskRow: View {
    let row: LinkTaskViewModel.Row
    let now: LocalDateTime

    var body: some View {
        let meta = TaskLists.rowMeta(row.task, in: nil, now: now)
        HStack(spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.task.title)
                    .font(.theme.body)
                    .strikethrough(row.task.done)
                    .foregroundStyle(row.task.done ? Color.theme.ink2 : Color.theme.ink)
                    .lineLimit(2)
                if meta.due != nil || row.otherNote != nil {
                    HStack(spacing: Spacing.sm) {
                        if let due = meta.due { Text(due).foregroundStyle(meta.dueTone.color) }
                        if let note = row.otherNote {
                            HStack(spacing: 4) {
                                Image(systemName: "link").accessibilityHidden(true)
                                Text(note).accessibilityLabel("Linked to \(note)")
                            }
                            .foregroundStyle(Color.theme.link)
                        }
                    }
                    .font(.theme.footnote)
                    .imageScale(.small)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if row.isLinked {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.theme.accent)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: HitTarget.minimum)
        .contentShape(.rect)
        // Else the separator starts at the second line's text.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}
