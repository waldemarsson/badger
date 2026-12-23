import BadgerCore
import SwiftUI

/// Live preview chips for a parsed quick-add plan, shared by `TasksView` and `QuickAddTaskSheet`.
struct QuickAddPreview: View {
    let dueDate: String?
    let dueTime: String?
    let hasDueReminder: Bool
    let repeatLabel: String
    let matchedPhrase: Bool
    let fallbackLabel: String
    let now: LocalDateTime
    var showReturnHint = false
    var identifier = "tasks.addHint"

    var body: some View {
        HStack(spacing: Spacing.sm) {
            dueChip
            if hasDueReminder {
                HStack(spacing: 4) {
                    Image(systemName: "bell")
                    Text("Reminder at due time")
                }
                .foregroundStyle(Color.theme.accent)
                .lineLimit(1)
            }
            if !repeatLabel.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "repeat")
                    Text(repeatLabel)
                }
                .foregroundStyle(Color.theme.ink2)
                .lineLimit(1)
            }
            if showReturnHint {
                Spacer(minLength: Spacing.xs)
                Text("return to add").foregroundStyle(Color.theme.ink3)
            }
        }
        .font(.theme.footnote)
        .foregroundStyle(Color.theme.ink2)
        .imageScale(.small)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var dueChip: some View {
        if let dueDate {
            let dayText = Self.dayLabel(dueDate, now: now, matchedPhrase: matchedPhrase, fallbackLabel: fallbackLabel)
            let label = dueTime.map { "\(dayText) · \($0)" } ?? dayText
            HStack(spacing: 4) {
                Image(systemName: dueTime == nil ? "calendar" : "clock")
                Text(label)
            }
            .foregroundStyle(matchedPhrase ? Color.theme.ink : Color.theme.ink2)
            .lineLimit(1)
        } else {
            HStack(spacing: 4) {
                Image(systemName: "calendar")
                Text(fallbackLabel)
            }
            .foregroundStyle(Color.theme.ink2)
            .lineLimit(1)
        }
    }

    private static func dayLabel(
        _ dueDate: String, now: LocalDateTime, matchedPhrase: Bool, fallbackLabel: String
    ) -> String {
        if !matchedPhrase { return fallbackLabel }
        if dueDate == now.date.description { return "Today" }
        if dueDate == now.date.adding(days: 1).description { return "Tomorrow" }
        return TaskLists.formatDay(dueDate, now: now)
    }
}

/// Compact bottom sheet for creating a task from the global Quick Add FAB or a note's `⋯` menu,
/// powered by the English + Swedish natural-language parser with optional explicit Due date / Due
/// time / Notes.
struct QuickAddTaskSheet: View {
    let tasks: TasksViewModel
    let defaultDueDate: LocalDate?
    /// The note the task will link.
    var noteSyncId: String?
    @Environment(\.dismiss) private var dismiss

