import BadgerCore
import SwiftUI

/// Opens the store, then shows the tabs (or the recovery screen). Keeps reminders, notifications
/// and iCloud Sync current on launch, on foreground and every half minute while open.
struct RootView: View {
    let store: AppStore
    /// Opens the store once (shared with background launches); Retry reopens it directly.
    let open: () async -> Void
    @State private var nav = AppNavigator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
            .preferredColorScheme(colorScheme)
            .task {
                await open()
                await store.syncNow()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await store.refresh()
                    await store.syncNow()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Note and scratchpad edits still waiting for the autosave.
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
                let notes = store.notes, let search = store.search, let scratchpad = store.scratchpad
            {
                tabs(today: today, tasks: tasks, settings: settings, notes: notes, search: search)
                    .sheet(isPresented: $nav.showingScratchpad) {
                        ScratchpadSheet(pad: scratchpad)
                    }
                    .environment(nav)
            }
        }
    }

    // Four tabs plus Search, forever (DESIGN-CONTRACT §1); Settings is pushed from Today's gear
    // and More.
    private func tabs(
        today: TodayViewModel, tasks: TasksViewModel, settings: SettingsViewModel, notes: NotesViewModel,
        search: SearchViewModel
    ) -> some View {
        TabView(selection: $nav.selection) {
            Tab(AppTab.today.title, systemImage: AppTab.today.systemImage, value: AppTab.today) {
                TodayView(
                    store: store, today: today, tasks: tasks, settings: settings, sync: store.syncNow,
                    refresh: store.refresh, showAllTasks: showAllTasks)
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
            Tab(AppTab.more.title, systemImage: AppTab.more.systemImage, value: AppTab.more) {
                MoreView(settings: settings, refresh: store.refresh)
            }
            .accessibilityIdentifier(AppTab.more.accessibilityIdentifier)
            Tab(value: AppTab.search, role: .search) {
                SearchView(store: store, search: search, tasks: tasks)
            }
            .accessibilityIdentifier(AppTab.search.accessibilityIdentifier)
        }
        .tint(Color.theme.accent)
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

/// A note pushed on a tab's stack; a new note opens in Edit.
struct NoteRoute: Hashable {
    var id: Int64
    var mode: NoteEditorViewModel.Mode = .read
}

/// The selected tab, the Notes and Search stacks and the Scratchpad sheet, so any screen can open
/// a note, a `#tag` search or the scratchpad.
@Observable
final class AppNavigator {
    var selection = AppTab.today
    var notesPath: [NoteRoute] = []
    var searchPath: [NoteRoute] = []
    var showingScratchpad = false

    /// Shows the note on the Notes tab (from a task, the scratchpad or a handover).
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

/// The Scratchpad toolbar button every primary tab carries.
struct ScratchpadButton: View {
    @Environment(AppNavigator.self) private var nav

    var body: some View {
        Button {
            nav.showingScratchpad = true
        } label: {
            Image(systemName: "square.and.pencil").minimumHitTarget()
        }
        .accessibilityLabel("Scratchpad")
        .accessibilityIdentifier("toolbar.scratchpad")
    }
}
