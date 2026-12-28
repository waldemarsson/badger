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

/// The text view behind `MarkdownEditor`.
private struct MarkdownSourceView: UIViewRepresentable {
    @Binding var text: String
    let linkTargets: NoteLinkTargets
    let identifier: String
    let input: MarkdownInput

    func makeUIView(context: Context) -> SourceTextView {
        let view = SourceTextView()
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

    func updateUIView(_ view: SourceTextView, context: Context) {
        input.linkTargets = linkTargets
        input.onEdit = { text = $0 }
        input.update(to: text)
    }
}

/// Carries edits between the text view, the keys and the suggestions.
@Observable
final class MarkdownInput: SourceInput {
    private(set) var isFocused = false
    private(set) var completion: NoteCompletion?

    @ObservationIgnored var linkTargets = NoteLinkTargets()
    /// The cursor behind a `#` from the tag key, which opens the tags without a first character.
    @ObservationIgnored private var tagKeyCursor: Int?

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

    override func replaceAll(with text: String) {
        completion = nil
        super.replaceAll(with: text)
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

    override func textViewDidChange(_ textView: UITextView) {
        super.textViewDidChange(textView)
        if !isApplying { updateCompletion(textView.selectedRange) }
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