    @State private var rawTitle = ""
    @State private var notes = ""
    /// `nil` = follow NLP/default, `.some(nil)` = explicitly cleared, `.some(.some(d))` = picked `d`.
    @State private var dueDateOverride: LocalDate??
    /// `nil` = follow NLP, `.some(nil)` = explicitly cleared, `.some(.some(t))` = picked `t`.
    @State private var dueTimeOverride: TimeOfDay??
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    ErrorBanner(message: errorMessage, identifier: "quickAdd.task.error")
                        .flatRow(top: Spacing.xs, bottom: Spacing.xs, separator: false)
                }
                Section {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        PhraseField(
                            placeholder: "Add a task (e.g. Call Martin on Sunday)", text: $rawTitle, now: tasks.now,
                            identifier: "quickAdd.task.title", focusOnAppear: true, onSubmit: save)
                        preview
                        // Gone if the note is deleted meanwhile: the task is then saved without a link.
                        if let noteTitle = noteSyncId.flatMap({ tasks.noteTitlesBySyncId[$0] }) {
                            HStack(spacing: 4) {
                                Image(systemName: "link").accessibilityHidden(true)
                                Text("Linked to “\(noteTitle)”")
                                    .lineLimit(2)
                                    .accessibilityIdentifier("quickAdd.task.linkedNote")
                            }
                            .font(.theme.footnote)
                            .foregroundStyle(Color.theme.link)
                            .imageScale(.small)
                        }
                    }
                    .flatRow(top: Spacing.xs, bottom: Spacing.sm)
                }
                Section {
                    Toggle("Due date", isOn: dueDateBinding)
                        .tint(Color.theme.success)
                        .accessibilityIdentifier("quickAdd.task.hasDue")
                        .flatRow()
                    if let effectiveDueDate, let date = LocalDate(effectiveDueDate) {
                        DatePicker(
                            "Date",
                            selection: Binding(
                                get: { date.pickerDate },
                                set: { dueDateOverride = .some(LocalDateTime($0).date) }),
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("quickAdd.task.dueDate")
                        .flatRow()
                        Toggle("Due time", isOn: dueTimeBinding)
                            .tint(Color.theme.success)
                            .accessibilityIdentifier("quickAdd.task.hasTime")
                            .flatRow()
                        if let effectiveDueTime, let time = TimeOfDay(effectiveDueTime) {
                            DatePicker(
                                "Time",
                                selection: Binding(
                                    get: { LocalDateTime(date: date, time: time).instant() ?? .now },
                                    set: { dueTimeOverride = .some(LocalDateTime($0).timeOfDay) }),
                                displayedComponents: .hourAndMinute
                            )
                            .accessibilityIdentifier("quickAdd.task.dueTime")
                            .flatRow()
                        }
                    }
                    TextField("Notes", text: $notes, axis: .vertical)
                        .font(.theme.body)
                        .lineLimit(2...)
                        .accessibilityIdentifier("quickAdd.task.notes")
                        .flatRow()
                }
            }
            .flatList()
            .font(.theme.body)
            .tint(Color.theme.accent)
            .accessibilityIdentifier("screen.quickAddTask")
            .navigationTitle("New task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("quickAdd.task.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("quickAdd.task.save")
                }
            }
            .onChange(of: rawTitle) { _, _ in errorMessage = nil }
        }
        .presentationDetents([.medium, .large])
    }

    private var nlpPlan: TimePhrases.QuickAddPlan {
        TimePhrases.planQuickAdd(rawTitle, now: tasks.now, fallbackDueDate: defaultDueDate)
    }

    private var effectiveDueDate: String? {
        if let override = dueDateOverride { return override?.description }
        return nlpPlan.dueDate
    }

    private var effectiveDueTime: String? {
        guard effectiveDueDate != nil else { return nil }
        if let override = dueTimeOverride { return override?.description }
        return nlpPlan.dueTime
    }

    private var effectiveReminders: [ReminderInput] {
        guard effectiveDueDate != nil, effectiveDueTime != nil, !nlpPlan.reminders.isEmpty else { return [] }
        return nlpPlan.reminders
    }

    private var defaultDueLabel: String {
        defaultDueDate == tasks.now.date ? "Due today" : "No due date"
    }

    private var matchedEffectiveDate: Bool {
        dueDateOverride != nil || nlpPlan.matchedPhrase
    }

    private var preview: some View {
        QuickAddPreview(
            dueDate: effectiveDueDate,
            dueTime: effectiveDueTime,
            hasDueReminder: !effectiveReminders.isEmpty,
            repeatLabel: nlpPlan.repeatLabel,
            matchedPhrase: matchedEffectiveDate,
            fallbackLabel: dueDateOverride == .some(nil) ? "No due date" : defaultDueLabel,
            now: tasks.now,
            identifier: "quickAdd.task.preview")
    }

    private var dueDateBinding: Binding<Bool> {
        Binding(
            get: { effectiveDueDate != nil },
            set: { on in
                if on {
                    let seed = nlpPlan.dueDate.flatMap(LocalDate.init) ?? defaultDueDate ?? tasks.now.date
                    dueDateOverride = .some(seed)
                } else {
                    dueDateOverride = .some(nil)
                    dueTimeOverride = nil
                }
            })
    }

    private var dueTimeBinding: Binding<Bool> {
        Binding(
            get: { effectiveDueTime != nil },
            set: { on in
                if on {
                    let seed = nlpPlan.dueTime.flatMap(TimeOfDay.init) ?? TimeOfDay(hour: 9, minute: 0)
                    dueTimeOverride = .some(seed)
                } else {
                    dueTimeOverride = .some(nil)
                }
            })
    }

    private func save() {
        let plan = nlpPlan
        if let problem = plan.validationError {
            errorMessage = problem
            return
        }
        let input = TaskInput(
            title: plan.title,
            notes: notes,
            dueDate: effectiveDueDate,
            dueTime: effectiveDueTime,
            repeatRule: plan.repeatRule,
            weekdays: plan.weekdays,
            monthDay: plan.monthDay)
        if let problem = tasks.problem(with: input) {
            errorMessage = problem
            return
        }
        let reminders = effectiveReminders
        dismiss()
        Task { await tasks.create(input, reminders: reminders, noteSyncId: noteSyncId) }
    }
}
