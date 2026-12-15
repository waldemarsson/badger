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
        handovers = HandoverRepository(database: database, clock: clock)
        settings = SettingsRepository(database: database)
        notifications = center.map { NotificationScheduler(tasks: tasks, center: $0, clock: clock) }
        sync = transport.map { SyncCoordinator(database: database, transport: $0, holdback: holdback, clock: clock) }
    }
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

    public let clock: any BadgerClock
    private var activeSyncs = 0
    private let openDatabase: @Sendable () throws -> BadgerDatabase
    private let notificationCenter: (any NotificationCenterClient)?
    private let transport: (any CloudKitTransport)?
    private let seed: LaunchConfig.Seed?

    /// - Parameters:
    ///   - openDatabase: opens the store; a thrown error shows the recovery screen.
    ///   - notificationCenter: `nil` leaves notifications alone (previews).
    ///   - transport: `nil` turns iCloud Sync off (`-badger-disable-sync`).
    ///   - seed: data written once into a freshly opened store.
    public init(
        clock: any BadgerClock, openDatabase: @escaping @Sendable () throws -> BadgerDatabase,
        notificationCenter: (any NotificationCenterClient)? = nil, transport: (any CloudKitTransport)? = nil,
        seed: LaunchConfig.Seed? = nil
    ) {
        self.clock = clock
        self.openDatabase = openDatabase
        self.notificationCenter = notificationCenter
        self.transport = transport
        self.seed = seed
    }

    /// The app's store from its launch arguments: `badger.db` in Application Support, the live
    /// notification center and CloudKit (unless sync is disabled), and the requested seed.
    public static func live(config: LaunchConfig) -> AppStore {
        let clock: any BadgerClock = config.now.map { FixedClock($0) } ?? SystemClock()
        let reset = config.resetStore || config.seed == .sample || config.seed == .empty
        let seed = config.seed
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
            transport: config.disableSync ? nil : CloudKitFactory.liveTransport(), seed: seed)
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
            phase = .ready
            await refresh()
        } catch {
            services = nil
            today = nil
            tasks = nil
            settings = nil
            phase = .failed(diagnostics: "\(error)")
        }
    }

    /// Fires due reminders, reloads every screen and reschedules notifications and the badge.
    /// Run after any change, on foreground and after a sync pass.
    public func refresh() async {
        guard let services else { return }
        _ = try? services.tasks.fireDueReminders()
        theme = (try? services.settings.theme()) ?? .system
        today?.reload()
        tasks?.reload()
        settings?.reload()
        if let notifications = services.notifications {
            _ = try? await notifications.reschedule()
        }
    }

    /// One sync pass when iCloud Sync is on, then a refresh. Errors land in the sync status.
    public func syncNow() async {
        guard let services, let sync = services.sync, (try? services.settings.isCloudSyncEnabled()) == true else {
            return
        }
        // Passes queue on the coordinator; "Syncing…" stays until the last one ends.
        activeSyncs += 1
        settings?.syncing = true
        _ = try? await sync.syncOnce()
        activeSyncs -= 1
        settings?.syncing = activeSyncs > 0
        await refresh()
    }

    /// A notification button was tapped.
    public func handle(_ action: NotificationAction, taskSyncId: String, reminderSyncId: String) async {
        guard let notifications = services?.notifications else { return }
        try? await notifications.handle(action, taskSyncId: taskSyncId, reminderSyncId: reminderSyncId)
        await refresh()
    }
}

/// A completion that can still be undone.
public struct PendingUndo: Equatable, Sendable {
    public var taskId: Int64
    /// What the toast says: `Completed “X”` or the repeating task's next due.
    public var message: String
    public var undo: TaskUndo
    public var expires: Date
}
