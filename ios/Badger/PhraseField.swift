import BadgerCore
import SwiftUI
import UIKit

/// The quick-add field of Tasks and New task: recognised phrases light up, and a tap on one keeps it
/// as text. A `UITextField`, because SwiftUI's `TextField` can neither style part of its text nor say
/// which word was tapped.
struct PhraseField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let now: LocalDateTime
    let identifier: String
    var focusOnAppear = false
    var onFocusChange: (Bool) -> Void = { _ in }
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> PhraseTextField {
        let field = PhraseTextField()
        field.placeholder = placeholder
        field.accessibilityIdentifier = identifier
        field.focusOnAppear = focusOnAppear
        return field
    }

    func updateUIView(_ field: PhraseTextField, context: Context) {
        field.now = now
        field.onEdit = { text = $0 }
        field.onFocusChange = onFocusChange
        field.onSubmit = onSubmit
        // Replacing text that is still being composed would drop the composition.
        if field.markedTextRange == nil, field.text != text { field.text = text }
        field.refresh()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PhraseTextField, context: Context) -> CGSize? {
        // The proposed width, not the text's: long text scrolls inside the field.
        proposal.width.map { CGSize(width: $0, height: max(uiView.intrinsicContentSize.height, HitTarget.minimum)) }
    }
}

final class PhraseTextField: UITextField, UITextFieldDelegate, UIGestureRecognizerDelegate {
    var now = LocalDateTime(.now)
    var focusOnAppear = false
    var onEdit: (String) -> Void = { _ in }
    var onFocusChange: (Bool) -> Void = { _ in }
    var onSubmit: () -> Void = {}

    private let accent = UIColor(named: "accent") ?? .tintColor
    private let accentTint = UIColor(named: "accentTint") ?? .secondarySystemFill

    private var plainAttributes: [NSAttributedString.Key: Any] {
        [.font: font ?? .preferredFont(forTextStyle: .callout), .foregroundColor: UIColor.label]
    }

    private var isPainting = false
    /// The newest edit UIKit made from inside `paint`.
    private var typedWhilePainting: (text: String, selection: Range<Int>?)?

    private var phrases: [TimePhrases.Phrase] { phrases(in: text ?? "") }

    private func phrases(in string: String) -> [TimePhrases.Phrase] {
        TimePhrases.analyzeReminder(string, now: now).phrases
    }

    private var selectedOffsets: Range<Int>? {
        selectedTextRange.map {
            offset(from: beginningOfDocument, to: $0.start)..<offset(from: beginningOfDocument, to: $0.end)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .preferredFont(forTextStyle: .callout)
        adjustsFontForContentSizeCategory = true
        tintColor = accent
        returnKeyType = .done
        delegate = self
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addAction(UIAction { [weak self] _ in self?.edited() }, for: .editingChanged)

        // A tap that turns out to be a double tap or a long press must keep selecting text.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let doubleTap = UITapGestureRecognizer()
        doubleTap.numberOfTapsRequired = 2
        let longPress = UILongPressGestureRecognizer()
        longPress.minimumPressDuration = 0.4
        for recognizer in [tap, doubleTap, longPress] {
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = false
            addGestureRecognizer(recognizer)
        }
        tap.require(toFail: doubleTap)
        tap.require(toFail: longPress)

        // Dictation ends without an edit; paint what it left behind.
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh), name: UITextInputMode.currentInputModeDidChangeNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, focusOnAppear else { return }
        focusOnAppear = false
        Task { becomeFirstResponder() }
    }

    /// Lights up the phrases of the current text and offers each as a VoiceOver action.
    @objc func refresh() {
        let phrases = phrases
        accessibilityCustomActions = phrases.map { phrase in
            UIAccessibilityCustomAction(name: phrase.keepActionName) { [weak self] _ in
                self?.keepAsText(phrase) ?? false
            }
        }
        // Restyling would break text that is still being composed or dictated.
        guard markedTextRange == nil, textInputMode?.primaryLanguage != "dictation" else { return }
        paint(phrases)
    }

    /// Puts quotes around `phrase` and leaves the cursor behind the closing one.
    @discardableResult
    func keepAsText(_ phrase: TimePhrases.Phrase) -> Bool {
        guard markedTextRange == nil, let range = textRange(phrase.range), text(in: range) == phrase.text
        else { return false }
        if !isFirstResponder { becomeFirstResponder() }
        // Assigned, not typed in: smart punctuation would curl the closing quote.
        text = phrase.keeping(in: text ?? "")
        select(phrase.cursorAfterKeeping..<phrase.cursorAfterKeeping)
        edited()
        return true
    }

    private func edited() {
        if isPainting { typedWhilePainting = (text ?? "", selectedOffsets) }
        onEdit(text ?? "")
        refresh()
    }

    /// Restyles only when the lit ranges change, so typing is otherwise left to UIKit.
    private func paint(_ phrases: [TimePhrases.Phrase]) {
        guard !isPainting, phrases.map(\.range) != highlightedRanges else { return }
        isPainting = true
        defer { isPainting = false }
        var latest = (text: text ?? "", selection: selectedOffsets)
        while true {
            typedWhilePainting = nil
            attributedText = styled(latest.text)
            // UIKit takes pending keystrokes inside that setter, then writes the older string over them.
            guard let typed = typedWhilePainting else { break }
            latest = typed
        }
        if let selection = latest.selection { select(selection) }
    }

    private func styled(_ string: String) -> NSAttributedString {
        let styled = NSMutableAttributedString(string: string, attributes: plainAttributes)
        for phrase in phrases(in: string) {
            styled.addAttributes(
                [.foregroundColor: accent, .backgroundColor: accentTint],
                range: NSRange(location: phrase.range.lowerBound, length: phrase.range.count))
        }
        return styled
    }

    var highlightedRanges: [Range<Int>] {
        guard let attributedText else { return [] }
        var ranges: [Range<Int>] = []
        attributedText.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: attributedText.length)) {
            color, range, _ in
            if color != nil { ranges.append(range.location..<NSMaxRange(range)) }
        }
        return ranges
    }

    private func textRange(_ offsets: Range<Int>) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: offsets.lowerBound),
            let end = position(from: beginningOfDocument, offset: offsets.upperBound)
        else { return nil }
        return textRange(from: start, to: end)
    }

    private func select(_ offsets: Range<Int>) {
        selectedTextRange = textRange(offsets)
    }

    /// The highlight under `point`, at any height in the field.
    private func phrase(at point: CGPoint) -> TimePhrases.Phrase? {
        phrases.first { phrase in
            guard let range = textRange(phrase.range) else { return false }
            return selectionRects(for: range).contains { selection in
                let rect = convert(selection.rect, from: textInputView)
                return rect.minX <= point.x && point.x <= rect.maxX
            }
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let phrase = phrase(at: tap.location(in: self)) else { return }
        keepAsText(phrase)
    }

    // Touches anywhere else never reach these recognizers, so the field behaves as any other there.
    // VoiceOver activates the field with a synthetic tap; it has the custom actions instead.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !UIAccessibility.isVoiceOverRunning && phrase(at: touch.location(in: self)) != nil
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func textFieldDidChangeSelection(_ textField: UITextField) {
        // Text typed next to a highlight starts out plain.
        typingAttributes = plainAttributes
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        onFocusChange(true)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        onFocusChange(false)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        // Resigning applies a pending autocorrection, so read the text afterwards.
        resignFirstResponder()
        onEdit(text ?? "")
        onSubmit()
        return false
    }
}
