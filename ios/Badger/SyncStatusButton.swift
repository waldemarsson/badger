import BadgerCore
import SwiftUI

/// The iCloud Sync icon at the top right of Today, Tasks and Notes (DESIGN-CONTRACT §3 "Sync
/// status"). Absent while sync is off.
struct SyncStatusToolbarItem: ToolbarContent {
    let settings: SettingsViewModel?

    var body: some ToolbarContent {
        if let settings, settings.syncStatus.enabled {
            ToolbarItem(placement: .topBarTrailing) {
                SyncStatusButton(settings: settings)
            }
        }
    }
}

private struct SyncStatusButton: View {
    let settings: SettingsViewModel
    @Environment(AppNavigator.self) private var nav
    @State private var showDetails = false

    var body: some View {
        let status = settings.syncStatus
        Button {
            showDetails = true
        } label: {
            Image(systemName: symbol(status.state))
                .foregroundStyle(tone(status.state).color)
                .minimumHitTarget()
        }
        .accessibilityLabel(status.indicatorLabel)
        .accessibilityIdentifier("sync.indicator")
        .popover(isPresented: $showDetails) {
            details.presentationCompactAdaptation(.popover)
        }
    }

    private var details: some View {
        let status = settings.syncStatus
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(status.label)
                    .font(.theme.headline)
                    .foregroundStyle(Color.theme.ink)
                    .accessibilityIdentifier("sync.title")
                Text(settings.lastSyncedText)
                    .accessibilityIdentifier("sync.lastSynced")
                if let pending = status.pendingText {
                    Text(pending).accessibilityIdentifier("sync.pending")
                }
            }
            if status.state == .offline {
                Text(CloudSyncStatus.offlineNote).accessibilityIdentifier("sync.offlineNote")
            } else if status.state == .attention, let error = status.error {
                Text(error)
                    .foregroundStyle(Color.theme.warning)
                    .lineLimit(3)
                    .accessibilityIdentifier("sync.error")
            }
            HStack(spacing: Spacing.sm) {
                Button("Sync now") {
                    Task { await settings.syncNow() }
                }
                .disabled(status.syncing)
                .accessibilityIdentifier("sync.syncNow")
                Button("Open Settings") {
                    showDetails = false
                    nav.selection = .settings
                }
                .accessibilityIdentifier("sync.openSettings")
            }
            .buttonStyle(.compactBordered)
        }
        .font(.theme.subhead)
        .foregroundStyle(Color.theme.ink2)
        // Wrap to the popover's width instead of truncating.
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 260, alignment: .leading)
        .padding(Spacing.md)
    }

    /// States differ by shape, not only colour.
    private func symbol(_ state: CloudSyncStatus.State) -> String {
        switch state {
        case .synced: "checkmark.icloud"
        case .waiting: "icloud.and.arrow.up"
        case .offline: "icloud.slash"
        case .attention: "exclamationmark.icloud"
        case .off, .first: "icloud"
        }
    }

    private func tone(_ state: CloudSyncStatus.State) -> Tone {
        switch state {
        case .waiting: .accent
        case .attention: .warning
        case .off, .synced, .offline, .first: .muted
        }
    }
}
