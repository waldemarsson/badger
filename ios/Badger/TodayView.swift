import BadgerCore
import SwiftUI

/// Today: tasks needing attention, the incoming (or a past) handover, and today's handover.
struct TodayView: View {
    let today: TodayViewModel
    let tasks: TasksViewModel
    let sync: () async -> Void
    @State private var adding = false
    @State private var newTitle = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                attentionSection
                handoverSection
                TodayHandoverEditor(today: today)
                if today.errorMessage != nil || tasks.errorMessage != nil {
                    ErrorText(message: today.errorMessage ?? tasks.errorMessage, identifier: "today.error")
                }
            }
            .accessibilityIdentifier("screen.today")
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Today")
            .refreshable { await sync() }
            .safeAreaInset(edge: .bottom) {
                UndoToast(pending: today.pendingUndo, undo: today.undo)
            }
        }
    }

    private var attentionSection: some View {
        Section {
            if adding {
                TextField("New task due today", text: $newTitle)
                    .focused($addFocused)
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("today.addField")
            }
            if today.tasks.isEmpty && !adding {
                Label("All caught up", systemImage: "checkmark.seal")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("today.tasks.empty")
            }
            ForEach(today.tasks) { task in
                TaskRow(task: task, now: today.now) {
                    Task { await today.complete(task) }
                }
            }
        } header: {
            HStack {
                Text("Needs attention")
                Spacer()
                Button {
                    adding.toggle()
                    addFocused = adding
                } label: {
                    Image(systemName: adding ? "xmark.circle" : "plus.circle.fill").font(.title3)
                }
                .accessibilityLabel(adding ? "Cancel new task" : "Add a task due today")
                .accessibilityIdentifier("today.add")
            }
        }
    }

    private func add() {
        let input = TaskInput(title: newTitle, dueDate: today.now.date.description)
        // An invalid title still goes through `create`, which shows why.
        if tasks.problem(with: input) == nil {
            newTitle = ""
            adding = false
        }
        Task { await tasks.create(input) }
    }

    @ViewBuilder private var handoverSection: some View {
        if let handover = today.shownHandover {
            Section {
                if handover.dismissedAt != nil {
                    Label("Dismissed", systemImage: "eye.slash")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("handover.dismissedBadge")
                }
                ForEach(Array(HandoverRepository.lines(of: handover.body).enumerated()), id: \.offset) { _, line in
                    HandoverLine(line: line) { index in
                        Task { await today.toggleIncomingCheckbox(index) }
                    }
                }
                if today.historyIndex == nil {
                    Button("Dismiss", role: .destructive) {
                        Task { await today.dismissIncoming() }
                    }
                    .accessibilityIdentifier("handover.dismiss")
                }
            } header: {
                handoverHeader(
                    today.historyIndex == nil
                        ? "Handover from \(TaskLists.formatDay(handover.date, now: today.now))"
                        : TaskLists.formatDay(handover.date, now: today.now))
            }
        } else if today.canShowOlder {
            Section {
                Text("No incoming handover")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("handover.none")
            } header: {
                handoverHeader("Handover")
            }
        }
    }

    private func handoverHeader(_ title: String) -> some View {
        HStack {
            Text(title).accessibilityIdentifier("handover.title")
            Spacer()
            Button {
                today.showOlder()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!today.canShowOlder)
            .accessibilityLabel("Older handover")
            .accessibilityIdentifier("handover.older")
            Button {
                today.showNewer()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!today.canShowNewer)
            .accessibilityLabel("Newer handover")
            .accessibilityIdentifier("handover.newer")
        }
    }
}

/// A handover line: plain text, or a checkbox that ticks when tapped.
private struct HandoverLine: View {
    let line: HandoverRepository.Line
    let toggle: (Int) -> Void

    var body: some View {
        if let index = line.checkbox {
            Button {
                toggle(index)
            } label: {
                Label {
                    Text(line.text)
                        .strikethrough(line.ticked)
                        .foregroundStyle(line.ticked ? .secondary : .primary)
                } icon: {
                    Image(systemName: line.ticked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(line.ticked ? Color.accentColor : .secondary)
                }
            }
            .accessibilityValue(line.ticked ? "checked" : "unchecked")
            .accessibilityIdentifier("handover.checkbox.\(index)")
        } else if !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
            Text(line.text)
        }
    }
}

/// Today's handover, saved as you type (and on leaving the field, the tab or the app). Clearing
/// it deletes it. An edit that runs past midnight is saved to the day it was started on.
private struct TodayHandoverEditor: View {
    let today: TodayViewModel
    @State private var draft = ""
    @State private var draftDate = ""
    /// What `draftDate`'s handover holds, as far as this editor knows.
    @State private var saved = ""
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section("Today's handover") {
            TextField("What should tomorrow know?", text: $draft, axis: .vertical)
                .lineLimit(4...)
                .focused($focused)
                .accessibilityIdentifier("handover.editor")
        }
        .onAppear(perform: load)
        .onDisappear(perform: flush)
        .onChange(of: focused) { _, isFocused in
            if !isFocused { flush() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { flush() }
        }
        .onChange(of: today.now.date) {
            flush()
            load()
        }
        .onChange(of: today.handoverText) {
            if !focused { load() }
        }
        .task(id: draft) {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { flush() }
        }
    }

    private func load() {
        draft = today.handoverText
        saved = draft
        draftDate = today.now.date.description
    }

    private func flush() {
        let text = draft
        let date = draftDate
        guard !date.isEmpty, text != saved else { return }
        saved = text
        Task { await today.saveHandover(text, date: date) }
    }
}
