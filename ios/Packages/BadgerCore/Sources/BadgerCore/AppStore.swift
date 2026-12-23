import BadgerCloudKit
import Foundation
import Observation

/// Everything the screens share once the store is open.
public struct AppServices: Sendable {
    public let database: BadgerDatabase
    public let clock: any BadgerClock
    public let holdback: CompletionHoldback
    public let tasks: TaskRepository
    public let handovers: HandoverRepository
    public let settings: SettingsRepository
    public let notes: NoteRepository
    public let folders: FolderRepository
    public let notifications: NotificationScheduler?
    public let sync: SyncCoordinator?

    init(
        database: BadgerDatabase, clock: any BadgerClock, center: (any NotificationCenterClient)?,
        transport: (any CloudKitTransport)?
    ) {
        self.database = database
        self.clock = clock
        let holdback = CompletionHoldback(clock: clock)
        let tasks = TaskRepository(database: database, clock: clock, holdback: holdback)
        self.holdback = holdback
        self.tasks = tasks
        let handovers = HandoverRepository(database: database, clock: clock)
        self.handovers = handovers
        let settings = SettingsRepository(database: database)
        self.settings = settings
        let notes = NoteRepository(database: database, clock: clock)
        self.notes = notes
        folders = FolderRepository(database: database)
        notifications = center.map {
            NotificationScheduler(
                tasks: tasks, notes: notes, handovers: handovers, settings: settings, center: $0, clock: clock)
        }
        sync = transport.map { SyncCoordinator(database: database, transport: $0, holdback: holdback, clock: clock) }
    }
}

/// What a silent iCloud push brought, for iOS's background fetch result.
public enum PushResult: Equatable, Sendable {
    case newData, noData, failed
}

