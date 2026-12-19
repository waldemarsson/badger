import BadgerCore
import SwiftUI

// Shared A+C pieces (`docs/ios-design/DESIGN-CONTRACT.md` §3): section micro-headers, the sent
// reminders strip, compact tactile buttons, error banners and the flat-row modifier.

/// A section's tone: its header dot (and the due colour of the rows it describes).
enum Tone {
    case danger, warning, accent, success, link, muted

    var color: Color {
        switch self {
        case .danger: .theme.danger
        case .warning: .theme.warning
        case .accent: .theme.accent
        case .success: .theme.success
        case .link: .theme.link
        case .muted: .theme.ink3
        }
    }

    init(_ group: TaskLists.Group) {
        switch group {
        case .overdue: self = .danger
        case .today: self = .warning
        case .tomorrow, .week: self = .accent
        case .later, .none: self = .muted
        case .done: self = .success
        }
    }
}

/// Tracked uppercase `micro` text.
struct MicroText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.theme.micro)
            .textCase(.uppercase)
            .tracking(0.9)
    }
}

/// Dot in the section's tone, micro title, optional `· sub`, count pill and trailing actions.
struct SectionHeader<Actions: View>: View {
    let title: String
    var tone: Tone = .accent
    var sub: String?
    var count: Int?
    var titleIdentifier: String?
    var subIdentifier: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: Spacing.sm) {
            Circle().fill(tone.color).frame(width: 8, height: 8).accessibilityHidden(true)
            MicroText(title)
                .foregroundStyle(Color.theme.ink)
                .accessibilityLabel(title)
                .accessibilityIdentifier(titleIdentifier ?? "")
            if let sub {
                HStack(spacing: Spacing.xs) {
                    Text("·").accessibilityHidden(true)
                    Text(sub).accessibilityIdentifier(subIdentifier ?? "")
                }
                .font(.theme.footnote)
                .foregroundStyle(Color.theme.ink2)
                .lineLimit(1)
            }
            if let count {
                Text("\(count)")
                    .font(.theme.caption)
                    .foregroundStyle(Color.theme.ink2)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Color.theme.surfaceAlt, in: .capsule)
            }
            Spacer(minLength: 0)
            actions
        }
        .textCase(nil)
        .frame(minHeight: HitTarget.minimum)
        .listRowInsets(EdgeInsets(top: 0, leading: Spacing.rowX, bottom: 0, trailing: Spacing.sm))
    }
}

extension SectionHeader where Actions == EmptyView {
    init(
        title: String, tone: Tone = .accent, sub: String? = nil, count: Int? = nil, titleIdentifier: String? = nil,
        subIdentifier: String? = nil
    ) {
        self.init(
            title: title, tone: tone, sub: sub, count: count, titleIdentifier: titleIdentifier,
            subIdentifier: subIdentifier
        ) { EmptyView() }
    }
}

/// A 44 × 44 pt icon button in `ink2` (header actions, history arrows).
struct IconButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .theme.ink2
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(width: HitTarget.minimum, height: HitTarget.minimum)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .tint(tint)
        .accessibilityLabel(label)
    }
}

/// Tactile compact buttons: drawn 34 pt tall, tapped in 44 pt. Filled = `accent` / `onAccent`;
/// bordered = `surface` with a `controlBorder` hairline and `ink` text.
struct CompactButtonStyle: ButtonStyle {
    enum Kind {
        case filled, bordered
    }

    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        Drawn(kind: kind, configuration: configuration)
    }

    private struct Drawn: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            configuration.label
                .font(.theme.subhead.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .imageScale(.small)
                .frame(height: HitTarget.compactButton)
                .foregroundStyle(kind == .filled ? Color.theme.onAccent : Color.theme.ink)
                .background(kind == .filled ? Color.theme.accent : Color.theme.surface, in: shape)
                .overlay {
                    if kind == .bordered { shape.strokeBorder(Color.theme.controlBorder, lineWidth: 1) }
                }
                .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
                .minimumHitTarget()
        }
    }
}

