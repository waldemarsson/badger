import BadgerCore
import SwiftUI
import UIKit

/// A calc block in the Read view: one row per line, expression left and result right. Tapping a
/// result copies it.
struct CalcBlockView: View {
    let rows: [Calc.Row]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if row.result.kind == .blank {
                    Color.clear.frame(height: Spacing.sm).accessibilityHidden(true)
                } else {
                    CalcRowView(row: row)
                }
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
            expression.foregroundStyle(Color.theme.ink2)
        } else if typeSize.isAccessibilitySize {
            stacked
        } else {
            // Beside the expression, unless that leaves it less than its ideal width.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.lg) {
                    expression.frame(idealWidth: 96)
                    result.fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: false, vertical: true)
                stacked
            }
        }
    }

    private var stacked: some View {
        VStack(spacing: 0) {
            expression
            result
                .fixedSize(horizontal: false, vertical: true)  // scales to the width only
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var expression: some View {
        Text(row.expression)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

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
