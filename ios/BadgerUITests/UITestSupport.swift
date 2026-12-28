import UIKit
import XCTest

/// Base class for Badger XCUITests. No network, no iCloud, fresh local state on every launch.
///
/// Keep this target small: logic and view models are tested in `BadgerCore` with `swift test`.
/// See `AGENTS.md` (iOS) for the UI test charter and budget.
@MainActor
class LocalUITestCase: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// How long to wait for the app to react. Waits end as soon as the condition holds; this only has
    /// to cover the CI runner, where one query can take 5–8 s (and a `descendants(matching: .any)`
    /// query up to 20 s, so absence checks use typed queries).
    static let patience: TimeInterval = 40

    /// Wednesday 11 November 2026, 10:00 in Auckland: the clock every seeded launch runs on.
    static let now = "2026-11-11T10:00:00+13:00"

    /// - Parameters:
    ///   - sync: keep iCloud Sync available, to show the simulator's real (no account) state.
    ///   - reset: `false` keeps what an earlier launch saved.
    func launch(extraArguments: [String] = [], sync: Bool = false, reset: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        // Debug-only: no animations, no sync (test simulators have no iCloud account), clean store.
        app.launchArguments.append("-badger-ui-test")
        if reset { app.launchArguments.append("-badger-reset-store") }
        if !sync { app.launchArguments.append("-badger-disable-sync") }
        app.launchArguments += extraArguments
        // The test plans' TZ reaches the test runner, not the app: dates must match `now`'s day.
        app.launchEnvironment["TZ"] = "Pacific/Auckland"
        // XCTest answers element queries on the app's main thread and logs every attribute it reads.
        // xcodebuild has the app copy its log to stderr (tens of MB per run), and on a busy CI runner
        // that write blocked, so single queries hung for up to two minutes. The log itself is kept.
        app.launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
        app.launch()
        return app
    }

    /// The sample data on the fixed clock: every Today and Tasks state.
    func launchSample(extraArguments: [String] = [], sync: Bool = false) -> XCUIApplication {
        launch(extraArguments: ["-badger-seed-sample", "-badger-now", Self.now] + extraArguments, sync: sync)
    }

    /// Any element by accessibility identifier (lists, forms and rows have different types).
    func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Taps a word of a quick-add field whose text isn't scrolled: UI tests can't address part of a
    /// field, so the word is found by measuring the text in front of it in the field's font.
    func tap(_ word: String, after lead: String, in field: XCUIElement) {
        let font = UIFont.preferredFont(forTextStyle: .callout)
        let width = { (text: String) in (text as NSString).size(withAttributes: [.font: font]).width }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: width(lead) + width(word) / 2, dy: 0))
            .tap()
    }

    /// Attaches a screenshot for review. CI skips these (`TEST_RUNNER_BADGER_SKIP_SCREENSHOTS=1`):
    /// nobody reads them there, and they slow the result bundle. Failure screenshots are still taken.
    func shot(_ app: XCUIApplication, _ name: String) {
        if ProcessInfo.processInfo.environment["BADGER_SKIP_SCREENSHOTS"] == "1" { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A multi-line text field shows up as a text view or a text field depending on the OS.
    func textInput(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ AND (elementType == %d OR elementType == %d)", identifier,
                XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.textField.rawValue)
        ).firstMatch
    }

    /// Shakes the simulator, as its Device menu does.
    func shake() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.apple.UIKit.SimulatorShake" as CFString), nil, nil, true)
    }

    /// The first undo on a new simulator (CI's) waits behind iOS's tip about the undo gesture.
    func dismissUndoTip(_ app: XCUIApplication) {
        let ok = app.buttons["OK"]
        if ok.waitForExistence(timeout: 3) { ok.tap() }
    }

    /// Swipes the screen up until `element` is on screen (lists build rows lazily).
    func scroll(_ app: XCUIApplication, to element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Clear of the bottom edge too: the Quick Add FAB, tab bar, and sheet edges swallow taps there.
        let top = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY + 8 : 120
        let bottom = app.frame.maxY - 160
        for _ in 0..<6
        where !(element.exists && element.isHittable && element.frame.minY >= top && element.frame.maxY < bottom) {
            if element.exists && element.frame.minY < top {
                let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app
                list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                    .press(
                        forDuration: 0.05,
                        thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)))
            } else if element.exists && element.frame.maxY >= bottom && element.frame.minY < app.frame.maxY {
                // Element is partially visible near the bottom: nudge gently instead of flinging it past the top.
                let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app
                list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                    .press(
                        forDuration: 0.05,
                        thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(element.isHittable, "\(element) never came on screen", file: file, line: line)
    }

    /// Waits (with `patience`) for `element` to exist. Looks right away first, here and in `wait`:
    /// XCTest's own waits sleep a second before their first look.
    func appears(_ element: XCUIElement) -> Bool {
        element.exists || element.waitForExistence(timeout: Self.patience)
    }

    func waitFor(_ element: XCUIElement, value: String, timeout: TimeInterval = patience) -> Bool {
        wait(NSPredicate(format: "value == %@", value), element, timeout)
    }

    func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval = patience) -> Bool {
        wait(NSPredicate(format: "label == %@", label), element, timeout)
    }

    /// Waits for something that is on screen now to go away (not a `waitForExistence` on absence).
    func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval = patience) -> Bool {
        wait(NSPredicate(format: "exists == false"), element, timeout)
    }

    /// Waits for `element` to look as it did in `png`, an earlier screenshot of it.
    func waitFor(_ element: XCUIElement, toLookLike png: Data, timeout: TimeInterval = patience) -> Bool {
        wait(NSPredicate { _, _ in element.screenshot().pngRepresentation == png }, element, timeout)
    }

    private func wait(_ predicate: NSPredicate, _ element: XCUIElement, _ timeout: TimeInterval) -> Bool {
        if predicate.evaluate(with: element) { return true }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Long-presses the first word of a calc row, then drags the selection's end handle to the end of
    /// `last`: iOS keeps the selection a line above the finger. By position, because the rows are the
    /// elements, not their selectable text.
    func selectCalc(_ app: XCUIApplication, from first: XCUIElement, to last: XCUIElement) {
        first.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 18, dy: 12)).press(forDuration: 1)
        let handle = app.otherElements["com.apple.text.grabber.trailing"]
        XCTAssertTrue(appears(handle), "long press selected nothing")
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.2, thenDragTo: last.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 2)),
            withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    /// A tab bar button, by its label: on some launches SwiftUI leaves the tabs' identifiers out.
    func tab(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.tabBars.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Selects a tab (`today`, `tasks`, …) and waits for its screen.
    func open(_ app: XCUIApplication, tab name: String) {
        let button = tab(app, name.capitalized)
        XCTAssertTrue(appears(button), "no \(name) tab")
        button.tap()
        XCTAssertTrue(appears(element(app, "screen.\(name)")), "no \(name) content")
    }

    /// A tree row (a `NavigationLink` note or a folder button).
    func row(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.buttons[identifier]
    }

    /// Long-presses `row` and picks `item` from its context menu.
    func menu(_ app: XCUIApplication, _ row: XCUIElement, _ item: String) {
        row.press(forDuration: 1.2)
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(appears(button), "no \(item) in the context menu")
        button.tap()
    }

    /// A short right drag on a list row to reveal its leading swipe action without triggering full swipe.
    func revealLeadingSwipe(_ row: XCUIElement) {
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
    }

    func wait(for element: XCUIElement, contains text: String) -> Bool {
        wait(NSPredicate(format: "value CONTAINS %@", text), element, Self.patience)
    }

    func wait(forLabel element: XCUIElement, contains text: String) -> Bool {
        wait(NSPredicate(format: "label CONTAINS %@", text), element, Self.patience)
    }

    /// The pushed screen's back button.
    func goBack(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }
}

/// Base class for opt-in screenshot suites. They run only under `BadgerScreenshots.xctestplan`,
/// which sets `BADGER_SCREENSHOT_RUN=1`; anywhere else they skip themselves, so a new screenshot class
/// that nobody adds to `BadgerFull`'s `skippedTests` still never runs in CI.
@MainActor
class ScreenshotUITestCase: LocalUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["BADGER_SCREENSHOT_RUN"] == "1",
            "Screenshot suite: run with -testPlan BadgerScreenshots"
        )
    }
}

extension XCUIElement {
    /// Replaces a text field's text: focuses it with the cursor at the end, deletes, types.
    func clearAndType(_ text: String) {
        coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        let current = value as? String ?? ""
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
    }
}