/// The app's root state: opens the store (or explains why it couldn't), owns the screen view
/// models, and keeps notifications, the badge and iCloud Sync in step after every change.
@MainActor @Observable
public final class AppStore {
    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        /// The store couldn't open; the recovery screen shows `diagnostics` and offers Retry.
        case failed(diagnostics: String)
    }

    public static let failureTitle = "Badger couldn't open its data"

    public private(set) var phase: Phase = .loading
    public private(set) var theme: Theme = .system
    public private(set) var services: AppServices?
    public private(set) var today: TodayViewModel?
    public private(set) var tasks: TasksViewModel?
    public private(set) var settings: SettingsViewModel?
    public private(set) var notes: NotesViewModel?
    public private(set) var search: SearchViewModel?
    /// The open note, kept current by `refresh()`; see `openNote(id:)`.
    public private(set) var editor: NoteEditorViewModel?
    /// A task waiting to be opened from a notification tap or Debug launch argument.
    public private(set) var pendingTaskId: Int64?
    /// A daily notification that was tapped and whose place on Today hasn't been shown yet.
    public private(set) var pendingDaily: DailyNotification?

    public let clock: any BadgerClock
    /// Notifications and sync after the last local write (`changed()`), one pass after another.
    var followUp: Task<Void, Never>?
    private var activeSyncs = 0
    private let openDatabase: @Sendable () throws -> BadgerDatabase
    private let notificationCenter: (any NotificationCenterClient)?
    private let transport: (any CloudKitTransport)?
    private let seed: LaunchConfig.Seed?
    private let syncState: LaunchConfig.SyncState?

    /// - Parameters:
    ///   - openDatabase: opens the store; a thrown error shows the recovery screen.
    ///   - notificationCenter: `nil` leaves notifications alone (previews).
    ///   - transport: `nil` turns iCloud Sync off (`-badger-disable-sync`).
    ///   - seed: data written once into a freshly opened store.
    ///   - syncState: a fixed iCloud Sync state to show (`-badger-sync-state`).
    public init(
        clock: any BadgerClock, openDatabase: @escaping @Sendable () throws -> BadgerDatabase,
        notificationCenter: (any NotificationCenterClient)? = nil, transport: (any CloudKitTransport)? = nil,
        seed: LaunchConfig.Seed? = nil, syncState: LaunchConfig.SyncState? = nil
    ) {
        self.clock = clock
        self.openDatabase = openDatabase
        self.notificationCenter = notificationCenter
        self.transport = transport
        self.seed = seed
        self.syncState = syncState
    }

    /// The app's store from its launch arguments: `badger.db` in Application Support, the live
    /// notification center and CloudKit (unless sync is disabled or faked), and the requested seed.
    public static func live(config: LaunchConfig) -> AppStore {
        let clock: any BadgerClock = config.now.map { FixedClock($0) } ?? SystemClock()
        let reset = config.resetStore || config.seed == .sample || config.seed == .empty
        let seed = config.seed
        // A faked sync state must not be overwritten by a real pass.
        let syncDisabled = config.disableSync || config.syncState != nil
        return AppStore(
            clock: clock,
            openDatabase: {
                if seed == .storeError {
                    throw StoreError.cannotOpen(path: "badger.db", reason: "-badger-seed-store-error")
                }
                let url = try BadgerDatabase.defaultURL()
                if reset {
                    for suffix in ["", "-wal", "-shm"] {
                        try? FileManager.default.removeItem(atPath: url.path + suffix)
                    }
                }
                return try BadgerDatabase.open(at: url)
            },
            notificationCenter: UserNotificationCenterClient(),
            transport: syncDisabled ? nil : CloudKitFactory.liveTransport(), seed: seed, syncState: config.syncState)
    }

    /// Opens the store and loads every screen. Safe to call again (Retry).
    public func bootstrap() async {
        phase = .loading
        do {
            let database = try openDatabase()
            if seed == .sample { try SampleData.seed(database, clock: clock) }
            let services = AppServices(
                database: database, clock: clock, center: notificationCenter, transport: transport)
            self.services = services
            today = TodayViewModel(services: services, store: self)
            tasks = TasksViewModel(services: services, store: self)
            settings = SettingsViewModel(services: services, store: self)
            notes = NotesViewModel(services: services, store: self)
            search = SearchViewModel(services: services)
            editor = nil
            reloadScreens()
            // After the first reload: firing due reminders there queues changes of its own.
            if let syncState {
                try SampleData.showSync(syncState, database, clock: clock)
                settings?.reload()
            }
            phase = .ready
            if let notifications = services.notifications {
                // Keep bootstrap non-blocking when UNUserNotificationCenter stalls (e.g. CI simulator).
                let previous = followUp
                followUp = Task {
                    await previous?.value
                    _ = try? await notifications.reschedule()
                }
            }
        } catch {
            services = nil
            today = nil
            tasks = nil
            settings = nil
            notes = nil
            search = nil
            editor = nil
            phase = .failed(diagnostics: "\(error)")
        }
    }

    /// Fires due reminders, reloads every screen and reschedules notifications and the badge.
    /// Run after any change, on foreground and after a sync pass.
    public func refresh() async {
        guard reloadScreens(), let notifications = services?.notifications else { return }
        _ = try? await notifications.reschedule()
    }

    /// Fires due reminders and reloads every screen; `false` before the store is open.
    @discardableResult
    func reloadScreens() -> Bool {
        guard let services else { return false }
        _ = try? services.tasks.fireDueReminders()
        theme = (try? services.settings.theme()) ?? .system
        today?.reload()
        tasks?.reload()
        settings?.reload()
        notes?.reload()
        search?.reload()
        editor?.reload()
        return true
    }

    /// Waits for the notification reschedule and sync pass the last local write started.
    public func settle() async {
        await followUp?.value
    }

    /// One sync pass when iCloud Sync is on, then a refresh. Errors land in the sync status.
    public func syncNow() async {
        _ = await syncPass()
    }

    /// A silent push, after the caller opened the store: the same pass, reporting what it brought.
    public func handlePush() async -> PushResult {
        await syncPass()
    }

    /// The open app's half-minute tick: reminders, screens and badge every time, iCloud only when
    /// a pass is due.
    public func tick() async {
        await refresh()
        if await services?.sync?.isPassDue() == true { await syncNow() }
    }

    private func syncPass() async -> PushResult {
        guard let services else { return .failed }
        guard let sync = services.sync, (try? services.settings.isCloudSyncEnabled()) == true else {
            return .noData
        }
        // Overlapping calls share a pass on the coordinator; "Syncing…" stays until the last returns.
        activeSyncs += 1
        settings?.syncing = true
        let outcome = try? await sync.syncOnce()
        activeSyncs -= 1
        settings?.syncing = activeSyncs > 0
        await refresh()
        guard let outcome else { return .failed }
        return outcome.applied > 0 ? .newData : .noData
    }

    /// Opens note `id` in the editor (the open one's edits saved first); a new note opens in Edit,
    /// others in Read. `nil` when it doesn't exist.
    @discardableResult
    public func openNote(id: Int64, mode: NoteEditorViewModel.Mode = .read) async -> NoteEditorViewModel? {
        await closeNote()
        guard let services, let note = try? services.notes.note(id: id) else { return nil }
        let editor = NoteEditorViewModel(note: note, mode: mode, services: services, store: self)
        self.editor = editor
        return editor
    }

    /// Saves and closes the open note.
    public func closeNote() async {
        guard let editor else { return }
        await editor.flush()
        self.editor = nil
    }

    /// Saves pending note edits now (the app is leaving the foreground).
    public func flushEdits() async {
        await editor?.flush()
    }

    /// Requests opening the task with `syncId` (from a notification tap). Unknown or deleted tasks
    /// are ignored.
    public func requestOpenTask(syncId: String) {
        guard let task = try? services?.tasks.task(syncId: syncId) else { return }
        pendingTaskId = task.id
    }

    /// Requests opening the first task matching `title` (from Debug `-badger-open-task`). Unknown
    /// or deleted tasks are ignored.
    public func requestOpenTask(title: String) {
        guard let list = try? services?.tasks.list(),
            let task = list.first(where: { $0.title == title })
        else { return }
        pendingTaskId = task.id
    }

    /// Returns and clears `pendingTaskId`.
    @discardableResult
    public func consumePendingTaskId() -> Int64? {
        defer { pendingTaskId = nil }
        return pendingTaskId
    }

    /// Requests opening Today, where both daily notifications lead (from a tap, or Debug
    /// `-badger-open-daily`).
    public func requestOpen(_ daily: DailyNotification) {
        pendingDaily = daily
    }

    /// Returns and clears `pendingDaily`.
    @discardableResult
    public func consumePendingDaily() -> DailyNotification? {
        defer { pendingDaily = nil }
        return pendingDaily
    }

    /// A notification button or swipe-to-dismiss was triggered. Refreshes locally and immediately
    /// pushes changes through CloudKit when sync is enabled.
    public func handle(_ action: NotificationAction, taskSyncId: String, reminderSyncId: String) async {
        guard let notifications = services?.notifications else { return }
        try? await notifications.handle(action, taskSyncId: taskSyncId, reminderSyncId: reminderSyncId)
        await refresh()
        await syncNow()
    }
}

/// A completion that can still be undone.
public struct PendingUndo: Identifiable, Equatable, Sendable {
    /// Distinct per completion so a second completion at the same timestamp (or fixed clock) still shows the toast.
    public var id = UUID()
    public var taskId: Int64
    /// What the toast says: `Completed “X”` or the repeating task's next due.
    public var message: String
    public var undo: TaskUndo
    public var expires: Date
}
