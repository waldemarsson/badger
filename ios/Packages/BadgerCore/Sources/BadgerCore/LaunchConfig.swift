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
    /// `-badger-appearance light|dark`: force a color scheme for screenshots. `nil` follows the system.
    public var appearance: Appearance?
    /// Arguments that were recognized but unusable, for the app to log. Never fatal.
    public var problems: [String] = []

    public enum Appearance: String, Sendable {
        case light, dark
    }

    public init() {}

    /// Parses `ProcessInfo.processInfo.arguments`. Unknown arguments are ignored; an unusable value
    /// for `-badger-now` or `-badger-appearance` is skipped and recorded in `problems`.
    public static func parse(_ arguments: [String]) -> LaunchConfig {
        var config = LaunchConfig()
        var index = arguments.startIndex

        /// The value after the flag at `index`, consuming it. A following `-badger-*` flag is not a
        /// value: it is left to be parsed on its own.
        func value(for flag: String) -> String? {
            let next = arguments.index(after: index)
            guard next < arguments.endIndex, !arguments[next].hasPrefix("-badger-") else {
                config.problems.append("\(flag) needs a value; ignored")
                return nil
            }
            index = next
            return arguments[next]
        }

        while index < arguments.endIndex {
            let flag = arguments[index]
            switch flag {
            case "-badger-ui-test": config.isUITest = true
            case "-badger-disable-sync": config.disableSync = true
            case "-badger-reset-store": config.resetStore = true
            case "-badger-now":
                guard let raw = value(for: flag) else { break }
                if let date = try? Date.ISO8601FormatStyle().parse(raw) {
                    config.now = date
                } else {
                    config.problems.append("\(flag) '\(raw)' is not ISO 8601; using the real clock")
                }
            case "-badger-appearance":
                guard let raw = value(for: flag) else { break }
                if let appearance = Appearance(rawValue: raw) {
                    config.appearance = appearance
                } else {
                    config.problems.append("\(flag) '\(raw)' is not light or dark; following the system")
                }
            default: break
            }
            index = arguments.index(after: index)
        }
        return config
    }
}