extension ButtonStyle where Self == CompactButtonStyle {
    static var compactFilled: CompactButtonStyle { CompactButtonStyle(kind: .filled) }
    static var compactBordered: CompactButtonStyle { CompactButtonStyle(kind: .bordered) }
}

/// Inline `dangerTint` banner (form errors sit at the top, so Save/Cancel stay visible).
struct ErrorBanner: View {
    let message: String?
    let identifier: String

    var body: some View {
        if let message {
            Banner(message: message, systemImage: "exclamationmark.triangle.fill", tone: .danger)
                .accessibilityIdentifier(identifier)
        }
    }
}

/// Icon + wrapping footnote text on the tone's tint.
struct Banner: View {
    let message: String
    let systemImage: String
    let tone: Tone

    var body: some View {
        Label {
            Text(message).foregroundStyle(Color.theme.ink).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tone.color)
        }
        .font(.theme.footnote)
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tone == .danger ? Color.theme.dangerTint : Color.theme.warningTint,
            in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Shared quick-reschedule menu items for the sent-reminders strip, overdue row menus, and context
/// menus.
struct RescheduleMenuContent: View {
    let choices: [RescheduleChoice]
    let now: LocalDateTime
    let action: (RescheduleChoice) -> Void

    var body: some View {
        ForEach(choices, id: \.self) { choice in
            let hint = choice.hint(now: now)
            Button {
                action(choice)
            } label: {
                Label {
                    Text(choice.label)
                    if !hint.isEmpty { Text(hint) }
                } icon: {
                    Image(systemName: Self.icon(for: choice))
                }
            }
        }
    }

    private static func icon(for choice: RescheduleChoice) -> String {
        switch choice {
        case .inOneHour: "clock"
        case .today: "sun.max"
        case .tomorrow: "sunrise"
        case .weekend: "calendar"
        case .nextWeek: "calendar.badge.plus"
        case .none: "xmark.circle"
        }
    }
}

/// Open tasks' sent reminders at the top of Today and Tasks: two rows, then `+N more`.
struct ReminderStrip: View {
    let sent: [TaskLists.SentReminder]
    let now: LocalDateTime
    let snooze: (ReminderItem, SnoozeChoice) async -> Void
    let reschedule: (TaskItem, RescheduleChoice) async -> Void
    let dismiss: (ReminderItem) async -> Void
    @State private var expanded = false

