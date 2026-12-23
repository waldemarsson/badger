import BadgerCloudKit
import Foundation
import Observation

extension AppStore {
    /// After a local write: reload every screen now, then reschedule notifications and send the
    /// change (if iCloud Sync is on) without holding up the caller, whose screen may be waiting
    /// on the write's result. `settle()` waits for that follow-up.
    func changed() async {
        reloadScreens()
        let previous = followUp
        followUp = Task {
            await previous?.value
            await refresh()
            await syncNow()
        }
    }
}

/// Completion with Undo, shared by Today and Tasks.
@MainActor
private func completeWithUndo(_ task: TaskItem, services: AppServices) throws -> PendingUndo? {
    let completion = try services.tasks.complete(id: task.id)
    guard let undo = completion.undo else { return nil }
    return PendingUndo(
        taskId: task.id,
        message: TaskLists.completionMessage(title: task.title, after: completion.task, now: services.clock.localNow()),
        undo: undo, expires: services.clock.now().addingTimeInterval(CompletionHoldback.window))
}

func message(_ error: any Error) -> String {
    (error as? BadgerError)?.message ?? "\(error)"
}

/// The Today screen: tasks needing attention, the incoming handover and today's handover.
@MainActor @Observable
public final class TodayViewModel {
    public private(set) var now: LocalDateTime
    public private(set) var tasks: [TaskItem] = []
    /// The newest earlier handover, once its next working day has come and until dismissed.
    public private(set) var incoming: Handover?
    /// Every handover written before today, newest first (dismissed ones included).
    public private(set) var past: [Handover] = []
    /// The `past` handover shown while browsing history with ← / →; `nil` shows `incoming`.
    public private(set) var historyIndex: Int?
    /// Today's own handover text, as saved.
    public private(set) var handoverText = ""
    public private(set) var pendingUndo: PendingUndo?
    /// Linked note titles by `SyncId`, for the row's note pill (`linkedNoteTitle(_:)`).
    public private(set) var noteTitlesBySyncId: [String: String] = [:]
    /// Incremented once per successful completion on Today, to drive its success haptic.
    public private(set) var completionFeedback = 0
    /// Incremented once per successful reschedule on Today, to drive its impact haptic.
    public private(set) var rescheduleFeedback = 0
    public var errorMessage: String?

    private let services: AppServices
    private weak var store: AppStore?

    init(services: AppServices, store: AppStore) {
        self.services = services
        self.store = store
        now = services.clock.localNow()
    }

    public var undoAvailable: Bool {
        pendingUndo.map { services.clock.now() < $0.expires } ?? false
    }

    /// The title of the note `task` links; `nil` without a link or before the note has synced.
    public func linkedNoteTitle(_ task: TaskItem) -> String? {
        task.noteSyncId.flatMap { noteTitlesBySyncId[$0] }
    }

    func reload() {
        now = services.clock.localNow()
        do {
            tasks = TaskLists.today(try services.tasks.list(), now: now)
            noteTitlesBySyncId = try services.notes.titlesBySyncId()
            let handovers = try services.handovers.list()
            incoming = HandoverRepository.selectIncoming(handovers, today: now.date)
            past = handovers.filter { $0.date < now.date.description }
            if let index = historyIndex, index >= past.count { historyIndex = past.isEmpty ? nil : past.count - 1 }
            handoverText = handovers.first { $0.date == now.date.description }?.body ?? ""
        } catch {
            errorMessage = message(error)
        }
    }

    public func complete(_ task: TaskItem) async {
        await run {
            let undo = try completeWithUndo(task, services: self.services)
            self.pendingUndo = undo
            if undo != nil { self.completionFeedback += 1 }
        }
    }

    /// Puts the last completed task back while the Undo window is open.
    public func undo() async {
        guard let pending = pendingUndo, undoAvailable else {
            pendingUndo = nil
            return
        }
        pendingUndo = nil
        await run { try self.services.tasks.undoComplete(pending.undo) }
    }

    public func snooze(_ reminder: ReminderItem, _ choice: SnoozeChoice) async {
        await run { try self.services.tasks.snoozeReminder(id: reminder.id, choice) }
    }

    public func reschedule(_ task: TaskItem, _ choice: RescheduleChoice) async {
        await run {
            let updated = try self.services.tasks.reschedule(id: task.id, choice)
            if !updated.done { self.rescheduleFeedback += 1 }
        }
    }

    public func dismiss(_ reminder: ReminderItem) async {
        await run { try self.services.tasks.dismissReminder(id: reminder.id) }
    }

    /// Saves today's handover (or `date`'s, when an edit started before midnight); empty text deletes it.
    public func saveHandover(_ text: String, date: String? = nil) async {
        let date = date ?? now.date.description
        await run { try self.services.handovers.save(date: date, body: text) }
    }

