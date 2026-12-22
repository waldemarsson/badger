import BadgerCore
import SwiftUI

/// Tasks, top to bottom (DESIGN-CONTRACT §4): sent reminders, quick add, scope, grouped open tasks
/// and the folded completed ones.
struct TasksView: View {
    let store: AppStore
    @Bindable var tasks: TasksViewModel
    let sync: () async -> Void
    @Environment(AppNavigator.self) private var nav
    @State private var newTitle = ""
    @State private var quickAddError: String?
    @State private var showCompleted = false
    @FocusState private var addFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                reminderStrip
                quickAdd
                Picker("Show", selection: $tasks.scope) {
                    ForEach(TaskLists.Scope.allCases, id: \.self) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("tasks.scope")
                .flatRow(top: Spacing.xs, bottom: Spacing.sm, separator: false)
                if let empty = tasks.emptyText {
                    emptyState(empty)
                }
                ForEach(tasks.groups, id: \.group) { group in
                    Section {
                        ForEach(group.items) { task in
                            row(task, in: group.group) { Task { await tasks.complete(task) } }
                        }
                    } header: {
                        SectionHeader(
                            title: group.group.label, tone: Tone(group.group), count: group.items.count,
                            titleIdentifier: "tasks.group.\(group.group.rawValue)")
                    }
                }
                completedSection
            }
            .flatList()
            .accessibilityIdentifier("screen.tasks")
            .navigationTitle("Tasks")
            .navigationSubtitle(eyebrow)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar { SyncStatusToolbarItem(settings: store.settings) }
            .refreshable { await sync() }
            .contentMargins(.bottom, TabBottomOverlay.scrollClearance, for: .scrollContent)
            .overlay(alignment: .bottom) {
                TabBottomOverlay(pendingUndo: tasks.pendingUndo, undo: tasks.undo)
            }
            .sensoryFeedback(.success, trigger: tasks.completionFeedback)
            .sensoryFeedback(.impact(weight: .light), trigger: tasks.rescheduleFeedback)
            .onChange(of: newTitle) { _, _ in quickAddError = nil }
        }
    }

    /// `6 open · 1 overdue`.
    private var eyebrow: String {
        let counts = TaskLists.grouped(tasks.all, now: tasks.now)
        let overdue = counts.first { $0.group == .overdue }?.items.count ?? 0
        return "\(tasks.counts.all) open" + (overdue > 0 ? " · \(overdue) overdue" : "")
    }

    private func row(_ task: TaskItem, in section: TaskLists.Group, toggle: @escaping () -> Void) -> some View {
        let pastDue = TaskLists.isPastDue(task, now: tasks.now)
        return TaskRow(
            task: task, now: tasks.now, section: section, noteTitle: tasks.linkedNoteTitle(task),
            openNote: task.noteSyncId.map { id in { nav.showNote(syncId: id, store: store) } },
            reschedule: task.done ? nil : { choice in Task { await tasks.reschedule(task, choice) } }, toggle: toggle
        )
        .onTapGesture { nav.openTask(id: task.id) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !task.done {
                Button {
                    Task { await tasks.complete(task) }
                } label: {
                    Label("Complete", systemImage: "checkmark")
                }
                .tint(Color.theme.success)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !task.done {
                Button {
                    Task { await tasks.reschedule(task, .tomorrow) }
                } label: {
                    Label("Tomorrow", systemImage: "sunrise")
                }
                .tint(Color.theme.accent)
            }
        }
        .contextMenu {
            if !task.done {
                Menu("Reschedule", systemImage: "calendar") {
                    RescheduleMenuContent(
                        choices: RescheduleChoice.rowChoices(for: task, now: tasks.now), now: tasks.now
                    ) { choice in
                        Task { await tasks.reschedule(task, choice) }
                    }
                }
            }
        }
        .accessibilityAction(named: "Edit") { nav.openTask(id: task.id) }
        .flatRow(top: 0, bottom: 0)
        .listRowInsets(
            EdgeInsets(top: 0, leading: Spacing.md, bottom: 0, trailing: pastDue ? Spacing.sm : Spacing.rowX))
    }

    @ViewBuilder private var reminderStrip: some View {
        let sent = TaskLists.sentReminders(tasks.all)
        if !sent.isEmpty {
            ReminderStrip(
                sent: sent, now: tasks.now, snooze: tasks.snooze, reschedule: tasks.reschedule, dismiss: tasks.dismiss
            )
            .flatRow(top: Spacing.sm, bottom: Spacing.sm, separator: false)
        }
    }

    /// A 44 pt field outlined in `accent` while focused, with where the task will land.
    private var quickAdd: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: "plus")
                    .foregroundStyle(addFocused ? Color.theme.accent : Color.theme.ink3)
                    .accessibilityHidden(true)
                TextField("Add a task", text: $newTitle)
                    .font(.theme.body)
                    .focused($addFocused)
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("tasks.addField")
            }
            .padding(.horizontal, Spacing.md)
            .frame(minHeight: HitTarget.minimum)
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(
                        addFocused ? Color.theme.accent : Color.theme.controlBorder, lineWidth: addFocused ? 1.5 : 1)
            )
            if !newTitle.isEmpty {
                let plan = quickAddPlan
                QuickAddPreview(
                    dueDate: plan.dueDate,
                    dueTime: plan.dueTime,
                    hasDueReminder: !plan.reminders.isEmpty,
                    repeatLabel: plan.repeatLabel,
                    matchedPhrase: plan.matchedPhrase,
                    fallbackLabel: dueHint,
                    now: tasks.now,
                    showReturnHint: true,
                    identifier: "tasks.addHint")
            }
            ErrorText(message: quickAddError ?? tasks.errorMessage, identifier: "tasks.error")
        }
        .flatRow(top: Spacing.xs, bottom: Spacing.sm, separator: false)
    }

    private var scopeFallbackDate: LocalDate? {
        switch tasks.scope {
        case .today: tasks.now.date
        case .tomorrow: tasks.now.date.adding(days: 1)
        case .all, .week: nil
        }
    }

    private var quickAddPlan: TimePhrases.QuickAddPlan {
        TimePhrases.planQuickAdd(newTitle, now: tasks.now, fallbackDueDate: scopeFallbackDate)
    }

    private var dueHint: String {
        switch tasks.scope {
        case .today: "Due today"
        case .tomorrow: "Due tomorrow"
        case .all, .week: "No due date"
        }
    }

    private func emptyState(_ text: String) -> some View {
        ContentUnavailableView {
            Label {
                Text(text).font(.theme.headline).foregroundStyle(Color.theme.ink)
            } icon: {
                Image(systemName: "checkmark.seal").font(.system(size: 34)).foregroundStyle(Color.theme.ink3)
            }
        } description: {
            if tasks.scope != .all {
                Text("Tasks show up here when they're due. Add one above, or switch to All.")
                    .font(.theme.subhead)
                    .foregroundStyle(Color.theme.ink2)
            }
        } actions: {
            if tasks.scope != .all {
                Button("Show all tasks") { tasks.scope = .all }
                    .buttonStyle(.compactBordered)
                    .accessibilityIdentifier("tasks.showAll")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tasks.empty")
        .flatRow(separator: false)
    }

    @ViewBuilder private var completedSection: some View {
        let completed = tasks.completed.thisWeek + tasks.completed.older
        if !completed.isEmpty {
            Section {
                Button {
                    showCompleted.toggle()
                } label: {
                    HStack {
                        Text("Completed (\(completed.count))")
                            .font(.theme.body.weight(.semibold))
                            .foregroundStyle(Color.theme.ink2)
                        Spacer(minLength: Spacing.sm)
                        Image(systemName: showCompleted ? "chevron.down" : "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(Color.theme.ink2)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: HitTarget.minimum)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showCompleted ? "expanded" : "collapsed")
                .accessibilityIdentifier("tasks.completed")
                .flatRow(top: 0, bottom: 0)
                if showCompleted {
                    ForEach(completed) { task in
                        row(task, in: .done) { Task { await tasks.reopen(task) } }
                    }
                }
            }
        }
    }

    /// Natural-language quick add; falls back to the active scope's due date when no phrase matches.
    private func add() {
        let plan = quickAddPlan
        if let problem = plan.validationError {
            quickAddError = problem
            return
        }
        let input = plan.taskInput
        if let problem = tasks.problem(with: input) {
            quickAddError = problem
            return
        }
        newTitle = ""
        quickAddError = nil
        let reminders = plan.reminders
        Task { await tasks.create(input, reminders: reminders) }
    }
}
