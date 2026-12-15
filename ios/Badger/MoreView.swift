import BadgerCore
import SwiftUI

/// More: Settings first, then the roadmap features that will live here (never as new tabs).
struct MoreView: View {
    let settings: SettingsViewModel
    let refresh: () async -> Void

    private static let roadmap = [
        ("clock", "Timesheet", "Log hours against customers"),
        ("chart.bar", "Reports", "Weekly and monthly hours, tasks and notes"),
        ("airplane", "Travel", "Trips and travel days"),
        ("sparkle.magnifyingglass", "Semantic search", "Related notes, on device"),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        SettingsView(settings: settings, refresh: refresh)
                    } label: {
                        hubRow("gearshape", "Settings", "Appearance, hours target, iCloud Sync", tone: .accent)
                    }
                    .flatRow()
                    .accessibilityIdentifier("more.settings")
                }
                Section {
                    ForEach(Self.roadmap, id: \.1) { icon, title, detail in
                        HStack {
                            hubRow(icon, title, detail, tone: .muted)
                            Text("Coming later")
                                .font(.theme.caption)
                                .foregroundStyle(Color.theme.ink3)
                        }
                        .flatRow()
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("more.roadmap.\(title)")
                    }
                } header: {
                    SectionHeader(title: "Roadmap", tone: .muted)
                }
            }
            .flatList()
            .accessibilityIdentifier("screen.more")
            .navigationTitle("More")
            .toolbarTitleDisplayMode(.inlineLarge)
        }
    }

    private func hubRow(_ icon: String, _ title: String, _ detail: String, tone: Tone) -> some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .foregroundStyle(tone.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.theme.body)
                    .foregroundStyle(tone == .muted ? Color.theme.ink2 : Color.theme.ink)
                Text(detail)
                    .font(.theme.footnote)
                    .foregroundStyle(Color.theme.ink2)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Notes and Search until Stage 3 (SWF-38) builds them: a themed empty state, no dead controls.
struct ComingSoonView: View {
    let tab: AppTab
    let title: String
    let message: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label {
                    Text(title).font(.theme.headline).foregroundStyle(Color.theme.ink)
                } icon: {
                    Image(systemName: tab.systemImage).font(.system(size: 34)).foregroundStyle(Color.theme.ink3)
                }
            } description: {
                Text(message).font(.theme.subhead).foregroundStyle(Color.theme.ink2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.theme.bg)
            .accessibilityIdentifier("screen.\(tab.rawValue)")
            .navigationTitle(tab.title)
            .toolbarTitleDisplayMode(.inlineLarge)
        }
    }
}
