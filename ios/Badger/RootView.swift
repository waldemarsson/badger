import BadgerCore
import SwiftUI

/// Opens the store, then shows the tabs (or the recovery screen). Refreshes reminders and
/// notifications on launch, on foreground and every half minute while open. Syncs with iCloud on
/// launch and foreground; the half-minute tick syncs only when `AppStore.tick()` finds it due.
struct RootView: View {
    let store: AppStore
    /// Opens the store once (shared with background launches); Retry reopens it directly.
    let open: () async -> Void
    @State private var nav = AppNavigator()
    @State private var appliedLaunchDeepLink = false
    @State private var tabsAppeared = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
            .preferredColorScheme(colorScheme)
            .sheet(item: $nav.sheet) { sheet in
                if let tasks = store.tasks {
                    switch sheet {
                    case .quickAdd(let draft):
                        QuickAddTaskSheet(
                            tasks: tasks, defaultDueDate: draft.defaultDueDate, noteSyncId: draft.noteSyncId)
                    case .linkTask(let noteSyncId):
                        LinkTaskSheet(tasks: tasks, noteSyncId: noteSyncId) {
                            nav.newTask(noteSyncId: noteSyncId)
                        }
                    case .task(let id):
                        TaskDetailView(tasks: tasks, taskId: id)
                            .id(id)
                    }
                }
            }
            .task {
                await open()
                #if DEBUG
                    if !appliedLaunchDeepLink {
                        appliedLaunchDeepLink = true
                        if let title = AppLaunchConfig.current.openTaskTitle { store.requestOpenTask(title: title) }
                        if let daily = AppLaunchConfig.current.openDaily { store.requestOpen(daily) }
                    }
                #endif
                await store.syncNow()
            }
            .task(id: pendingTaskTrigger) {
                await handlePendingTask()
            }
            .task(id: pendingDailyTrigger) {
                await handlePendingDaily()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await store.refresh()
                await store.syncNow()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { return }
                    await store.tick()
                }
            }
            .onChange(of: store.phase) { _, phase in
                if phase != .ready { tabsAppeared = false }
            }
            .onChange(of: scenePhase) { _, phase in
                // Note edits still waiting for the autosave.
                if phase == .background { Task { await store.flushEdits() } }
            }
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .loading:
            ProgressView().accessibilityIdentifier("store.loading")
        case .failed(let diagnostics):
            StoreRecoveryView(diagnostics: diagnostics) {
                Task { await store.bootstrap() }
            }
        case .ready:
            if let today = store.today, let tasks = store.tasks, let settings = store.settings,
                let notes = store.notes, let search = store.search
            {
                tabs(today: today, tasks: tasks, settings: settings, notes: notes, search: search)
                    .environment(nav)
            }
        }
    }

    private func tabs(
        today: TodayViewModel, tasks: TasksViewModel, settings: SettingsViewModel, notes: NotesViewModel,
        search: SearchViewModel
    ) -> some View {
        TabView(selection: $nav.selection) {
            Tab(AppTab.today.title, systemImage: AppTab.today.systemImage, value: AppTab.today) {
                TodayView(store: store, today: today, tasks: tasks, sync: store.syncNow, showAllTasks: showAllTasks)
            }
            .accessibilityIdentifier(AppTab.today.accessibilityIdentifier)
            Tab(AppTab.tasks.title, systemImage: AppTab.tasks.systemImage, value: AppTab.tasks) {
                TasksView(store: store, tasks: tasks, sync: store.syncNow)
            }
            .accessibilityIdentifier(AppTab.tasks.accessibilityIdentifier)
            Tab(AppTab.notes.title, systemImage: AppTab.notes.systemImage, value: AppTab.notes) {
                NotesView(store: store, notes: notes, sync: store.syncNow)
            }
            .accessibilityIdentifier(AppTab.notes.accessibilityIdentifier)
            Tab(AppTab.settings.title, systemImage: AppTab.settings.systemImage, value: AppTab.settings) {
                SettingsView(settings: settings, refresh: store.refresh)
            }
            .accessibilityIdentifier(AppTab.settings.accessibilityIdentifier)
            Tab(value: AppTab.search, role: .search) {
                SearchView(store: store, search: search, tasks: tasks)
            }
            .accessibilityIdentifier(AppTab.search.accessibilityIdentifier)
        }
        .tint(Color.theme.accent)
        .environment(
            \.quickAddActions,
            QuickAddActions(
                newTask: {
                    nav.sheet = .quickAdd(QuickAddDraft(defaultDueDate: nav.selection == .today ? tasks.now.date : nil))
                },
                newNote: {
                    Task {
                        if let note = await notes.createNote(in: nil) {
                            nav.showNote(NoteRoute(id: note.id, mode: .edit))
                        }
                    }
                }
            )
        )
        .onAppear { tabsAppeared = true }
    }

    private var pendingTaskTrigger: PendingTaskTrigger {
        PendingTaskTrigger(isReady: store.phase == .ready && tabsAppeared, taskId: store.pendingTaskId)
    }

    private func handlePendingTask() async {
        guard store.phase == .ready, tabsAppeared, let taskId = store.pendingTaskId else { return }
        await store.flushEdits()
        let needsTabSwitch = nav.selection != .tasks
        store.tasks?.scope = .all
        nav.selection = .tasks
        if needsTabSwitch {
            // Wait for UITabBarController to settle after switching tabs so UIKit does not drop
            // the cold-launch or cross-tab sheet presentation.
            try? await Task.sleep(for: .milliseconds(250))
        } else {
            await Task.yield()
        }
        guard !Task.isCancelled, store.pendingTaskId == taskId else { return }
        store.consumePendingTaskId()
        nav.openTask(id: taskId)
    }

    private struct PendingTaskTrigger: Equatable {
        let isReady: Bool
        let taskId: Int64?
    }

    private var pendingDailyTrigger: PendingDailyTrigger {
        PendingDailyTrigger(isReady: store.phase == .ready && tabsAppeared, daily: store.pendingDaily)
    }

    /// Shows Today (closing any open sheet), and for the handover reminder today's handover.
    private func handlePendingDaily() async {
        guard store.phase == .ready, tabsAppeared, let daily = store.pendingDaily else { return }
        await store.flushEdits()
        nav.sheet = nil
        nav.selection = .today
        // As for a task: let the tab settle, or the scroll is dropped.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, store.pendingDaily == daily else { return }
        store.consumePendingDaily()
        if daily == .handoverReminder { nav.todayHandoverRequests += 1 }
    }

    private struct PendingDailyTrigger: Equatable {
        let isReady: Bool
        let daily: DailyNotification?
    }

    private func showAllTasks() {
        store.tasks?.scope = .all
        nav.selection = .tasks
    }

    /// The synced theme, unless a Debug screenshot run forces one (`-badger-appearance`).
    private var colorScheme: ColorScheme? {
        #if DEBUG
            if let forced = AppLaunchConfig.colorScheme { return forced }
        #endif
        return switch store.theme {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Identifies a fresh Quick Add Task sheet presentation with its opening tab's default due date, or
/// the note the task will link.
struct QuickAddDraft: Identifiable, Equatable {
    let id = UUID()
    var defaultDueDate: LocalDate?
    var noteSyncId: String?
}

/// Unified root sheet so a notification tap replaces any open task or quick-add sheet cleanly.
enum RootSheet: Identifiable, Equatable {
    case quickAdd(QuickAddDraft)
    case linkTask(noteSyncId: String)
    case task(id: Int64)

    var id: String {
        switch self {
        case .quickAdd(let draft): "quickAdd-\(draft.id.uuidString)"
        case .linkTask(let noteSyncId): "linkTask-\(noteSyncId)"
        case .task(let id): "task-\(id)"
        }
    }
}

/// A note pushed on a tab's stack; a new note opens in Edit.
struct NoteRoute: Hashable {
    var id: Int64
    var mode: NoteEditorViewModel.Mode = .read
}

/// The selected tab, Notes/Search stacks, and unified root sheet so any screen or notification tap
/// can open a task, note, or `#tag` search without double-sheet conflicts.
@Observable
final class AppNavigator {
    var selection = AppTab.today
    var notesPath: [NoteRoute] = []
    var searchPath: [NoteRoute] = []
    var sheet: RootSheet?
    /// Incremented to make Today scroll to today's handover.
    var todayHandoverRequests = 0

    /// Opens the task detail sheet at the root level.
    func openTask(id: Int64) {
        sheet = .task(id: id)
    }

    /// Opens the New task sheet for a task linked to the note, without a default due date.
    func newTask(noteSyncId: String) {
        sheet = .quickAdd(QuickAddDraft(noteSyncId: noteSyncId))
    }

    /// Shows the note on the Notes tab (from a task or a handover).
    func showNote(_ route: NoteRoute) {
        notesPath = [route]
        selection = .notes
    }

    /// Shows the note a task links (`tasks.NoteSyncId`); nothing when it hasn't synced yet.
    func showNote(syncId: String, store: AppStore) {
        guard let note = try? store.services?.notes.note(syncId: syncId) else { return }
        showNote(NoteRoute(id: note.id))
    }

    /// Opens Search filtered to `#tag`.
    func search(tag: String, in search: SearchViewModel) {
        search.query = "#\(tag)"
        searchPath = []
        selection = .search
    }
}
