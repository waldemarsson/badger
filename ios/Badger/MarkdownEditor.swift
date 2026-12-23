import BadgerCore
import SwiftUI
import UIKit

/// Markdown source with formatting keys above the keyboard and, while a `#tag` or `[[link]]` is being
/// typed, a row of suggestions above those. What the keys and suggestions do is in `BadgerCore`
/// (`FormattingKey`, `NoteCompletion`).
struct MarkdownEditor: View {
    @Binding var text: String
    let linkTargets: NoteLinkTargets
    let today: () -> LocalDate
    let identifier: String
    @State private var input = MarkdownInput()

    var body: some View {
        VStack(spacing: 0) {
            MarkdownSourceView(text: $text, linkTargets: linkTargets, identifier: identifier, input: input)
                .padding(.horizontal, Spacing.rowX - 5)
            if input.isFocused {
                if let completion = input.completion { suggestions(completion) }
                keys
            }
        }
    }

    private func suggestions(_ completion: NoteCompletion) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.sm) {
                ForEach(completion.suggestions, id: \.self) { suggestion in
                    Button(Self.shortened(suggestion.label)) { input.choose(suggestion) }
                        .buttonStyle(.compactBordered)
                        .accessibilityLabel(suggestion.label)
                        .accessibilityIdentifier("suggestion.\(suggestion.label)")
                }
            }
            .padding(.horizontal, Spacing.rowX)
        }
        // New suggestions start at the best match again.
        .id(completion.suggestions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
        .accessibilityIdentifier("keyboard.suggestions")
    }

    /// A title can have 200 characters; the next suggestions should stay in reach.
    private static func shortened(_ label: String) -> String {
        label.count > 40 ? label.prefix(39) + "…" : label
    }

    private var keys: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(FormattingKey.allCases, id: \.self) { key in
                        Button {
                            input.press(key, today: today())
                        } label: {
                            key.glyph.padding(.horizontal, Spacing.xs).minimumHitTarget()
                        }
                        .accessibilityLabel(key.label)
                        .accessibilityIdentifier("keyboard.\(key.rawValue)")
                    }
                }
            }
            Button {
                input.hideKeyboard()
            } label: {
                Image(systemName: "keyboard.chevron.compact.down").minimumHitTarget()
            }
            .accessibilityLabel("Hide keyboard")
            .accessibilityIdentifier("keyboard.hide")
        }
        .font(.theme.body)
        .buttonStyle(.plain)
        .foregroundStyle(Color.theme.accent)
        .padding(.horizontal, Spacing.sm)
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, Spacing.md)
        .padding(.bottom, Spacing.sm)
    }
}

extension FormattingKey {
    fileprivate var label: String {
        switch self {
        case .checkbox: "Checkbox"
        case .tag: "Tag"
        case .wikilink: "Wikilink"
        case .code: "Code block"
        case .bold: "Bold"
        case .italic: "Italic"
        case .heading: "Heading"
        case .list: "Bullet list"
        case .quote: "Quote"
        case .calc: "Calc block"
        case .date: "Today's date"
        }
    }

    @ViewBuilder fileprivate var glyph: some View {
        switch self {
        case .checkbox: Text("- [ ]").monospaced()
        case .tag: Text("#").monospaced()
        case .wikilink: Text("[[").monospaced()
        case .code: Text("{ }").monospaced()
        case .bold: Text("B").bold().monospaced()
        case .italic: Text("I").italic().monospaced()
        case .heading: Text("H").monospaced()
        case .list: Image(systemName: "list.bullet")
        case .quote: Image(systemName: "text.quote")
        case .calc: Image(systemName: "function")
        case .date: Image(systemName: "calendar")
        }
    }
}

/// The text view behind `MarkdownEditor`: a `UITextView`, because setting the text and selection of
/// SwiftUI's `TextEditor` misplaces the cursor and ends its undo history.
private struct MarkdownSourceView: UIViewRepresentable {
    @Binding var text: String
    let linkTargets: NoteLinkTargets
    let identifier: String
    let input: MarkdownInput

