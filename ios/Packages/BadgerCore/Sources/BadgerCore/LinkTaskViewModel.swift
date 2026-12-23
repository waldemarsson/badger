import Foundation
import Observation

/// The "Link a task" sheet of one note: the tasks it offers, and linking or unlinking them.
@MainActor @Observable
public final class LinkTaskViewModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public var task: TaskItem
        /// Linked to this note.
        public var isLinked: Bool
        /// The other note the task links; linking it here moves the link.
        public var otherNote: String?
        public var id: Int64 { task.id }
    }

    public enum EmptyState: Equatable, Sendable {
        case noOpenTasks
        case noMatch(String)
    }

    public var query = ""
    public private(set) var errorMessage: String?

    private let tasks: TasksViewModel
    private let noteSyncId: String
    /// Done tasks unlinked in this sheet: still listed, so a wrong tap can be undone.
    private var unlinkedDone: Set<Int64> = []

    public init(tasks: TasksViewModel, noteSyncId: String) {
        self.tasks = tasks
        self.noteSyncId = noteSyncId
    }

    /// Open tasks, soonest due first, then the done ones linked here, narrowed by the query.
    public var rows: [Row] {
        let terms = SearchViewModel.terms(query)
        return tasks.all.compactMap { task in
            let isLinked = task.noteSyncId == noteSyncId
            guard !task.done || isLinked || unlinkedDone.contains(task.id), SearchViewModel.contains(task, terms)
            else { return nil }
            let linksOther = task.noteSyncId != nil && !isLinked
            return Row(
                task: task, isLinked: isLinked,
                otherNote: linksOther ? tasks.linkedNoteTitle(task) ?? "Linked note" : nil)
        }
    }

    /// The message to show, below any done task still listed; `nil` when there are tasks to pick.
    public var emptyState: EmptyState? {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty, rows.isEmpty { return .noMatch(search) }
        return tasks.all.contains { !$0.done } ? nil : .noOpenTasks
    }

    /// Links the row's task to this note (moving it from another), or unlinks it.
    public func toggle(_ row: Row) async {
        if row.isLinked, row.task.done { unlinkedDone.insert(row.id) }
        errorMessage = await tasks.setLinked(row.task, !row.isLinked, noteSyncId: noteSyncId)
    }
}
