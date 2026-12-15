import Testing

@testable import BadgerCore

struct AppTabTests {
    @Test func fourTabsPlusSearchInOrder() {
        #expect(AppTab.allCases.map(\.title) == ["Today", "Tasks", "Notes", "More", "Search"])
    }

    @Test func tabsHaveStableIdentifiersAndSymbols() {
        #expect(
            AppTab.allCases.map(\.accessibilityIdentifier) == [
                "tab.today", "tab.tasks", "tab.notes", "tab.more", "tab.search",
            ])
        #expect(
            AppTab.allCases.map(\.systemImage) == [
                "sun.max", "checklist", "note.text", "ellipsis.circle", "magnifyingglass",
            ])
    }
}