    var body: some View {
        let strip = TaskLists.reminderStrip(sent, expanded: expanded)
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        VStack(spacing: 0) {
            ForEach(Array(strip.visible.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().overlay(Color.theme.controlBorder) }
                row(item)
            }
            if strip.hidden > 0 || (expanded && sent.count > TaskLists.reminderStripLimit) {
                Divider().overlay(Color.theme.controlBorder)
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Text(strip.hidden > 0 ? TaskLists.moreRemindersLabel(strip.hidden) : "Show fewer")
                        Image(systemName: expanded ? "chevron.up" : "chevron.right").font(.caption2.bold())
                        Spacer(minLength: 0)
                    }
                    .font(.theme.footnote.weight(.semibold))
                    .foregroundStyle(Color.theme.accent)
                    .padding(.horizontal, Spacing.md)
                    .frame(minHeight: HitTarget.minimum)
                    .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("reminders.more")
            }
        }
        .background(Color.theme.accentTint, in: shape)
        .overlay(shape.strokeBorder(Color.theme.controlBorder, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reminders.strip")
    }

    private func row(_ item: TaskLists.SentReminder) -> some View {
        let title = item.task.title
        let canReschedule = TaskLists.canRescheduleReminder(item.task, item.reminder, now: now)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                Image(systemName: "bell.badge")
                    .foregroundStyle(Color.theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.theme.body)
                        .foregroundStyle(Color.theme.ink)
                        .lineLimit(2)
                    Text(TaskLists.sentLabel(item, now: now))
                        .font(.theme.footnote)
                        .foregroundStyle(Color.theme.ink2)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            }
            HStack(spacing: Spacing.sm) {
                Menu {
                    ForEach(SnoozeChoice.allCases, id: \.self) { choice in
                        Button(choice.label, systemImage: "clock") {
                            Task { await snooze(item.reminder, choice) }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("Snooze")
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                }
                .buttonStyle(.compactFilled)
                .accessibilityLabel("Snooze \(title)")
                .accessibilityIdentifier("reminder.snooze.\(title)")
                if canReschedule {
                    Menu {
                        RescheduleMenuContent(choices: RescheduleChoice.stripChoices(now: now), now: now) { choice in
                            Task { await reschedule(item.task, choice) }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("Reschedule")
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }
                    }
                    .buttonStyle(.compactBordered)
                    .accessibilityLabel("Reschedule \(title)")
                    .accessibilityIdentifier("reminder.reschedule.\(title)")
                }
                Button("Dismiss") { Task { await dismiss(item.reminder) } }
                    .buttonStyle(.compactBordered)
                    .accessibilityLabel("Dismiss \(title)")
                    .accessibilityIdentifier("reminder.dismiss.\(title)")
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Spacing.md)
        .padding(.top, Spacing.sm)
        .padding(.bottom, 2)
    }
}

/// Actions performed by the global bottom-right Quick Add FAB menu.
struct QuickAddActions {
    var newTask: () -> Void
    var newNote: () -> Void
}

private struct QuickAddActionsKey: EnvironmentKey {
    static let defaultValue = QuickAddActions(newTask: {}, newNote: {})
}

extension EnvironmentValues {
    var quickAddActions: QuickAddActions {
        get { self[QuickAddActionsKey.self] }
        set { self[QuickAddActionsKey.self] = newValue }
    }
}

/// Circular bottom-right `+` FAB that opens a native Menu with New Task and New Note.
struct QuickAddFAB: View {
    @Environment(\.quickAddActions) private var actions

    var body: some View {
        Menu {
            Button(action: actions.newTask) {
                Label("New Task", systemImage: "checkmark.circle")
            }
            .accessibilityIdentifier("quickAdd.newTask")
            Button(action: actions.newNote) {
                Label("New Note", systemImage: "note.text")
            }
            .accessibilityIdentifier("quickAdd.newNote")
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.theme.onAccent)
                .frame(width: 54, height: 54)
                .background(Color.theme.accent, in: .circle)
                .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
                .contentShape(.circle)
        }
        .accessibilityLabel("Quick add")
        .accessibilityIdentifier("quickAdd.button")
    }
}

/// Shared bottom overlay on primary tabs: keeps the Quick Add FAB anchored above the tab bar and
/// shifts it cleanly above `UndoToast` whenever a completion undo banner is showing. Uses an
/// overlay with explicit list bottom margin rather than `.safeAreaInset` on `List`, avoiding
/// dynamic `UICollectionView` inset relayouts during keyboard, menu, and dialog transitions.
struct TabBottomOverlay: View {
    /// Bottom scroll clearance so the last list row can scroll completely above the 54 pt FAB.
    static let scrollClearance: CGFloat = 76

    var pendingUndo: PendingUndo?
    var undo: (() async -> Void)?

    var body: some View {
        VStack(alignment: .trailing, spacing: Spacing.sm) {
            HStack {
                Spacer(minLength: 0)
                QuickAddFAB()
                    .padding(.trailing, Spacing.md)
            }
            if let undo {
                UndoToast(pending: pendingUndo, undo: undo)
            }
        }
        .padding(.bottom, 12)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

extension View {
    /// An edge-to-edge row on `bg` with the screen inset (flat hairline list).
    func flatRow(top: CGFloat = Spacing.rowY, bottom: CGFloat = Spacing.rowY, separator: Bool = true) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: Spacing.rowX, bottom: bottom, trailing: Spacing.rowX))
            .listRowBackground(Color.theme.bg)
            .listRowSeparatorTint(Color.theme.separator)
            .listRowSeparator(separator ? .automatic : .hidden)
    }

    /// The screen's flat list: plain style on `bg`.
    func flatList() -> some View {
        listStyle(.plain)
            .listSectionSpacing(18)
            .environment(\.defaultMinListHeaderHeight, 0)
            .scrollContentBackground(.hidden)
            .background(Color.theme.bg)
    }
}
