import BadgerCore
import SwiftUI

/// Today, top to bottom (DESIGN-CONTRACT §4): sent reminders, Needs attention, the incoming (or a
/// past) handover, today's handover and Hours. The gear pushes Settings.
struct TodayView: View {
    let store: AppStore
    let today: TodayViewModel
    let tasks: TasksViewModel
    let settings: SettingsViewModel
    let sync: () async -> Void
    let refresh: () async -> Void
    let showAllTasks: () -> Void
    @State private var adding = false
    @State private var newTitle = ""
    @FocusState private var addFocused: Bool
    @Environment(AppNavigator.self) private var nav
    /// What `Save as note` did with the shown handover (for that handover's date only).
    @State private var savedHandover: (date: String, result: Result<Note, BadgerError>)?

    var body: some View {
        NavigationStack {
            List {
                reminderStrip
                if today.errorMessage != nil || tasks.errorMessage != nil {
                    ErrorBanner(message: today.errorMessage ?? tasks.errorMessage, identifier: "today.error")
                        .flatRow(separator: false)
                }
                attentionSection
                handoverSection
                TodayHandoverEditor(today: today)
                HoursSection(settings: settings, now: today.now)
            }
            .flatList()
            .accessibilityIdentifier("screen.today")
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Today")
            .navigationSubtitle(TaskLists.formatDay(today.now.date.description, now: today.now))
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { ScratchpadButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView(settings: settings, refresh: refresh)
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("today.settings")
                }
            }
            .refreshable { await sync() }
            .safeAreaInset(edge: .bottom) {
                UndoToast(pending: today.pendingUndo, undo: today.undo)
            }
        }
    }

    @ViewBuilder private var reminderStrip: some View {
        let sent = TaskLists.sentReminders(tasks.all)
        if !sent.isEmpty {
            ReminderStrip(sent: sent, now: today.now, snooze: today.snooze, dismiss: today.dismiss)
                .flatRow(top: Spacing.sm, bottom: Spacing.sm, separator: false)
        }
    }

    private var attentionSection: some View {
        Section {
            if adding {
                TextField("New task due today", text: $newTitle)
                    .font(.theme.body)
                    .focused($addFocused)
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("today.addField")
                    .flatRow()
            }
            if today.tasks.isEmpty && !adding {
                Label("All caught up", systemImage: "checkmark.seal")
                    .font(.theme.body)
                    .foregroundStyle(Color.theme.ink2)
                    .accessibilityIdentifier("today.tasks.empty")
                    .flatRow()
            }
            ForEach(today.tasks) { task in
                TaskRow(
                    task: task, now: today.now, noteTitle: today.linkedNoteTitle(task),
                    openNote: task.noteSyncId.map { id in { nav.showNote(syncId: id, store: store) } }
                ) {
                    Task { await today.complete(task) }
                }
                .flatRow(top: 0, bottom: 0)
                .listRowInsets(EdgeInsets(top: 0, leading: Spacing.md, bottom: 0, trailing: Spacing.rowX))
            }
        } header: {
            SectionHeader(
                title: "Needs attention", tone: today.tasks.isEmpty ? .success : .danger,
                count: today.tasks.isEmpty ? nil : today.tasks.count
            ) {
                IconButton(
                    systemImage: adding ? "xmark" : "plus", label: adding ? "Cancel new task" : "Add a task due today"
                ) {
                    adding.toggle()
                    addFocused = adding
                }
                .accessibilityIdentifier("today.add")
                Button(action: showAllTasks) {
                    HStack(spacing: 2) {
                        Text("All")
                        Image(systemName: "chevron.right").font(.caption2.bold())
                    }
                    .font(.theme.footnote.weight(.semibold))
                    .minimumHitTarget()
                }
                .buttonStyle(.borderless)
                .tint(Color.theme.accent)
                .accessibilityLabel("All tasks")
                .accessibilityIdentifier("today.allTasks")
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
            let past = today.historyIndex != nil
            let day = TaskLists.formatDay(handover.date, now: today.now)
            Section {
                handoverCard(handover, past: past)
                    .flatRow(top: Spacing.xs, bottom: Spacing.md, separator: false)
            } header: {
                handoverHeader(sub: past ? day : "from \(day)", tone: past ? .muted : .accent)
            }
        } else if today.canShowOlder {
            Section {
                Text("No incoming handover")
                    .font(.theme.body)
                    .foregroundStyle(Color.theme.ink2)
                    .accessibilityIdentifier("handover.none")
                    .flatRow()
            } header: {
                handoverHeader(sub: nil, tone: .muted)
            }
        }
    }

    /// `accentTint` card: lines, then bordered `Save as note` and (for the incoming one) a tactile
    /// Dismiss. History shows a `Dismissed` badge instead of Dismiss.
    private func handoverCard(_ handover: Handover, past: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if handover.dismissedAt != nil {
                Label("Dismissed", systemImage: "eye.slash")
                    .font(.theme.caption)
                    .foregroundStyle(Color.theme.ink2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.theme.surfaceAlt, in: .capsule)
                    .padding(.bottom, Spacing.sm)
                    .accessibilityIdentifier("handover.dismissedBadge")
            }
            ForEach(Array(HandoverRepository.lines(of: handover.body).enumerated()), id: \.offset) { _, line in
                HandoverLine(line: line) { index in
                    Task { await today.toggleIncomingCheckbox(index) }
                }
            }
            HStack {
                Button {
                    Task { savedHandover = (handover.date, await today.saveShownHandoverAsNote()) }
                } label: {
                    Label("Save as note", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.compactBordered)
                .accessibilityIdentifier("handover.saveAsNote")
                Spacer()
                if !past {
                    Button {
                        Task { await today.dismissIncoming() }
                    } label: {
                        Label("Dismiss", systemImage: "checkmark")
                    }
                    .buttonStyle(.compactFilled)
                    .accessibilityIdentifier("handover.dismiss")
                }
            }
            .padding(.top, Spacing.xs)
            if let saved = savedHandover, saved.date == handover.date {
                saveFeedback(saved.result)
            }
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.theme.accentTint, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    @ViewBuilder private func saveFeedback(_ result: Result<Note, BadgerError>) -> some View {
        switch result {
        case .success(let note):
            Button {
                nav.showNote(NoteRoute(id: note.id))
            } label: {
                Label("Saved as “\(note.title)” · Open", systemImage: "checkmark.circle.fill")
                    .font(.theme.footnote.weight(.semibold))
                    .foregroundStyle(Color.theme.link)
                    .frame(minHeight: HitTarget.minimum)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("handover.saved")
        case .failure(let error):
            ErrorText(message: error.message, identifier: "handover.saveError")
                .padding(.top, Spacing.xs)
        }
    }

    private func handoverHeader(sub: String?, tone: Tone) -> some View {
        SectionHeader(title: "Handover", tone: tone, sub: sub, subIdentifier: "handover.title") {
            IconButton(systemImage: "chevron.left", label: "Older handover") { today.showOlder() }
                .disabled(!today.canShowOlder)
                .accessibilityIdentifier("handover.older")
            IconButton(systemImage: "chevron.right", label: "Newer handover") { today.showNewer() }
                .disabled(!today.canShowNewer)
                .accessibilityIdentifier("handover.newer")
        }
    }
}

/// The synced daily hours target and how iCloud Sync is doing. Never at the top of Today.
private struct HoursSection: View {
    let settings: SettingsViewModel
    let now: LocalDateTime

    var body: some View {
        Section {
            HStack {
                Text("Daily target").font(.theme.body).foregroundStyle(Color.theme.ink)
                Spacer()
                Text(target)
                    .font(.theme.body.weight(.semibold))
                    .foregroundStyle(Color.theme.ink)
                    .accessibilityIdentifier("today.hours.target")
            }
            .flatRow()
            Label(syncLine, systemImage: syncIcon)
                .font(.theme.footnote)
                .foregroundStyle(Color.theme.ink2)
                .accessibilityIdentifier("today.hours.sync")
                .flatRow()
        } header: {
            SectionHeader(title: "Hours", tone: .success)
        }
    }

    private var target: String {
        let text = settings.dailyTargetText
        return Double(text.replacing(",", with: ".")) == 0 ? "Off" : "\(text) h"
    }

    private var syncLine: String {
        let status = settings.syncStatus
        guard status.enabled else { return "iCloud Sync is off" }
        if status.label == "Synced", let last = status.lastSyncAt, let date = try? Date(last, strategy: .iso8601) {
            return "Synced \(date.formatted(.relative(presentation: .named)))"
        }
        return "iCloud Sync · \(status.label)"
    }

    private var syncIcon: String {
        let status = settings.syncStatus
        if !status.enabled { return "icloud.slash" }
        return status.label == "Needs attention" ? "exclamationmark.icloud" : "checkmark.icloud"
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
                HStack(spacing: Spacing.sm) {
                    Image(systemName: line.ticked ? "checkmark.square.fill" : "square")
                        .font(.title3)
                        .foregroundStyle(line.ticked ? Color.theme.accent : Color.theme.ink3)
                    Text(line.text)
                        .font(.theme.body)
                        .strikethrough(line.ticked)
                        .foregroundStyle(line.ticked ? Color.theme.ink2 : Color.theme.ink)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: HitTarget.minimum)
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityValue(line.ticked ? "checked" : "unchecked")
            .accessibilityIdentifier("handover.checkbox.\(index)")
        } else if !line.text.trimmingCharacters(in: .whitespaces).isEmpty {
            Text(line.text)
                .font(.theme.body)
                .foregroundStyle(Color.theme.ink)
                .padding(.vertical, Spacing.xs)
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
        Section {
            TextField("What should tomorrow know?", text: $draft, axis: .vertical)
                .font(.theme.body)
                .lineLimit(4...)
                .focused($focused)
                .accessibilityIdentifier("handover.editor")
                .padding(Spacing.md)
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(
                            focused ? Color.theme.accent : Color.theme.controlBorder, lineWidth: focused ? 1.5 : 1)
                )
                .flatRow(top: Spacing.xs, bottom: Spacing.md, separator: false)
        } header: {
            SectionHeader(title: "Today's handover", tone: .muted)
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
