import BadgerCore
import SwiftUI

/// One task: a complete (or reopen) button, its title and due / repeat / reminder chips.
struct TaskRow: View {
    let task: TaskItem
    let now: LocalDateTime
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button(action: toggle) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.done ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(task.done ? "Reopen \(task.title)" : "Complete \(task.title)")
            .accessibilityIdentifier("task.\(task.done ? "reopen" : "complete").\(task.title)")

            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .strikethrough(task.done)
                    .foregroundStyle(task.done ? .secondary : .primary)
                chips
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task.row.\(task.title)")
    }

    @ViewBuilder private var chips: some View {
        let due = dueLabel
        let repeats = TaskLists.repeatLabel(task)
        let sent = TaskLists.hasSentReminder(task)
        let pending = task.reminders.filter { $0.state == .pending }.count
        if due != nil || !repeats.isEmpty || sent || pending > 0 {
            HStack(spacing: 10) {
                if let due {
                    Label(due, systemImage: "calendar")
                        .foregroundStyle(TaskLists.isPastDue(task, now: now) ? .red : .secondary)
                }
                if !repeats.isEmpty {
                    Label(repeats, systemImage: "repeat")
                }
                if sent {
                    Label("Reminder", systemImage: "bell.badge.fill").foregroundStyle(.orange)
                } else if pending > 0 {
                    Label("\(pending)", systemImage: "bell")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
    }

    private var dueLabel: String? {
        guard let date = task.dueDate else { return nil }
        guard let time = task.dueTime else {
            return date == now.date.description ? "Today" : TaskLists.formatDay(date, now: now)
        }
        return TaskLists.formatWhen("\(date)T\(time)", now: now)
    }
}

/// `Completed “X”` with Undo, for five seconds after a completion.
struct UndoToast: View {
    /// Debug UI tests keep it up longer: a slow CI runner can take longer than the Undo window to
    /// find and tap the button. (The fixed `-badger-now` clock keeps the undo itself available.)
    private static var visibleFor: TimeInterval {
        #if DEBUG
            if AppLaunchConfig.current.isUITest { return 60 }
        #endif
        return CompletionHoldback.window
    }

    let pending: PendingUndo?
    let undo: () async -> Void
    @State private var visible: PendingUndo?

    var body: some View {
        Group {
            if let visible {
                HStack(spacing: 12) {
                    Text(visible.message)
                        .font(.subheadline)
                        .lineLimit(2)
                        .accessibilityIdentifier("undo.message")
                    Spacer(minLength: 0)
                    Button("Undo") {
                        self.visible = nil
                        Task { await undo() }
                    }
                    .bold()
                    .accessibilityIdentifier("undo.button")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: .capsule)
                .shadow(radius: 6, y: 2)
                .padding(.horizontal)
                .padding(.bottom, 8)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("undo.toast")
            }
        }
        // Real time, not the store's clock: a `-badger-now` launch never moves that clock.
        .task(id: pending?.expires) {
            visible = pending
            guard pending != nil else { return }
            try? await Task.sleep(for: .seconds(Self.visibleFor))
            if !Task.isCancelled { visible = nil }
        }
    }
}

/// A red inline message under a screen's content.
struct ErrorText: View {
    let message: String?
    let identifier: String

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityIdentifier(identifier)
        }
    }
}

// MARK: Store strings ↔ pickers

extension LocalDate {
    /// Noon on this day, for a `DatePicker`.
    var pickerDate: Date {
        LocalDateTime(date: self, hour: 12).instant() ?? .now
    }
}

extension Date {
    /// `YYYY-MM-DD` on the local clock.
    var dayString: String { LocalDateTime(self).date.description }
    /// `HH:MM` on the local clock.
    var timeString: String { LocalDateTime(self).timeOfDay.description }
}
