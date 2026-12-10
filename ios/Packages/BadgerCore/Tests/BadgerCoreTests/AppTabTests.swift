import Testing

@testable import BadgerCore

struct AppTabTests {
    @Test func tabsInOrder() {
        #expect(AppTab.allCases.map(\.title) == ["Today", "Tasks", "Settings"])
    }

    @Test func tabsHaveStableIdentifiersAndSymbols() {
        #expect(AppTab.allCases.map(\.accessibilityIdentifier) == ["tab.today", "tab.tasks", "tab.settings"])
        #expect(AppTab.allCases.map(\.systemImage) == ["sun.max", "checklist", "gearshape"])
    }
}