    /// The handover card's content: the history entry being browsed, else the incoming one.
    public var shownHandover: Handover? {
        historyIndex.map { past[$0] } ?? incoming
    }

    /// Where `incoming` sits in `past` (it is always the newest one when shown).
    private var incomingIndex: Int? {
        incoming.flatMap { incoming in past.firstIndex { $0.date == incoming.date } }
    }

    public var canShowOlder: Bool {
        (historyIndex ?? incomingIndex ?? -1) + 1 < past.count
    }

    public var canShowNewer: Bool { historyIndex != nil }

    /// ←: one handover further back.
    public func showOlder() {
        guard canShowOlder else { return }
        historyIndex = (historyIndex ?? incomingIndex ?? -1) + 1
    }

    /// →: one handover forward; past the newest browsed one it is back to the incoming card.
    public func showNewer() {
        guard let index = historyIndex else { return }
        let newer = index - 1
        historyIndex = newer < 0 || newer == incomingIndex ? nil : newer
    }

    public func dismissIncoming() async {
        guard let date = incoming?.date else { return }
        await run { try self.services.handovers.dismiss(date: date) }
    }

    /// Copies the shown handover into a root note `Handover YYYY-MM-DD`. Fails (nothing written)
    /// when that title is taken; the error is for the card, not the screen banner.
    public func saveShownHandoverAsNote() async -> Result<Note, BadgerError> {
        guard let date = shownHandover?.date else { return .failure(BadgerError("Handover not found")) }
        let result: Result<Note, BadgerError>
        do {
            result = .success(try services.handovers.saveAsNote(date: date))
        } catch {
            return .failure((error as? BadgerError) ?? BadgerError(message(error)))
        }
        await store?.changed()
        return result
    }

    /// Ticks or unticks the `index`th checkbox of the shown (incoming or history) handover.
    public func toggleIncomingCheckbox(_ index: Int) async {
        guard let date = shownHandover?.date else { return }
        await run { try self.services.handovers.toggleCheckbox(date: date, index: index) }
    }

    private func run(_ write: () throws -> Void) async {
        do {
            try write()
            errorMessage = nil
        } catch {
            errorMessage = message(error)
        }
        await store?.changed()
    }
}

/// The Tasks screen: scoped, grouped open tasks, completed ones, and every task and reminder edit.
@MainActor @Observable
public final class TasksViewModel {
    public var scope: TaskLists.Scope = .all
    public private(set) var now: LocalDateTime
    public private(set) var all: [TaskItem] = []
    public private(set) var pendingUndo: PendingUndo?
    /// Linked note titles by `SyncId`, for the row's note pill (`linkedNoteTitle(_:)`).
    public private(set) var noteTitlesBySyncId: [String: String] = [:]
    /// Incremented once per successful completion on Tasks, to drive its success haptic.
    public private(set) var completionFeedback = 0
    /// Incremented once per successful reschedule on Tasks, to drive its impact haptic.
    public private(set) var rescheduleFeedback = 0
    public var errorMessage: String?

    private let services: AppServices
    private weak var store: AppStore?

    init(services: AppServices, store: AppStore) {
        self.services = services
        self.store = store
        now = services.clock.localNow()
    }

    /// Open tasks in the scope, grouped.
    public var groups: [TaskLists.GroupedTasks] {
        TaskLists.grouped(TaskLists.scoped(all, scope, now: now), now: now)
    }

    /// Completed tasks (shown under All only).
    public var completed: (thisWeek: [TaskItem], older: [TaskItem]) {
        scope == .all ? TaskLists.completed(all, now: now) : ([], [])
    }

    public var counts: TaskLists.ScopeCounts { TaskLists.scopeCounts(all, now: now) }

    public var emptyText: String? {
        groups.isEmpty ? scope.emptyText : nil
    }

    public var undoAvailable: Bool {
        pendingUndo.map { services.clock.now() < $0.expires } ?? false
    }

    /// The title of the note `task` links; `nil` without a link or before the note has synced.
    public func linkedNoteTitle(_ task: TaskItem) -> String? {
        task.noteSyncId.flatMap { noteTitlesBySyncId[$0] }
    }

    public func task(id: Int64) -> TaskItem? { all.first { $0.id == id } }

    public func reminderPresets(for task: TaskItem) -> [TaskLists.ReminderPreset] {
        TaskLists.reminderPresets(task, now: now)
    }

    /// The presets as the edit sheet shows them: counted from its unsaved due date and time.
    public func reminderPresets(for task: TaskItem, draft: TaskInput) -> [TaskLists.ReminderPreset] {
        var preview = task
        preview.dueDate = draft.dueDate
        preview.dueTime = draft.dueDate == nil ? nil : draft.dueTime
        return TaskLists.reminderPresets(preview, now: now)
    }

