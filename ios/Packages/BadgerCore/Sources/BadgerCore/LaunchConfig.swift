import Foundation

/// Debug launch arguments (`-badger-*`) that UI tests and screenshot runs pass to the app.
///
/// Parsing lives here, not in the app, so it is tested by `swift test` without a simulator. The app
/// only applies the result, and only in Debug builds.
public struct LaunchConfig: Equatable, Sendable {
    /// `-badger-ui-test`: disable animations so XCUITests don't wait on them.
    public var isUITest = false
    /// `-badger-now <ISO8601>`: a fixed clock. `nil` means the real clock.
    public var now: Date?
    /// `-badger-disable-sync`: no iCloud sync (test simulators have no account).
    public var disableSync = false
    /// `-badger-reset-store`: start from empty local state.
    public var resetStore = false
    /// Arguments that were recognized but unusable, for the app to log. Never fatal.
    public var problems: [String] = []

    public init() {}

    /// Parses `ProcessInfo.processInfo.arguments`. Unknown arguments are ignored; an unusable
    /// `-badger-now` value is skipped and recorded in `problems`, so the real clock is used.
    public static func parse(_ arguments: [String]) -> LaunchConfig {
        var config = LaunchConfig()
        var index = arguments.startIndex
        while index < arguments.endIndex {
            switch arguments[index] {
            case "-badger-ui-test": config.isUITest = true
            case "-badger-disable-sync": config.disableSync = true
            case "-badger-reset-store": config.resetStore = true
            case "-badger-now":
                let next = arguments.index(after: index)
                // A following flag is not a value: leave it to be parsed on its own.
                guard next < arguments.endIndex, !arguments[next].hasPrefix("-badger-") else {
                    config.problems.append("-badger-now needs an ISO 8601 value; using the real clock")
                    break
                }
                index = next
                if let date = try? Date.ISO8601FormatStyle().parse(arguments[next]) {
                    config.now = date
                } else {
                    config.problems.append("-badger-now '\(arguments[next])' is not ISO 8601; using the real clock")
                }
            default: break
            }
            index = arguments.index(after: index)
        }
        return config
    }
}
