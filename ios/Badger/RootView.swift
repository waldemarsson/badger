import BadgerCore
import SwiftUI

/// Placeholder tab shell; SWF-37 replaces each tab's content.
struct RootView: View {
    @State private var selection = AppTab.today

    var body: some View {
        TabView(selection: $selection) {
            ForEach(AppTab.allCases) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab) {
                    PlaceholderView(tab: tab)
                }
                .accessibilityIdentifier(tab.accessibilityIdentifier)
            }
        }
    }
}

private struct PlaceholderView: View {
    let tab: AppTab

    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                tab.title,
                systemImage: tab.systemImage,
                description: Text("Coming soon")
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("placeholder.\(tab.rawValue)")
            .navigationTitle(tab.title)
        }
    }
}

#Preview {
    RootView()
}
