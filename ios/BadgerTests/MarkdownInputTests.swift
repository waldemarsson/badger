import BadgerCore
import Testing
import UIKit

@testable import Badger

/// What only the real text view shows: cursor, undo steps and suggestions opening and closing.
@MainActor
struct MarkdownInputTests {
    private let input = MarkdownInput()
    private let view = MarkdownTextView(frame: CGRect(x: 0, y: 100, width: 300, height: 200))
    private let window: UIWindow
    private let today: LocalDate

    init() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(view)
        window.makeKeyAndVisible()
        today = try #require(LocalDate("2026-11-11"))
        input.linkTargets = NoteLinkTargets(titles: ["Weekly sync", "Plan"], ownTitle: "Me", tags: ["meeting"])
        input.attach(view)
        #expect(view.becomeFirstResponder())
    }

    /// UIKit groups everything in one run loop turn into one undo step; a person's taps are turns apart.
    private func nextTurn() async throws { try await Task.sleep(for: .milliseconds(50)) }

    private var suggested: [String] { input.completion?.suggestions.map(\.label) ?? [] }

    @Test func aKeyIsOneUndoStepAndKeepsTheCursor() async throws {
        defer { window.isHidden = true }
        var edits: [String] = []
        input.onEdit = { edits.append($0) }
        view.insertText("Åsa 🎉 ")
        try await nextTurn()
        input.press(.bold, today: today)
        try await nextTurn()
        view.insertText("fet")
        try await nextTurn()
        #expect(view.text == "Åsa 🎉 **fet**")
        #expect(edits.last == view.text)

        let undo = try #require(view.undoManager)
        undo.undo()
        #expect(view.text == "Åsa 🎉 ****")
        undo.undo()
        #expect(view.text == "Åsa 🎉 ")
        #expect(edits.last == view.text, "undo not reported")
        undo.redo()
        #expect(view.text == "Åsa 🎉 ****")
    }

    @Test func choosingReplacesTheLinkInOneUndoStep() async throws {
        defer { window.isHidden = true }
        view.insertText("a  b")
        view.selectedRange = NSRange(location: 2, length: 0)
        input.press(.wikilink, today: today)
        #expect(suggested == ["Plan", "Weekly sync"])
        view.insertText("we")
        try await nextTurn()
        #expect(suggested == ["Weekly sync", "Create “we”"])
        input.choose(.note(title: "Weekly sync"))
        #expect(view.text == "a [[Weekly sync]] b")
        #expect(view.selectedRange == NSRange(location: 17, length: 0))
        #expect(input.completion == nil)
        try #require(view.undoManager).undo()
        #expect(view.text == "a [[we]] b")
    }

    @Test func tagsOpenFromTheKeyAndCloseOnceChosen() {
        defer { window.isHidden = true }
        view.insertText("#")
        #expect(input.completion == nil)
        view.insertText("\n")
        input.press(.tag, today: today)
        #expect(suggested == ["#meeting"])
        view.insertText("zz")
        #expect(input.completion == nil)
        view.deleteBackward()
        view.deleteBackward()
        view.insertText("m")
        input.choose(.tag("meeting"))
        #expect(view.text == "#\n#meeting")
        #expect(input.completion == nil)
        // Only typing opens the list again, not the cursor passing by.
        view.selectedRange = NSRange(location: 0, length: 0)
        view.selectedRange = NSRange(location: 10, length: 0)
        #expect(input.completion == nil)
    }

    @Test func outsideChangesKeepTheCursorAndDropUndo() {
        defer { window.isHidden = true }
        view.insertText("one two #m")
        #expect(suggested == ["#meeting"])
        input.replaceAll(with: "one")
        #expect(view.selectedRange == NSRange(location: 3, length: 0))
        #expect(input.completion == nil)
        #expect(view.undoManager?.canUndo == false)
    }
}
