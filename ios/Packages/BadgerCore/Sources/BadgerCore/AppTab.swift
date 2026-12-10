/// The app's top-level tabs. Placeholder content until SWF-37.
public enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case today, tasks, settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: "Today"
        case .tasks: "Tasks"
        case .settings: "Settings"
        }
    }

    /// SF Symbol name.
    public var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .tasks: "checklist"
        case .settings: "gearshape"
        }
    }

    /// Stable handle for XCUITests; never localized.
    public var accessibilityIdentifier: String { "tab.\(rawValue)" }
}
