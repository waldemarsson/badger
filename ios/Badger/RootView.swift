import BadgerCore
import SwiftUI

/// Opens the store, then shows the tabs (or the recovery screen). Keeps reminders, notifications
/// and iCloud Sync current on launch, on foreground and every half minute while open.
struct RootView: View {
    let store: AppStore
    /// Opens the store once (shared with background launches); Retry reopens it directly.
    let open: () async -> Void
    @State private var selection = AppTab.today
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
            if let today = store.today, let tasks = store.tasks, let settings = store.settings {
                // Four tabs plus Search, forever (DESIGN-CONTRACT §1); Settings is pushed from
                // Today's gear and More.
                TabView(selection: $selection) {
                    Tab(AppTab.today.title, systemImage: AppTab.today.systemImage, value: AppTab.today) {
                        TodayView(
                            today: today, tasks: tasks, settings: settings, sync: store.syncNow,
                            refresh: store.refresh, showAllTasks: showAllTasks)
                    }
                    .accessibilityIdentifier(AppTab.today.accessibilityIdentifier)
                    Tab(AppTab.tasks.title, systemImage: AppTab.tasks.systemImage, value: AppTab.tasks) {
                        TasksView(tasks: tasks, sync: store.syncNow)
                    }
                    .accessibilityIdentifier(AppTab.tasks.accessibilityIdentifier)
                    Tab(AppTab.notes.title, systemImage: AppTab.notes.systemImage, value: AppTab.notes) {
                        ComingSoonView(
                            tab: .notes, title: "Notes arrive with the next update",
                            message: "Your Mac notes, folders and search will sync here.")
                    }
                    .accessibilityIdentifier(AppTab.notes.accessibilityIdentifier)
                    Tab(AppTab.more.title, systemImage: AppTab.more.systemImage, value: AppTab.more) {
                        MoreView(settings: settings, refresh: store.refresh)
                    }
                    .accessibilityIdentifier(AppTab.more.accessibilityIdentifier)
                    Tab(value: AppTab.search, role: .search) {
                        ComingSoonView(
                            tab: .search, title: "Search arrives with Notes",
                            message: "Search will find notes, tasks and #tags.")
                    }
                    .accessibilityIdentifier(AppTab.search.accessibilityIdentifier)
                }
                .tint(Color.theme.accent)
            }
        }
    }

    private func showAllTasks() {
        store.tasks?.scope = .all
        selection = .tasks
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
