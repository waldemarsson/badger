import XCTest

/// Opt-in screenshots of every tab in Light and Dark (`-testPlan BadgerScreenshots`).
final class VisualEvidenceUITests: ScreenshotUITestCase {
    func testTabsInLightAndDark() {
        // A launch argument, not XCUIDevice.appearance: the iOS 27.2 simulator applies a system
        // appearance change only after a reboot.
        for appearance in ["light", "dark"] {
            let app = launch(extraArguments: ["-badger-appearance", appearance])
            for tab in ["today", "tasks", "settings"] {
                open(app, tab: tab)
                shot(app, "\(appearance)-\(tab)")
            }
            app.terminate()
        }
    }
}