    func reload() {
        now = services.clock.localNow()
        do {
            all = try services.tasks.list()
            noteTitlesBySyncId = try services.notes.titlesBySyncId()
        } catch {
            errorMessage = message(error)
        }
    }

    /// Why `input` can't be saved (the same checks `create` and `update` make), `nil` when it can.
    /// Lets the edit sheet close straight away instead of waiting for notifications and sync.
    public func problem(with input: TaskInput) -> String? {
        do {
            _ = try TaskRepository.cleanTitle(input.title)
            let (dueDate, _) = try TaskRepository.cleanDue(input.dueDate, input.dueTime)
            _ = try TaskRepository.cleanRule(input, dueDate: dueDate)
            return nil
        } catch {
            return message(error)
        }
    }

    /// Returns whether it was saved; otherwise `errorMessage` says why.
    @discardableResult
    public func create(_ input: TaskInput, reminders: [ReminderInput] = [], noteSyncId: String? = nil) async -> Bool {
        await run { try self.services.tasks.create(input, reminders: reminders, noteSyncId: noteSyncId) }
    }

    /// Links `task` to the note, or removes its link to it. Returns why it couldn't: the error is
    /// for the picker, not the Tasks screen's banner.
    func setLinked(_ task: TaskItem, _ linked: Bool, noteSyncId: String) async -> String? {
        var problem: String?
        do {
            if linked {
                try services.tasks.link(id: task.id, toNote: noteSyncId)
            } else {
                try services.tasks.unlink(id: task.id, fromNote: noteSyncId)
            }
        } catch {
            problem = message(error)
        }
        await store?.changed()
        return problem
    }

    @discardableResult
    public func update(_ task: TaskItem, _ input: TaskInput) async -> Bool {
        await run { try self.services.tasks.update(id: task.id, input) }
    }

    /// Pass `feedback: false` from screens that share `TasksViewModel` without haptics (Search).
    public func complete(_ task: TaskItem, feedback: Bool = true) async {
        await run {
            let undo = try completeWithUndo(task, services: self.services)
            self.pendingUndo = undo
            if feedback, undo != nil { self.completionFeedback += 1 }
        }
    }

    public func undo() async {
        guard let pending = pendingUndo, undoAvailable else {
            pendingUndo = nil
            return
        }
        pendingUndo = nil
        await run { try self.services.tasks.undoComplete(pending.undo) }
    }

    public func reopen(_ task: TaskItem) async {
        await run { try self.services.tasks.reopen(id: task.id) }
    }

    public func delete(_ task: TaskItem) async {
        await run { try self.services.tasks.delete(id: task.id) }
    }

    @discardableResult
    public func addReminder(to task: TaskItem, _ input: ReminderInput) async -> Bool {
        await run { try self.services.tasks.addReminder(taskId: task.id, input) }
    }

    /// Adds a reminder from the edit sheet: an unsaved draft is saved first, so the reminder counts
    /// from the due the sheet shows. A draft that can't be saved adds nothing.
    @discardableResult
    public func addReminder(to task: TaskItem, _ input: ReminderInput, draft: TaskInput) async -> Bool {
        await run {
            if draft != TaskInput(task) { try self.services.tasks.update(id: task.id, draft) }
            try self.services.tasks.addReminder(taskId: task.id, input)
        }
    }

    public func deleteReminder(_ reminder: ReminderItem) async {
        await run { try self.services.tasks.deleteReminder(id: reminder.id) }
    }

    public func snooze(_ reminder: ReminderItem, _ choice: SnoozeChoice) async {
        await run { try self.services.tasks.snoozeReminder(id: reminder.id, choice) }
    }

    public func reschedule(_ task: TaskItem, _ choice: RescheduleChoice) async {
        await run {
            let updated = try self.services.tasks.reschedule(id: task.id, choice)
            if !updated.done { self.rescheduleFeedback += 1 }
        }
    }

    public func dismiss(_ reminder: ReminderItem) async {
        await run { try self.services.tasks.dismissReminder(id: reminder.id) }
    }

    @discardableResult
    private func run(_ write: () throws -> Void) async -> Bool {
        var ok = true
        do {
            try write()
            errorMessage = nil
        } catch {
            errorMessage = message(error)
            ok = false
        }
        await store?.changed()
        return ok
    }
}

