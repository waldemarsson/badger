import BadgerCore
import SwiftUI
import UIKit

/// A calc block in the Read view: one row per line, expression left and result right. Tapping a
/// result copies it. The rows only leave room for their expressions: one text view behind them draws
/// all of these, so a selection can cover several lines.
struct CalcBlockView: View {
    let rows: [Calc.Row]
    @Environment(\.fontResolutionContext) private var fontContext

    var body: some View {
        let lines = rows.map { CalcExpression($0, fontContext) }
        VStack(spacing: 0) {
            ForEach(Array(zip(rows, lines).enumerated()), id: \.offset) { index, line in
                let space = CalcExpressionSpace(line: line.1, index: index)
                if line.0.result.kind == .blank {
                    space.accessibilityHidden(true)
                } else {
                    CalcRowView(row: line.0, expression: space)
                }
            }
        }
        .backgroundPreferenceValue(CalcExpressionFrames.self) { frames in
            GeometryReader { geometry in
                CalcTextView(
                    text: Calc.selectableText(rows), lines: lines,
                    frames: lines.indices.compactMap { index in frames[index].map { geometry[$0] } })
            }
        }
        .font(.theme.mono)
        .foregroundStyle(Color.theme.ink)
        // "No linguistic content": a hyphen added where a long name wraps would read as a minus.
        .typesettingLanguage(.init(identifier: "zxx"))
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .background(Color.theme.codeBg, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note.calc")
    }
}

private struct CalcRowView: View {
    /// Debug UI tests keep the confirmation up longer, as `UndoToast` does: one query can outlast it
    /// on a slow CI runner.
    private static var confirmationTime: Duration {
        #if DEBUG
            if AppLaunchConfig.current.isUITest { return .seconds(60) }
        #endif
        return .seconds(1.5)
    }

    let row: Calc.Row
    let expression: CalcExpressionSpace
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copies = 0
    @State private var copied = false

    private var isSum: Bool { row.result.kind == .sum }

    var body: some View {
        let element =
            content
            .fontWeight(isSum ? .semibold : nil)
            .overlay(alignment: .top) {
                if isSum { Rectangle().fill(Color.theme.controlBorder).frame(height: 1) }
            }
            .sensoryFeedback(.success, trigger: copies)
            .task(id: copies) {
                guard copied else { return }
                try? await Task.sleep(for: Self.confirmationTime)
                if !Task.isCancelled { copied = false }
            }
            // The whole row: its expression is drawn elsewhere and wouldn't count.
            .contentShape(.accessibility, .rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityIdentifier("note.calc.row")
        if row.result.copy.isEmpty {
            element
        } else {
            element
                .accessibilityValue(copied ? "Copied" : "")
                .accessibilityAction(named: "Copy result", copy)
        }
    }

    @ViewBuilder private var content: some View {
        if row.result.kind == .comment {
            paddedExpression
        } else if typeSize.isAccessibilitySize {
            stacked
        } else {
            // Beside the expression, unless that leaves it less than its ideal width.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.lg) {
                    paddedExpression.frame(idealWidth: 96)
                    result.fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: false, vertical: true)
                stacked
            }
        }
    }

