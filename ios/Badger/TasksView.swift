import BadgerCore
import SwiftUI

/// Tasks: scope picker, sent reminders, quick add, grouped open tasks and the completed ones.
struct TasksView: View {
    @Bindable var tasks: TasksViewModel
    let sync: () async -> Void
    @State private var newTitle = ""
    @State private var editing: TaskItem?
    @State private var showCompleted = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Show", selection: $tasks.scope) {
                        ForEach(TaskLists.Scope.allCases, id: \.self) { scope in
                            Text(scope.label).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("tasks.scope")
                }
                sentReminders
                Section {
                    TextField("Add a task", text: $newTitle)
                        .submitLabel(.done)
                        .onSubmit(add)
                        .accessibilityIdentifier("tasks.addField")
                    ErrorText(message: tasks.errorMessage, identifier: "tasks.error")
                }
                if let empty = tasks.emptyText {
                    Text(empty)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("tasks.empty")
                }
                ForEach(tasks.groups, id: \.group) { group in
                    Section {
                        ForEach(group.items) { task in
                            row(task) { Task { await tasks.complete(task) } }
                        }
                    } header: {
                        Text(group.group.label).accessibilityIdentifier("tasks.group.\(group.group.rawValue)")
                    }
                }
                completedSection
            }
            .accessibilityIdentifier("screen.tasks")
            .navigationTitle("Tasks")
            .refreshable { await sync() }
            .safeAreaInset(edge: .bottom) {
                UndoToast(pending: tasks.pendingUndo, undo: tasks.undo)
            }
            .sheet(item: $editing) { task in
                TaskDetailView(tasks: tasks, taskId: task.id)
            }
        }
    }

    private func row(_ task: TaskItem, toggle: @escaping () -> Void) -> some View {
        TaskRow(task: task, now: tasks.now, toggle: toggle)
            .onTapGesture { editing = task }
            .accessibilityAction(named: "Edit") { editing = task }
    }

    /// Open tasks' sent reminders, with Snooze and Dismiss.
    @ViewBuilder private var sentReminders: some View {
        let sent = tasks.all.filter { !$0.done }.flatMap { task in
            task.reminders.filter { $0.state == .sent }.map { (task, $0) }
        }
        if !sent.isEmpty {
            Section("Reminders") {
                ForEach(sent, id: \.1.id) { task, reminder in
                    HStack {
                        Label(task.title, systemImage: "bell.badge.fill")
                            .symbolRenderingMode(.multicolor)
                        Spacer()
                        Menu("Snooze") {
                            ForEach(SnoozeChoice.allCases, id: \.self) { choice in
                                Button(choice.label) { Task { await tasks.snooze(reminder, choice) } }
                            }
                        }
                        .accessibilityIdentifier("reminder.snooze.\(task.title)")
                        Button("Dismiss") { Task { await tasks.dismiss(reminder) } }
                            .accessibilityIdentifier("reminder.dismiss.\(task.title)")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder private var completedSection: some View {
        let completed = tasks.completed.thisWeek + tasks.completed.older
        if !completed.isEmpty {
            Section {
                DisclosureGroup(isExpanded: $showCompleted) {
                    ForEach(completed) { task in
                        row(task) { Task { await tasks.reopen(task) } }
                    }
                } label: {
                    Text("Completed (\(completed.count))")
                }
                .accessibilityIdentifier("tasks.completed")
            }
        }
    }

    /// Plain title; due today or tomorrow when that scope is showing.
    private func add() {
        let title = newTitle
        let day: LocalDate? =
            switch tasks.scope {
            case .today: tasks.now.date
            case .tomorrow: tasks.now.date.adding(days: 1)
            case .all, .week: nil
            }
        Task {
            if await tasks.create(TaskInput(title: title, dueDate: day?.description)) {
                newTitle = ""
            }
        }
    }
}
