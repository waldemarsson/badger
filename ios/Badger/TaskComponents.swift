import BadgerCore
import SwiftUI

/// One task, R1 · Todoist Split: completion circle, title (up to 2 lines) and at most one metadata
/// line (section-aware due, repeat / reminder glyphs, linked note on the right).
struct TaskRow: View {
    let task: TaskItem
    let now: LocalDateTime
    /// The section the row sits in; `nil` in a mixed list (Today's Needs attention).
    var section: TaskLists.Group?
    /// The linked note's title; `nil` until that note has synced.
    var noteTitle: String?
    /// Opens the linked note.
    var openNote: (() -> Void)?
    /// Quick reschedule action; overdue open rows expose a trailing calendar menu for it.
    var reschedule: ((RescheduleChoice) -> Void)?
    let toggle: () -> Void

    var body: some View {
        let meta = TaskLists.rowMeta(task, in: section, now: now)
        HStack(alignment: .top, spacing: 0) {
            Button(action: toggle) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(circleColor())
                    .minimumHitTarget()
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(task.done ? "Reopen \(task.title)" : "Complete \(task.title)")
            .accessibilityIdentifier("task.\(task.done ? "reopen" : "complete").\(task.title)")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.theme.body)
                    .strikethrough(task.done)
                    .foregroundStyle(task.done ? Color.theme.ink3 : Color.theme.ink)
                    .lineLimit(2)
                if !meta.isEmpty { metaLine(meta) }
            }
            .padding(.top, Spacing.rowY)
            .padding(.bottom, Spacing.rowY)
            Spacer(minLength: 0)
            if let reschedule, TaskLists.isPastDue(task, now: now) {
                Menu {
                    RescheduleMenuContent(choices: RescheduleChoice.rowChoices(for: task, now: now), now: now) {
                        choice in
                        reschedule(choice)
                    }
                } label: {
                    Image(systemName: "calendar")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.theme.ink2)
                        .frame(width: HitTarget.minimum, height: HitTarget.minimum)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Reschedule \(task.title)")
                .accessibilityIdentifier("task.reschedule.\(task.title)")
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task.row.\(task.title)")
    }

    private func circleColor() -> Color {
        task.done ? .theme.accent : TaskLists.needsAttention(task, now: now) ? .theme.danger : .theme.ink3
    }

    private func metaLine(_ meta: TaskLists.RowMeta) -> some View {
        HStack(spacing: 6) {
            if let due = meta.due {
                Text(due).foregroundStyle(dueColor(meta.dueTone))
            }
            if meta.repeats {
                Image(systemName: "repeat")
                    .accessibilityLabel(TaskLists.repeatLabel(task))
                    .accessibilityIdentifier("task.repeat.\(task.title)")
            }
            switch meta.reminder {
            case .sent:
                Image(systemName: "bell.badge")
                    .foregroundStyle(Color.theme.accent)
                    .accessibilityLabel("Reminder sent")
                    .accessibilityIdentifier("task.reminder.\(task.title)")
            case .pending(let time):
                HStack(spacing: 2) {
                    Image(systemName: "bell")
                    if let time { Text(time) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(time.map { "Reminder at \($0)" } ?? "Reminder")
                .accessibilityIdentifier("task.reminder.\(task.title)")
            case nil:
                EmptyView()
            }
            Spacer(minLength: Spacing.sm)
            if meta.linkedNote {
                Button {
                    openNote?()
                } label: {
                    Label(noteTitle ?? "Linked note", systemImage: "link")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(Color.theme.link)
                        .lineLimit(1)
                        .frame(minHeight: HitTarget.minimum)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .disabled(openNote == nil)
                .layoutPriority(-1)
                .accessibilityIdentifier("task.note.\(task.title)")
            }
        }
        .font(.theme.footnote)
        .foregroundStyle(Color.theme.ink2)
        .imageScale(.small)
    }

    private func dueColor(_ tone: TaskLists.DueTone) -> Color {
        switch tone {
        case .danger: .theme.danger
        case .warning: .theme.warning
        case .muted: .theme.ink2
        }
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
    @State private var dismissedId: UUID?

    var body: some View {
        if let visible = pending.flatMap({ $0.id == dismissedId ? nil : $0 }) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.theme.toastAction)
                    .accessibilityHidden(true)
                Text(visible.message)
                    .font(.theme.subhead)
                    .foregroundStyle(Color.theme.onToast)
                    .lineLimit(2)
                    .accessibilityIdentifier("undo.message")
                Spacer(minLength: 0)
                Button {
                    dismissedId = visible.id
                    Task { await undo() }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.theme.subhead.weight(.semibold))
                        .foregroundStyle(Color.theme.toastAction)
                        .minimumHitTarget()
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("undo.button")
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .background(Color.theme.toast, in: RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .padding(.horizontal, Spacing.md)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("undo.toast")
            // Real time, not the store's clock: a `-badger-now` launch never moves that clock.
            .task(id: visible.id) {
                try? await Task.sleep(for: .seconds(Self.visibleFor))
                if !Task.isCancelled { dismissedId = visible.id }
            }
        }
    }
}

/// An inline message in `danger` under a field.
struct ErrorText: View {
    let message: String?
    let identifier: String

    var body: some View {
        if let message {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Color.theme.danger)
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

extension TimeOfDay {
    /// This time on a day without a clock change, for a `DatePicker`.
    var pickerDate: Date {
        LocalDate(year: 2026, month: 1, day: 15).flatMap { LocalDateTime(date: $0, time: self).instant() } ?? .now
    }
}

extension Date {
    /// `YYYY-MM-DD` on the local clock.
    var dayString: String { LocalDateTime(self).date.description }
    /// `HH:MM` on the local clock.
    var timeString: String { LocalDateTime(self).timeOfDay.description }
}
