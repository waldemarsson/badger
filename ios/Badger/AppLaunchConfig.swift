#if DEBUG
    import BadgerCore
    import Foundation
    import SwiftUI
    import UIKit
    import os

    /// Applies the Debug-only `-badger-*` launch arguments (parsed and tested in `BadgerCore`).
    /// Release builds compile this out, so the arguments do nothing there.
    enum AppLaunchConfig {
        static let current = LaunchConfig.parse(ProcessInfo.processInfo.arguments)

        /// `-badger-appearance`: screenshot runs force each scheme, because some simulator runtimes
        /// only apply a system appearance change after a reboot. `nil` follows the system.
        static var colorScheme: ColorScheme? {
            switch current.appearance {
            case .light: .light
            case .dark: .dark
            case nil: nil
            }
        }

        static func apply() {
            let logger = Logger(subsystem: "io.github.narvallabs.badger.ios", category: "launch")
            for problem in current.problems {
                logger.debug("\(problem, privacy: .public)")
            }
            if current.isUITest {
                UIView.setAnimationsEnabled(false)
            }
            // `AppStore.live` deletes the database itself; this clears the rest of the local state.
            if current.resetStore, let domain = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: domain)
            }
        }
    }
#endif
