import BadgerCore
import SwiftUI
import UIKit
import UserNotifications

/// Settings: appearance, the daily hours target, iCloud Sync and notifications.
struct SettingsView: View {
    @Bindable var settings: SettingsViewModel
    let refresh: () async -> Void
    @State private var notifications: UNAuthorizationStatus?
    @State private var copiedSyncError = false
    @FocusState private var targetFocused: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(
                        "Theme",
                        selection: Binding(
                            get: { settings.theme },
                            set: { theme in Task { await settings.setTheme(theme) } })
                    ) {
                        ForEach(Theme.allCases, id: \.self) { theme in
                            Text(theme.label).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.theme")
                    .flatRow(top: Spacing.xs, bottom: Spacing.md, separator: false)
                } header: {
                    SectionHeader(title: "Appearance", tone: .accent)
                }
                dailyTarget
                cloudSync
                notificationSection
            }
            .flatList()
            .font(.theme.body)
            .accessibilityIdentifier("screen.settings")
            .navigationTitle("Settings")
            .toolbarTitleDisplayMode(.inlineLarge)
            .contentMargins(.bottom, TabBottomOverlay.scrollClearance, for: .scrollContent)
            .overlay(alignment: .bottom) {
                TabBottomOverlay()
            }
            .onChange(of: settings.syncErrorText) { _, _ in
                copiedSyncError = false
            }
            .task(id: scenePhase) { await loadNotifications() }
        }
    }

    private var dailyTarget: some View {
        Section {
            LabeledContent("Hours per day") {
                TextField("8", text: $settings.dailyTargetText)
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.done)
                    .multilineTextAlignment(.trailing)
                    .focused($targetFocused)
                    .onSubmit { Task { await settings.commitDailyTarget() } }
                    .accessibilityIdentifier("settings.dailyTarget")
            }
            .foregroundStyle(settings.dailyTargetError == nil ? Color.theme.ink : Color.theme.danger)
            .onChange(of: targetFocused) { _, focused in
                if !focused { Task { await settings.commitDailyTarget() } }
            }
            .flatRow(separator: settings.dailyTargetError == nil)
            if settings.dailyTargetError != nil {
                ErrorText(message: settings.dailyTargetError, identifier: "settings.dailyTargetError")
                    .flatRow(top: 0)
            }
            footer("0–24 hours; 0 turns the target off.")
        } header: {
            SectionHeader(title: "Daily hours target", tone: .success)
        }
    }

    private var cloudSync: some View {
        Section {
            Toggle(
                "iCloud Sync",
                isOn: Binding(
                    get: { settings.syncStatus.enabled },
                    set: { enabled in Task { await settings.setCloudSync(enabled) } })
            )
            .tint(Color.theme.success)
            .accessibilityIdentifier("settings.syncToggle")
            .flatRow()
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(settings.syncLabel)
                        .font(.theme.subhead.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .accessibilityIdentifier("settings.syncStatus")
                }
            }
            .flatRow()
            if let last = settings.syncStatus.lastSyncAt, let date = try? Date(last, strategy: .iso8601) {
                LabeledContent("Last synced", value: date.formatted(date: .abbreviated, time: .shortened))
                    .flatRow()
            }
            if settings.syncStatus.state == .offline {
                Text(CloudSyncStatus.offlineNote)
                    .font(.theme.footnote)
                    .foregroundStyle(Color.theme.ink2)
                    .accessibilityIdentifier("settings.syncOffline")
                    .flatRow(separator: false)
            }
            if let problem = settings.syncErrorText {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Banner(message: problem, systemImage: "exclamationmark.icloud", tone: .warning)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("settings.syncProblem")
                    HStack {
                        Button {
                            UIPasteboard.general.string = problem
                            copiedSyncError = true
                        } label: {
                            Label(
                                copiedSyncError ? "Copied" : "Copy",
                                systemImage: copiedSyncError ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.compactBordered)
                        .accessibilityIdentifier("settings.copySyncError")
                        Spacer(minLength: 0)
                    }
                }
                .flatRow(separator: false)
            }
            HStack {
                Button {
                    Task { await settings.syncNow() }
                } label: {
                    HStack(spacing: 6) {
                        if settings.syncStatus.syncing { ProgressView().controlSize(.mini) }
                        Text("Sync now")
                    }
                }
                .buttonStyle(.compactBordered)
                .disabled(!settings.syncStatus.enabled || settings.syncStatus.syncing)
                .accessibilityIdentifier("settings.syncNow")
                Spacer()
            }
            .flatRow(top: Spacing.xs, bottom: Spacing.xs, separator: false)
            footer("Syncs tasks, handovers and settings with Badger on your Mac.")
        } header: {
            SectionHeader(title: "iCloud Sync", tone: syncTone)
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(.theme.footnote)
            .foregroundStyle(Color.theme.ink2)
            .flatRow(top: 0, separator: false)
    }

    private var syncTone: Tone {
        if settings.syncStatus.syncing { return .muted }
        return switch settings.syncStatus.state {
        case .synced: .success
        case .waiting: .accent
        case .attention: .warning
        case .off, .offline, .first: .muted
        }
    }

    private var statusColor: Color { syncTone.color }

    private var notificationSection: some View {
        Section {
            LabeledContent("Reminders") {
                Text(notificationText).accessibilityIdentifier("settings.notificationStatus")
            }
            .flatRow()
            switch notifications {
            case .notDetermined:
                Button("Allow notifications") {
                    Task {
                        _ = try? await UserNotificationCenterClient().requestAuthorization()
                        await loadNotifications()
                        await refresh()
                    }
                }
                .buttonStyle(.compactFilled)
                .accessibilityIdentifier("settings.allowNotifications")
                .flatRow(top: Spacing.xs, bottom: Spacing.xs, separator: false)
            case .denied:
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.compactBordered)
                .accessibilityIdentifier("settings.openNotificationSettings")
                .flatRow(top: Spacing.xs, bottom: Spacing.xs, separator: false)
            default:
                EmptyView()
            }
            ForEach(DailyNotification.allCases, id: \.self) { dailyNotification($0) }
            footer(
                "The digest comes on days with something to do, the reminder Monday to Friday while the day's "
                    + "handover is empty. Set for this iPhone only.")
        } header: {
            SectionHeader(title: "Notifications", tone: .accent)
        }
    }

    /// The switch, and its time while it is on.
    @ViewBuilder private func dailyNotification(_ kind: DailyNotification) -> some View {
        let setting = settings.dailyNotification(kind)
        Toggle(
            kind.title,
            isOn: Binding(
                get: { setting.isOn },
                set: { on in
                    Task {
                        await settings.setDailyNotification(kind, on: on)
                        await loadNotifications()
                    }
                })
        )
        .tint(Color.theme.success)
        .disabled(notifications == .denied)
        .accessibilityIdentifier("settings.\(kind.rawValue)")
        .flatRow()
        if setting.isOn {
            DatePicker(
                "Time",
                selection: Binding(
                    get: { setting.time.pickerDate },
                    set: { date in
                        Task { await settings.setDailyNotificationTime(kind, LocalDateTime(date).timeOfDay) }
                    }),
                displayedComponents: .hourAndMinute
            )
            .disabled(notifications == .denied)
            .accessibilityLabel("\(kind.title) time")
            .accessibilityIdentifier("settings.\(kind.rawValue).time")
            .flatRow()
        }
    }

    private var notificationText: String {
        switch notifications {
        case .authorized, .provisional, .ephemeral: "Allowed"
        case .denied: "Off"
        case .notDetermined: "Not asked yet"
        default: "Checking…"
        }
    }

    private func loadNotifications() async {
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
