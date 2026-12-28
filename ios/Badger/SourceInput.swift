import BadgerCore
import UIKit

/// Keeps the cursor on screen when the keyboard or the suggestions take room from the text.
final class SourceTextView: UITextView {
    private var lastHeight: CGFloat = 0
    private let undoResponder = UndoResponder()

    /// Lets shake and three-finger undo reach this view without opening the keyboard: they go to
    /// what has focus, and without focus there is no undo.
    func focusForUndo() {
        if isFirstResponder { return }
        addSubview(undoResponder)
        undoResponder.becomeFirstResponder()
    }

    /// Has the `undoManager` of the view it is in, as every responder.
    private final class UndoResponder: UIView {
        override var canBecomeFirstResponder: Bool { true }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        defer { lastHeight = bounds.height }
        if bounds.height < lastHeight, isFirstResponder { scrollRangeToVisible(selectedRange) }
    }
}

/// Carries edits between a source editor's text view and its note. A `UITextView`, because setting
/// the text and selection of SwiftUI's `TextEditor` misplaces the cursor and ends its undo history.
class SourceInput: NSObject, UITextViewDelegate {
    var onEdit: (String) -> Void = { _ in }
    private(set) weak var view: SourceTextView?
    /// The view's text, copied once per edit: comparing or reading `UITextView.text` itself takes
    /// longer than a frame in a long note.
    private(set) var text = ""
    /// The text view reports the new text before its cursor is set.
    private(set) var isApplying = false

    func attach(_ view: SourceTextView) {
        self.view = view
        view.delegate = self
        text = view.text
    }

    /// Shows the note's `text` if it changed outside the editor.
    func update(to text: String) {
        // Replacing text that is still being composed would drop the composition.
        if view?.markedTextRange == nil, self.text != text { replaceAll(with: text) }
    }

    /// Shows text that changed outside the editor (sync, another note); undo can't cross that.
    func replaceAll(with text: String) {
        guard let view else { return }
        let cursor = min(view.selectedRange.location, text.utf16.count)
        self.text = text
        view.text = text
        view.selectedRange = NSRange(location: cursor, length: 0)
        view.undoManager?.removeAllActions()
    }

    /// Replaces the whole text in one undo step, which works without the keyboard open. Not with
    /// `UITextView.replace`: without focus that makes straight quotes curly, whatever `smartQuotesType` says.
    func edit(to text: String) {
        guard let view, self.text != text else { return }
        view.unmarkText()
        let old = self.text
        view.undoManager?.registerUndo(withTarget: self) { $0.edit(to: old) }
        let cursor = min(view.selectedRange.location, text.utf16.count)
        view.textStorage.setAttributedString(NSAttributedString(string: text, attributes: view.typingAttributes))
        view.selectedRange = NSRange(location: cursor, length: 0)
        textViewDidChange(view)
        view.focusForUndo()
    }

    /// As if typed: one undo step.
    func apply(_ edit: SourceEdit, to view: UITextView) {
        guard let start = view.position(from: view.beginningOfDocument, offset: edit.range.lowerBound),
            let end = view.position(from: start, offset: edit.range.count),
            let range = view.textRange(from: start, to: end)
        else { return }
        isApplying = true
        view.replace(range, withText: edit.replacement)
        view.selectedRange = NSRange(edit.selection)
        isApplying = false
        view.scrollRangeToVisible(view.selectedRange)
        textViewDidChange(view)
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isApplying else { return }
        let source = textView.text as NSString
        // Ten times faster than `makeContiguousUTF8()` on the text view's string.
        var units = [unichar](repeating: 0, count: source.length)
        source.getCharacters(&units, range: NSRange(location: 0, length: source.length))
        text = String(decoding: units, as: UTF16.self)
        onEdit(text)
    }
}