/// The Settings screen: theme, daily target, iCloud Sync and the daily notifications.
@MainActor @Observable
public final class SettingsViewModel {
    public private(set) var theme: Theme = .system
    /// The target field's text; committed with `commitDailyTarget()`.
    public var dailyTargetText = ""
    public private(set) var dailyTargetError: String?
    public private(set) var syncStatus = CloudSyncStatus(enabled: false)
    /// Why iCloud Sync couldn't be turned on.
    public private(set) var syncProblem: String?
    private var dailyNotifications: [DailyNotification: DailyNotificationSetting] = [:]
    var syncing = false {
        didSet { syncStatus.syncing = syncing }
    }
    /// How long changes must wait, without a break, before the icon says so.
    static let waitingDelay: TimeInterval = 10
    private var waitingSince: Date?
    private var waitingTimer: Task<Void, Never>?

    private let services: AppServices
    private weak var store: AppStore?

    init(services: AppServices, store: AppStore) {
        self.services = services
        self.store = store
    }

    /// iCloud Sync can't run at all in this build (`-badger-disable-sync`).
    public var syncAvailable: Bool { services.sync != nil }

    public var syncLabel: String { syncStatus.label }

    public var lastSyncedText: String { syncStatus.lastSyncedText(now: services.clock.now()) }

    /// The full error Settings shows: why sync couldn't be turned on, or what needs attention.
    /// Being offline is not one.
    public var syncErrorText: String? {
        syncProblem ?? (syncStatus.state == .attention ? syncStatus.error : nil)
    }

    /// Marks unsent changes as waiting once they have been unsent for `waitingDelay`, and comes
    /// back when that is due.
    func updateWaiting() {
        guard syncStatus.enabled, syncStatus.pending > 0 else {
            waitingSince = nil
            waitingTimer?.cancel()
            waitingTimer = nil
            syncStatus.waiting = false
            return
        }
        let now = services.clock.now()
        let since = waitingSince ?? now
        waitingSince = since
        let left = Self.waitingDelay - now.timeIntervalSince(since)
        syncStatus.waiting = left <= 0
        guard left > 0, waitingTimer == nil else { return }
        waitingTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled else { return }
            self?.waitingTimer = nil
            self?.updateWaiting()
        }
    }

    func reload() {
        theme = (try? services.settings.theme()) ?? .system
        if dailyTargetError == nil {
            dailyTargetText = SettingsRepository.format((try? services.settings.dailyTarget()) ?? 8)
        }
        syncStatus = (try? services.settings.syncStatus(syncing: syncing)) ?? CloudSyncStatus(enabled: false)
        for kind in DailyNotification.allCases {
            dailyNotifications[kind] = try? services.settings.dailyNotification(kind)
        }
        updateWaiting()
    }

    public func dailyNotification(_ kind: DailyNotification) -> DailyNotificationSetting {
        dailyNotifications[kind] ?? DailyNotificationSetting(isOn: false, time: kind.defaultTime)
    }

    /// Turns a daily notification on (asking for permission first; it stays off when notifications
    /// aren't allowed) or off.
    public func setDailyNotification(_ kind: DailyNotification, on: Bool) async {
        if on, let center = services.notifications?.center {
            guard (try? await center.requestAuthorization()) == true else { return }
        }
        var setting = dailyNotification(kind)
        setting.isOn = on
        try? services.settings.setDailyNotification(kind, setting)
        await store?.refresh()
    }

    public func setDailyNotificationTime(_ kind: DailyNotification, _ time: TimeOfDay) async {
        var setting = dailyNotification(kind)
        setting.time = time
        try? services.settings.setDailyNotification(kind, setting)
        await store?.refresh()
    }

    public func setTheme(_ theme: Theme) async {
        try? services.settings.setTheme(theme)
        await store?.changed()
    }

    /// Validates the field (0–24, `.` or `,`; 0 turns it off) and saves it.
    public func commitDailyTarget() async {
        switch SettingsRepository.parseDailyTarget(dailyTargetText) {
        case .failure(let error):
            dailyTargetError = error.message
            return
        case .success(let target):
            do {
                try services.settings.setDailyTarget(target)
                dailyTargetError = nil
            } catch {
                dailyTargetError = message(error)
                return
            }
        }
        await store?.changed()
    }

    /// Turns iCloud Sync on (only when the account is usable; otherwise `syncProblem` says why) or
    /// off (keeping the sync state, so turning it on again resumes).
    public func setCloudSync(_ enabled: Bool) async {
        if enabled {
            guard let sync = services.sync else {
                syncProblem = "iCloud Sync is off in this build"
                return
            }
            if let problem = SettingsRepository.accountProblem(await sync.accountStatus()) {
                syncProblem = problem
                return
            }
        }
        syncProblem = nil
        try? services.settings.setCloudSyncEnabled(enabled)
        reload()
        if enabled { await store?.syncNow() }
    }

    public func syncNow() async {
        await store?.syncNow()
    }
}
