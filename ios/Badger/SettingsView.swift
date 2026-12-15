import BadgerCore
import SwiftUI
import UIKit
import UserNotifications

/// Settings: appearance, the daily hours target, iCloud Sync and notification permission.
struct SettingsView: View {
    @Bindable var settings: SettingsViewModel
    let refresh: () async -> Void
    @State private var notifications: UNAuthorizationStatus?
    @FocusState private var targetFocused: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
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
                }
                dailyTarget
                cloudSync
                notificationSection
            }
            .accessibilityIdentifier("screen.settings")
            .navigationTitle("Settings")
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
            .onChange(of: targetFocused) { _, focused in
                if !focused { Task { await settings.commitDailyTarget() } }
            }
            ErrorText(message: settings.dailyTargetError, identifier: "settings.dailyTargetError")
        } header: {
            Text("Daily hours target")
        } footer: {
            Text("0–24 hours; 0 turns the target off.")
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
            .accessibilityIdentifier("settings.syncToggle")
            LabeledContent("Status") {
                Text(settings.syncLabel)
                    .font(.subheadline.bold())
                    .foregroundStyle(statusColor)
                    .accessibilityIdentifier("settings.syncStatus")
            }
            if let last = settings.syncStatus.lastSyncAt, let date = try? Date(last, strategy: .iso8601) {
                LabeledContent("Last synced", value: date.formatted(date: .abbreviated, time: .shortened))
            }
            if let problem = settings.syncProblem ?? settings.syncStatus.error {
                Label(problem, systemImage: "exclamationmark.icloud")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("settings.syncProblem")
            }
            Button("Sync now") { Task { await settings.syncNow() } }
                .disabled(!settings.syncStatus.enabled || settings.syncStatus.syncing)
                .accessibilityIdentifier("settings.syncNow")
        } header: {
            Text("iCloud Sync")
        } footer: {
            Text("Syncs tasks, handovers and settings with Badger on your Mac.")
        }
    }

    private var statusColor: Color {
        switch settings.syncLabel {
        case "Synced": .green
        case "Needs attention": .orange
        default: .secondary
        }
    }

    private var notificationSection: some View {
        Section("Notifications") {
            LabeledContent("Reminders") {
                Text(notificationText).accessibilityIdentifier("settings.notificationStatus")
            }
            switch notifications {
            case .notDetermined:
                Button("Allow notifications") {
                    Task {
                        _ = try? await UserNotificationCenterClient().requestAuthorization()
                        await loadNotifications()
                        await refresh()
                    }
                }
                .accessibilityIdentifier("settings.allowNotifications")
            case .denied:
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                .accessibilityIdentifier("settings.openNotificationSettings")
            default:
                EmptyView()
            }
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
