/// The app's top-level tabs: four plus Search, forever (`docs/ios-design/DESIGN-CONTRACT.md` §1).
/// A new feature becomes a row in More, never a fifth tab.
public enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case today, tasks, notes, more, search

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: "Today"
        case .tasks: "Tasks"
        case .notes: "Notes"
        case .more: "More"
        case .search: "Search"
        }
    }

    /// SF Symbol name.
    public var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .tasks: "checklist"
        case .notes: "note.text"
        case .more: "ellipsis.circle"
        case .search: "magnifyingglass"
        }
    }

    /// Stable handle for XCUITests; never localized.
    public var accessibilityIdentifier: String { "tab.\(rawValue)" }
}