    private var stacked: some View {
        VStack(spacing: 0) {
            paddedExpression
            result
                .fixedSize(horizontal: false, vertical: true)  // scales to the width only
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var paddedExpression: some View { expression.padding(.vertical, Spacing.xs) }

    @ViewBuilder private var result: some View {
        if row.result.copy.isEmpty {
            Text(row.result.text)
                .foregroundStyle(Color.theme.danger)
                .multilineTextAlignment(.trailing)
                .padding(.vertical, Spacing.xs)
        } else {
            Button(action: copy) {
                Text(row.result.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)  // the longest result at the largest text size
                    .foregroundStyle(copied ? Color.theme.success : Color.theme.ink)
                    .overlay(alignment: .leading) {
                        // In the gap before the result, so nothing moves.
                        Image(systemName: "checkmark")
                            .font(.caption2.bold())
                            .foregroundStyle(Color.theme.success)
                            .fixedSize()
                            .frame(width: 0, alignment: .trailing)
                            .offset(x: -3)
                            .opacity(copied ? 1 : 0)
                    }
                    .padding(.vertical, Spacing.xs)
                    .frame(minWidth: HitTarget.minimum, maxHeight: .infinity, alignment: .topTrailing)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func copy() {
        UIPasteboard.general.string = row.result.copy
        copied = true
        copies += 1
        AccessibilityNotification.Announcement("Copied").post()
    }
}

// MARK: - Selectable expressions

/// A row's expression as the text view draws it.
private struct CalcExpression {
    let text: String
    let font: UIFont
    let color: UIColor
    /// The gap between wrapped lines.
    let leading: CGFloat
    /// A blank row's fixed height; `nil` for the text's own.
    let fixedHeight: CGFloat?

    init(_ row: Calc.Row, _ context: Font.Context) {
        text = row.selectableText
        // Not the text style's own font: UIKit adds its leading to every line and `Text` only between
        // lines, so expression and result wouldn't line up.
        let style = Font.theme.mono.resolve(in: context).ctFont
        font = .monospacedSystemFont(
            ofSize: CTFontGetSize(style), weight: row.result.kind == .sum ? .semibold : .regular)
        leading = max(0, CTFontGetLeading(style))  // below 0 at the largest size
        color = UIColor(row.result.kind == .comment ? Color.theme.ink2 : Color.theme.ink)
        fixedHeight = row.result.kind == .blank ? Spacing.sm : nil
    }

    /// - Parameters:
    ///   - width: the row's room; lines wrap there.
    ///   - spacing: the gap down to the next row's text.
    nonisolated func attributes(width: CGFloat, spacing: CGFloat = 0) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tailIndent = width
        paragraph.lineSpacing = leading
        // The line spacing comes on top between paragraphs.
        paragraph.paragraphSpacing = max(0, spacing - leading)
        paragraph.lineBreakStrategy = .standard  // as `Text`
        // A hyphen added where a long name wraps would read as a minus.
        paragraph.usesDefaultHyphenation = false
        if let fixedHeight {
            paragraph.minimumLineHeight = fixedHeight
            paragraph.maximumLineHeight = fixedHeight
        }
        return [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    /// The text's height at `width`, laid out as in the text view.
    nonisolated func height(width: CGFloat) -> CGFloat {
        if let fixedHeight { return fixedHeight }
        let storage = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: 0))
        container.lineFragmentPadding = 0
        layout.textContainer = container
        storage.addTextLayoutManager(layout)
        storage.attributedString = NSAttributedString(string: text, attributes: attributes(width: width))
        layout.ensureLayout(for: layout.documentRange)
        return layout.usageBoundsForTextContainer.height
    }
}

/// Where each row's expression goes, by row index.
private struct CalcExpressionFrames: PreferenceKey {
    static let defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Room for one row's expression: as wide as offered, as high as its text wrapped to that.
private struct CalcExpressionSpace: View {
    let line: CalcExpression
    let index: Int

    var body: some View {
        Room(line: line) {}
            .anchorPreference(key: CalcExpressionFrames.self, value: .bounds) { [index: $0] }
    }

    private nonisolated struct Room: Layout {
        let line: CalcExpression

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.replacingUnspecifiedDimensions().width
            return CGSize(width: width, height: line.height(width: width))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
    }
}

/// The block's expressions as one selectable text, each line in its row's frame.
private struct CalcTextView: UIViewRepresentable {
    let text: String
    let lines: [CalcExpression]
    let frames: [CGRect]

    func makeUIView(context: Context) -> SelectableTextView {
        let view = SelectableTextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.clipsToBounds = false  // the handles stick out
        view.isAccessibilityElement = false  // the rows are the elements
        view.accessibilityElementsHidden = true
        view.textContainer.lineFragmentPadding = 0
        view.tintColor = UIColor(Color.theme.accent)
        return view
    }

    func updateUIView(_ view: SelectableTextView, context: Context) {
        guard frames.count == lines.count, let first = frames.first else { return }
        let string = NSMutableAttributedString(string: text)
        var location = 0
        for (index, line) in lines.enumerated() {
            let frame = frames[index]
            let next = index + 1 < frames.count ? frames[index + 1].minY : frame.maxY
            // From the height as measured: the frame's is rounded to pixels, which would add up.
            let spacing = max(0, next - frame.minY - line.height(width: frame.width))
            let length = min(line.text.utf16.count + 1, string.length - location)  // with its newline
            string.setAttributes(
                line.attributes(width: frame.width, spacing: spacing),
                range: NSRange(location: location, length: length))
            location += length
        }
        view.textContainerInset = UIEdgeInsets(top: first.minY, left: 0, bottom: 0, right: 0)
        guard !string.isEqual(to: view.attributedText) else { return }
        // A new width or text size keeps the selection, new text drops it.
        let selection = view.text == text ? view.selectedRange : NSRange()
        view.attributedText = string
        view.selectedRange = selection
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Read-only text that copies as plain text and, like `Text`, loses its selection on a tap elsewhere.
private final class SelectableTextView: UITextView {
    private lazy var tapElsewhere = TapElsewhere(self)

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        tapElsewhere.view?.removeGestureRecognizer(tapElsewhere)
        newWindow?.addGestureRecognizer(tapElsewhere)
    }

    /// On a tap elsewhere, or when another text is selected.
    override func resignFirstResponder() -> Bool {
        selectedRange = NSRange()
        return super.resignFirstResponder()
    }

    /// Highlights the selected text only. By default whole lines are, results included, which a copy
    /// leaves out.
    override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let layout = textLayoutManager,
            let start = layout.location(
                layout.documentRange.location, offsetBy: offset(from: beginningOfDocument, to: range.start)),
            let end = layout.location(start, offsetBy: offset(from: range.start, to: range.end)),
            let selected = NSTextRange(location: start, end: end)
        else { return super.selectionRects(for: range) }
        var rects: [CGRect] = []
        layout.enumerateTextSegments(in: selected, type: .standard) { _, rect, _, _ in
            rects.append(rect.offsetBy(dx: self.textContainerInset.left, dy: self.textContainerInset.top))
            return true
        }
        return rects.enumerated().map {
            SelectionRect($1, isFirst: $0 == 0, isLast: $0 == rects.count - 1)
        }
    }

    override func copy(_ sender: Any?) {
        UIPasteboard.general.string = (text as NSString).substring(with: selectedRange)
    }
}

private final class SelectionRect: UITextSelectionRect {
    private let area: CGRect
    private let isFirst: Bool
    private let isLast: Bool

    init(_ area: CGRect, isFirst: Bool, isLast: Bool) {
        self.area = area
        self.isFirst = isFirst
        self.isLast = isLast
    }

    override var rect: CGRect { area }
    override var writingDirection: NSWritingDirection { .leftToRight }
    override var containsStart: Bool { isFirst }
    override var containsEnd: Bool { isLast }
    override var isVertical: Bool { false }
}

/// Clears a text view's selection on a tap outside it, without taking the tap from anything.
private final class TapElsewhere: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var textView: UITextView?

    init(_ textView: UITextView) {
        self.textView = textView
        super.init(target: textView, action: #selector(UIResponder.resignFirstResponder))
        cancelsTouchesInView = false
        delegate = self
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let textView, textView.selectedRange.length > 0 else { return false }
        return touch.view?.isDescendant(of: textView) != true
    }

    func gestureRecognizer(
        _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}
