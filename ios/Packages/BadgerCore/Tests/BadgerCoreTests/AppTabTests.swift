import Testing

@testable import BadgerCore

struct AppTabTests {
    @Test func fourTabsPlusSearchInOrder() {
        #expect(AppTab.allCases.map(\.title) == ["Today", "Tasks", "Notes", "Settings", "Search"])
    }

    @Test func tabsHaveStableIdentifiersAndSymbols() {
        #expect(
            AppTab.allCases.map(\.accessibilityIdentifier) == [
                "tab.today", "tab.tasks", "tab.notes", "tab.settings", "tab.search",
            ])
        #expect(
            AppTab.allCases.map(\.systemImage) == [
                "sun.max", "checklist", "note.text", "gearshape", "magnifyingglass",
            ])
    }
}
