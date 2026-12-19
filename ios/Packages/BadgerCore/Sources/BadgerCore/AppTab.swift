/// The app's top-level tabs: Today, Tasks, Notes, Settings and Search.
public enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case today, tasks, notes, settings, search

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: "Today"
        case .tasks: "Tasks"
        case .notes: "Notes"
        case .settings: "Settings"
        case .search: "Search"
        }
    }

    /// SF Symbol name.
    public var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .tasks: "checklist"
        case .notes: "note.text"
        case .settings: "gearshape"
        case .search: "magnifyingglass"
        }
    }

    /// Stable handle for XCUITests; never localized.
    public var accessibilityIdentifier: String { "tab.\(rawValue)" }
}