    func makeUIView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView()
        view.font = .preferredFont(forTextStyle: .callout)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = UIColor(named: "ink")
        view.tintColor = UIColor(named: "accent")
        view.backgroundColor = .clear
        view.keyboardDismissMode = .interactive
        view.accessibilityIdentifier = identifier
        view.text = text
        input.attach(view)
        return view
    }

    func updateUIView(_ view: MarkdownTextView, context: Context) {
        input.linkTargets = linkTargets
        input.onEdit = { text = $0 }
        // Replacing text that is still being composed would drop the composition.
        if view.markedTextRange == nil, input.text != text { input.replaceAll(with: text) }
    }
}

/// Keeps the cursor on screen when the keyboard or the suggestions take room from the text.
final class MarkdownTextView: UITextView {
    private var lastHeight: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        defer { lastHeight = bounds.height }
        if bounds.height < lastHeight, isFirstResponder { scrollRangeToVisible(selectedRange) }
    }
}

/// Carries edits between the text view, the keys and the suggestions.
@Observable
final class MarkdownInput: NSObject, UITextViewDelegate {
    private(set) var isFocused = false
    private(set) var completion: NoteCompletion?

    @ObservationIgnored var linkTargets = NoteLinkTargets()
    @ObservationIgnored var onEdit: (String) -> Void = { _ in }
    @ObservationIgnored private weak var view: UITextView?
    /// The view's text, copied once per edit: comparing or reading `UITextView.text` itself takes
    /// longer than a frame in a long note.
    @ObservationIgnored private(set) var text = ""
    /// The cursor behind a `#` from the tag key, which opens the tags without a first character.
    @ObservationIgnored private var tagKeyCursor: Int?
    /// The text view reports the new text before its cursor is set.
    @ObservationIgnored private var isApplying = false

    func attach(_ view: UITextView) {
        self.view = view
        view.delegate = self
        text = view.text
    }

    func press(_ key: FormattingKey, today: LocalDate) {
        guard let view else { return }
        view.unmarkText()
        guard let selection = Range(view.selectedRange) else { return }
        let edit = key.edit(text, selection: selection, today: today)
        tagKeyCursor = key == .tag ? edit.selection.upperBound : nil
        apply(edit, to: view)
    }

    func choose(_ suggestion: NoteSuggestion) {
        guard let view else { return }
        // Ends a composition first, which can still change what is being typed.
        view.unmarkText()
        guard let completion else { return }
        apply(completion.choose(suggestion), to: view)
        self.completion = nil
    }

    func hideKeyboard() {
        view?.resignFirstResponder()
    }

    /// Shows text that changed outside the editor (sync, another note); undo can't cross that.
    func replaceAll(with text: String) {
        guard let view else { return }
        let cursor = min(view.selectedRange.location, text.utf16.count)
        completion = nil
        self.text = text
        view.text = text
        view.selectedRange = NSRange(location: cursor, length: 0)
        view.undoManager?.removeAllActions()
    }

    /// As if typed: one undo step.
    private func apply(_ edit: SourceEdit, to view: UITextView) {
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

    private func updateCompletion(_ selection: NSRange) {
        if selection.location != tagKeyCursor { tagKeyCursor = nil }
        let next =
            selection.length > 0
            ? nil
            : NoteCompletion(
                text: text, cursor: selection.location, afterTagKey: tagKeyCursor != nil, targets: linkTargets)
        if next != completion { completion = next }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isApplying else { return }
        let source = textView.text as NSString
        // Ten times faster than `makeContiguousUTF8()` on the text view's string.
        var units = [unichar](repeating: 0, count: source.length)
        source.getCharacters(&units, range: NSRange(location: 0, length: source.length))
        text = String(decoding: units, as: UTF16.self)
        onEdit(text)
        updateCompletion(textView.selectedRange)
    }

    /// Suggestions open on an edit; moving the cursor only updates or closes them.
    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isApplying, completion != nil else { return }
        // While typing, the cursor moves before the edit is reported; `textViewDidChange` follows.
        guard (textView.text as NSString).isEqual(to: text) else { return }
        updateCompletion(textView.selectedRange)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        isFocused = true
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        isFocused = false
        completion = nil
    }
}
