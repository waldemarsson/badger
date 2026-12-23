import BadgerCore
import Testing
import UIKit

@testable import Badger

/// The parts of the quick-add field UI tests can't reach: VoiceOver actions and composed text.
@MainActor
struct PhraseFieldTests {
    /// A focused field on screen, on Tuesday 22 December 2026.
    private func field() throws -> (PhraseTextField, UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let field = PhraseTextField(frame: CGRect(x: 0, y: 100, width: 300, height: 44))
        field.now = try #require(LocalDateTime("2026-12-22T10:00"))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(field)
        window.makeKeyAndVisible()
        #expect(field.becomeFirstResponder())
        return (field, window)
    }

    @Test func eachPhraseHasAVoiceOverActionThatKeepsItAsText() throws {
        let (field, window) = try field()
        defer { window.isHidden = true }
        var edits: [String] = []
        field.onEdit = { edits.append($0) }
        field.text = "handla 27e 15.00"
        field.refresh()

        let actions = try #require(field.accessibilityCustomActions)
        #expect(actions.map(\.name) == ["Keep “27e” as text", "Keep “15.00” as text"])
        #expect(field.highlightedRanges == [7..<10, 11..<16])

        let keep = try #require(actions.first)
        #expect(keep.actionHandler?(keep) == true)
        #expect(field.text == "handla \"27e\" 15.00")
        #expect(edits == ["handla \"27e\" 15.00"])
        #expect(field.accessibilityCustomActions?.map(\.name) == ["Keep “15.00” as text"])
        #expect(field.highlightedRanges == [13..<18])
        let cursor = try #require(field.selectedTextRange)
        #expect(cursor.isEmpty)
        #expect(field.offset(from: field.beginningOfDocument, to: cursor.start) == 12)

        // The action is stale now; performing it again must not quote something else.
        #expect(keep.actionHandler?(keep) == false)
        #expect(field.text == "handla \"27e\" 15.00")
    }

    @Test func composedTextIsLeftAloneUntilItIsCommitted() throws {
        let (field, window) = try field()
        defer { window.isHidden = true }
        field.setMarkedText("friday", selectedRange: NSRange(location: 6, length: 0))
        field.refresh()
        #expect(field.markedTextRange != nil)
        #expect(field.highlightedRanges.isEmpty)

        field.unmarkText()
        field.refresh()
        #expect(field.highlightedRanges == [0..<6])
    }

    /// UIKit takes pending keystrokes inside the `attributedText` setter, then writes its argument.
    @Test func keystrokesTakenWhileRestylingSurvive() throws {
        let (field, window) = try field()
        defer { window.isHidden = true }
        var edits: [String] = []
        field.onEdit = { edits.append($0) }
        field.text = "Call friday"
        var typed = false
        let restyle = field.observe(\.attributedText, options: .prior) { field, _ in
            MainActor.assumeIsolated {
                guard !typed else { return }
                typed = true
                field.insertText(" 15.00")
            }
        }
        defer { restyle.invalidate() }

        field.refresh()

        #expect(typed)
        #expect(field.text == "Call friday 15.00")
        #expect(edits.last == "Call friday 15.00")
        #expect(field.highlightedRanges == [5..<11, 12..<17])
        let cursor = try #require(field.selectedTextRange)
        #expect(field.offset(from: field.beginningOfDocument, to: cursor.start) == 17)
    }
}
