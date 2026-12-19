import BadgerCore
import SwiftUI

/// Edits one task: title, notes, due date and time, repeat, reminders; or deletes it.
struct TaskDetailView: View {
    let tasks: TasksViewModel
    let taskId: Int64
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var notes = ""
    @State private var hasDue = false
    @State private var dueDate = Date.now
    @State private var hasTime = false
    @State private var dueTime = Date.now
    @State private var repeatRule = "none"
    @State private var weekdays: Set<Int> = []
    @State private var monthDay = 1
    @State private var customReminder = Date.now.addingTimeInterval(3600)
    @State private var confirmDelete = false
    @State private var problem: String?
    @State private var loaded = false

    private static let rules = [
        ("none", "None"), ("daily", "Daily"), ("weekdays", "Weekdays"), ("weekly", "Weekly"), ("monthly", "Monthly"),
    ]
    private static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    var body: some View {
        NavigationStack {
            if let task = tasks.task(id: taskId) {
                form(task)
                    .onAppear { load(task) }
            } else {
                ContentUnavailableView("Task deleted", systemImage: "trash")
            }
        }
    }

    private func form(_ task: TaskItem) -> some View {
        List {
            if let message = problem ?? tasks.errorMessage {
                ErrorBanner(message: message, identifier: "detail.error")
                    .flatRow(top: Spacing.sm, bottom: Spacing.xs, separator: false)
            }
            Section {
                TextField("Title", text: $title)
                    .font(.theme.body)
                    .accessibilityIdentifier("detail.title")
                    .flatRow()
                TextField("Notes", text: $notes, axis: .vertical)
                    .font(.theme.body)
                    .lineLimit(2...)
                    .accessibilityIdentifier("detail.notes")
                    .flatRow()
            } header: {
                SectionHeader(title: "Task", tone: problem == nil ? .accent : .danger)
            }
            Section {
                Toggle("Due date", isOn: $hasDue.animation())
                    .accessibilityIdentifier("detail.hasDue")
                    .tint(Color.theme.success)
                    .flatRow()
                if hasDue {
                    DatePicker("Date", selection: $dueDate, displayedComponents: .date)
                        .accessibilityIdentifier("detail.dueDate")
                        .flatRow()
                    Toggle("Due time", isOn: $hasTime.animation())
                        .accessibilityIdentifier("detail.hasTime")
                        .tint(Color.theme.success)
                        .flatRow()
                    if hasTime {
                        DatePicker("Time", selection: $dueTime, displayedComponents: .hourAndMinute)
                            .accessibilityIdentifier("detail.dueTime")
                            .flatRow()
                    }
                }
            } header: {
                SectionHeader(title: "Due", tone: .warning)
            }
            Section {
                Picker("Repeat", selection: $repeatRule) {
                    ForEach(Self.rules, id: \.0) { rule, label in Text(label).tag(rule) }
                }
                .accessibilityIdentifier("detail.repeat")
                .flatRow()
                if repeatRule == "weekly" { weekdayChips.flatRow(top: Spacing.xs, bottom: Spacing.xs) }
                if repeatRule == "monthly" {
                    Stepper("Day \(monthDay) of the month", value: $monthDay, in: 1...31)
                        .accessibilityIdentifier("detail.monthDay")
                        .flatRow()
                }
            } header: {
                SectionHeader(title: "Repeat", tone: .accent)
            }
            reminders(task)
            Section {
                Button("Delete task", role: .destructive) { confirmDelete = true }
                    .foregroundStyle(Color.theme.danger)
                    .frame(minHeight: HitTarget.minimum)
                    .accessibilityIdentifier("detail.delete")
                    .flatRow(top: 0, bottom: 0)
            }
        }
        .flatList()
        .font(.theme.body)
        .tint(Color.theme.accent)
        .accessibilityIdentifier("screen.taskDetail")
        .navigationTitle("Task")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    tasks.errorMessage = nil
                    dismiss()
                }
                .accessibilityIdentifier("detail.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(task) }.accessibilityIdentifier("detail.save")
            }
        }
        .confirmationDialog("Delete “\(task.title)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                dismiss()
                Task { await tasks.delete(task) }
            }
            .accessibilityIdentifier("detail.confirmDelete")
        }
    }

    private var weekdayChips: some View {
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { day in
                let on = weekdays.contains(day)
                Button(Self.dayNames[day - 1]) {
                    if on { weekdays.remove(day) } else { weekdays.insert(day) }
                }
                .font(.theme.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(on ? Color.theme.onAccent : Color.theme.ink)
                .background(
                    on ? Color.theme.accent : Color.theme.surfaceAlt,
                    in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                )
                .frame(minHeight: HitTarget.minimum)
                .contentShape(.rect)
                .buttonStyle(.borderless)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("detail.weekday.\(day)")
            }
        }
    }

    /// Reminders change the saved task right away; presets count from the due shown in the sheet,
    /// which is saved along with a preset reminder.
    private func reminders(_ task: TaskItem) -> some View {
        Section {
            ForEach(task.reminders) { reminder in
                HStack(spacing: Spacing.md) {
                    Image(systemName: "bell")
                        .foregroundStyle(Color.theme.accent)
                        .frame(width: 30, height: 30)
                        .background(Color.theme.accentTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(TaskLists.reminderLabel(reminder)).font(.theme.body).foregroundStyle(Color.theme.ink)
                        Text(reminderDetail(reminder))
                            .font(.theme.footnote)
                            .foregroundStyle(Color.theme.ink2)
                    }
                    Spacer()
                    IconButton(systemImage: "trash", label: "Delete reminder", tint: .theme.danger) {
                        Task { await tasks.deleteReminder(reminder) }
                    }
                    .accessibilityIdentifier("detail.reminder.delete.\(reminder.id)")
                }
                .accessibilityIdentifier("detail.reminder")
                .flatRow(top: Spacing.xs, bottom: Spacing.xs)
            }
            .onDelete { offsets in
                for index in offsets { Task { await tasks.deleteReminder(task.reminders[index]) } }
            }
            if task.reminders.count < TaskRepository.maxReminders {
                ForEach(tasks.reminderPresets(for: task, draft: draft), id: \.offset) { preset in
                    Button {
                        Task { await tasks.addReminder(to: task, .offset(preset.offset), draft: draft) }
                    } label: {
                        HStack {
                            Label(preset.label, systemImage: "bell.badge")
                                .foregroundStyle(preset.disabled ? Color.theme.ink3 : Color.theme.ink)
                            Spacer()
                            Text(preset.hint).font(.theme.footnote).foregroundStyle(Color.theme.ink2)
                        }
                        .frame(minHeight: HitTarget.minimum)
                        .contentShape(.rect)
                    }
                    .disabled(preset.disabled)
                    .accessibilityIdentifier("detail.preset.\(preset.offset)")
                    .flatRow(top: 0, bottom: 0)
                }
                HStack {
                    DatePicker("Custom", selection: $customReminder)
                        .accessibilityIdentifier("detail.customReminder")
                    Button("Add") {
                        let at = LocalDateTime(customReminder).minuteFloor.description
                        Task { await tasks.addReminder(to: task, .at(at)) }
                    }
                    .buttonStyle(.compactBordered)
                    .accessibilityIdentifier("detail.addCustomReminder")
                }
                .flatRow(top: Spacing.xs, bottom: Spacing.xs)
            } else {
                // At the cap (`TaskRepository.maxReminders`) presets and Custom are hidden.
                Label(
                    "\(TaskRepository.maxReminders) of \(TaskRepository.maxReminders) reminders. Delete one to add another.",
                    systemImage: "info.circle"
                )
                .font(.theme.footnote)
                .foregroundStyle(Color.theme.ink2)
                .accessibilityIdentifier("detail.remindersFull")
                .flatRow()
            }
        } header: {
            SectionHeader(
                title: "Reminders", tone: .accent, sub: "\(task.reminders.count) of \(TaskRepository.maxReminders)")
        }
    }

    private func reminderDetail(_ reminder: ReminderItem) -> String {
        let when = reminder.fireAt.map { TaskLists.formatWhen($0, now: tasks.now) } ?? "Needs a due date"
        return switch reminder.state {
        case .pending: reminder.snoozedUntil != nil ? "\(when) · snoozed" : when
        case .sent: "Sent · \(when)"
        case .dismissed: "Done · \(when)"
        }
    }

    private func load(_ task: TaskItem) {
        guard !loaded else { return }
        loaded = true
        title = task.title
        notes = task.notes ?? ""
        let due = task.dueDate.flatMap(LocalDate.init)
        hasDue = due != nil
        dueDate = (due ?? tasks.now.date).pickerDate
        let time = task.dueTime.flatMap(TimeOfDay.init) ?? TimeOfDay(hour: 9, minute: 0)
        hasTime = task.dueTime != nil
        dueTime = time.flatMap { LocalDateTime(date: tasks.now.date, time: $0).instant() } ?? .now
        repeatRule = task.repeatRule
        weekdays = Set(task.weekdays)
        monthDay = task.monthDay ?? due?.day ?? 1
        customReminder = tasks.now.adding(minutes: 60).minuteFloor.instant() ?? .now
    }

    /// The sheet's fields as an edit, saved or not.
    private var draft: TaskInput {
        TaskInput(
            title: title, notes: notes.isEmpty ? nil : notes, dueDate: hasDue ? dueDate.dayString : nil,
            dueTime: hasDue && hasTime ? dueTime.timeString : nil, repeatRule: repeatRule,
            weekdays: repeatRule == "weekly" ? weekdays.sorted() : [],
            monthDay: repeatRule == "monthly" ? monthDay : nil)
    }

    private func save(_ task: TaskItem) {
        let input = draft
        problem = tasks.problem(with: input)
        guard problem == nil else { return }
        // Close now: the save is instant, but `update` also waits for notifications and sync.
        dismiss()
        Task { await tasks.update(task, input) }
    }
}
