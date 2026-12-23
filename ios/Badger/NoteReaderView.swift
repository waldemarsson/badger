import BadgerCore
import SwiftUI

/// A Markdown note's Read view: `MarkdownDocument` blocks drawn natively — muted frontmatter,
/// headings, lists with tappable checkboxes, quotes, code on `codeBg`, `#tags` and `[[wikilinks]]`
/// that open Search or the linked note — then the tasks linking it and `Linked mentions`.
struct NoteReaderView: View {
    let document: MarkdownDocument
    let backlinks: [Backlink]
    let linkedTasks: [LinkedTask]
    let toggle: (Int) -> Void
    let openTag: (String) -> Void
    let openWikilink: (String) -> Void
    let openBacklink: (Int64) -> Void
    let openTask: (LinkedTask) -> Void
    @State private var showMentions = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.md) {
                if !linkedTasks.isEmpty { taskChips }
                ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                    BlockView(block: block, toggle: toggle)
                }
                if !backlinks.isEmpty { mentions }
            }
            .padding(.horizontal, Spacing.rowX)
            .padding(.bottom, Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("note.reader")
        .environment(\.openURL, OpenURLAction(handler: open))
    }

    /// Inline `#tag` and `[[wikilink]]` runs are `badger://` links (see `ReaderText`).
    private func open(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == ReaderText.scheme,
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        else { return .systemAction }
        switch url.host() {
        case "tag": openTag(value)
        case "note": openWikilink(value)
        default: return .discarded
        }
        return .handled
    }

    private var taskChips: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            ForEach(linkedTasks) { task in
                Button {
                    openTask(task)
                } label: {
                    Label(task.title, systemImage: task.done ? "checkmark.circle.fill" : "checklist")
                        .font(.theme.footnote.weight(.semibold))
                        .foregroundStyle(Color.theme.ink)
                        .strikethrough(task.done)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(
                            Color.theme.warningTint, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        )
                        .minimumHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("note.task.\(task.title)")
            }
        }
    }

    private var mentions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().overlay(Color.theme.separator).padding(.top, Spacing.md)
            DisclosureGroup(isExpanded: $showMentions) {
                ForEach(backlinks) { link in
                    Button {
                        openBacklink(link.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(link.title).font(.theme.headline).foregroundStyle(Color.theme.link)
                            if !link.snippet.isEmpty {
                                Text(link.snippet)
                                    .font(.theme.footnote)
                                    .foregroundStyle(Color.theme.ink2)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: HitTarget.minimum, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("note.backlink.\(link.title)")
                }
            } label: {
                MicroText("Linked mentions (\(backlinks.count))")
                    .foregroundStyle(Color.theme.ink2)
                    .frame(minHeight: HitTarget.minimum)
                    .accessibilityIdentifier("note.mentions")
            }
            .tint(Color.theme.ink2)
        }
    }
}

private struct BlockView: View {
    let block: MarkdownDocument.Block
    let toggle: (Int) -> Void

    var body: some View {
        switch block {
        case .frontmatter(let text):
            Text(text)
                .font(.theme.mono)
                .foregroundStyle(Color.theme.ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.sm)
                .background(Color.theme.codeBg, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .accessibilityIdentifier("note.frontmatter")
        case .heading(let level, let content):
            ReaderText(content: content, font: Self.headingFont(level))
                .padding(.top, level <= 2 ? Spacing.xs : 0)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let content):
            ReaderText(content: content)
        case .list(let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    ListItemView(item: item, toggle: toggle)
                }
            }
        case .quote(let blocks):
            HStack(alignment: .top, spacing: Spacing.sm) {
                RoundedRectangle(cornerRadius: 2).fill(Color.theme.controlBorder).frame(width: 3)
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, inner in
                        BlockView(block: inner, toggle: toggle)
                    }
                }
                .foregroundStyle(Color.theme.ink2)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let text):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let language, !language.isEmpty {
                    MicroText(language).foregroundStyle(Color.theme.ink3)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(text).font(.theme.mono).foregroundStyle(Color.theme.ink).textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.md)
            .background(Color.theme.codeBg, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .accessibilityIdentifier("note.code")
        case .calc(_, let rows):
            if !rows.isEmpty { CalcBlockView(rows: rows) }
        case .html(let text):
            Text(text).font(.theme.mono).foregroundStyle(Color.theme.ink2)
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: Spacing.md, verticalSpacing: Spacing.xs) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                            ReaderText(content: cell).bold()
                        }
                    }
                    Divider().overlay(Color.theme.separator)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                ReaderText(content: cell)
                            }
                        }
                    }
                }
            }
        case .rule:
            Divider().overlay(Color.theme.separator)
        }
    }

    static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .callout.weight(.semibold)
        }
    }
}

/// A list item: a 44 pt checkbox (ticked = `accent`, struck through) or a bullet / number.
private struct ListItemView: View {
    let item: MarkdownDocument.ListItem
    let toggle: (Int) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            if let checkbox = item.checkbox, let index = checkbox.index {
                Button {
                    toggle(index)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                        Image(systemName: checkbox.checked ? "checkmark.square.fill" : "square")
                            .font(.title3)
                            .foregroundStyle(checkbox.checked ? Color.theme.accent : Color.theme.ink3)
                        ReaderText(content: item.content)
                            .strikethrough(checkbox.checked)
                            .foregroundStyle(checkbox.checked ? Color.theme.ink2 : Color.theme.ink)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: HitTarget.minimum)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(checkbox.checked ? "checked" : "unchecked")
                .accessibilityIdentifier("note.checkbox.\(index)")
            } else {
                Text(item.ordered ? "\(item.number)." : "•")
                    .font(.theme.body)
                    .foregroundStyle(Color.theme.ink2)
                    .frame(minWidth: 14, alignment: .trailing)
                ReaderText(content: item.content)
            }
        }
        .padding(.leading, CGFloat(item.level) * 18)
    }
}

/// Inline Markdown as one `Text`: bold, italic, strikethrough, code, links; `#tags` on
/// `accentTint` and `[[wikilinks]]` in `link`, underlined, both as `badger://` links.
struct ReaderText: View {
    static let scheme = "badger"
    let content: [MarkdownDocument.Inline]
    var font: Font = .theme.body

    var body: some View {
        Text(Self.attributed(content))
            .font(font)
            .foregroundStyle(Color.theme.ink)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func attributed(_ inlines: [MarkdownDocument.Inline]) -> AttributedString {
        var out = AttributedString()
        for inline in inlines {
            switch inline {
            case .text(let text):
                out += AttributedString(text)
            case .strong(let children):
                out += styled(attributed(children)) { $0.inlinePresentationIntent = .stronglyEmphasized }
            case .emphasis(let children):
                out += styled(attributed(children)) { $0.inlinePresentationIntent = .emphasized }
            case .strikethrough(let children):
                out += styled(attributed(children)) { $0.strikethroughStyle = .single }
            case .code(let code):
                var run = AttributedString(code)
                run.font = .theme.mono
                run.backgroundColor = Color.theme.codeBg
                out += run
            case .link(let text, let url):
                var run = AttributedString(text)
                if MarkdownDocument.isExternal(url), let link = URL(string: url) {
                    run.link = link
                    run.foregroundColor = Color.theme.link
                    run.underlineStyle = .single
                }
                out += run
            case .tag(let text, let target):
                var run = AttributedString(text)
                run.link = link("tag", target)
                run.foregroundColor = Color.theme.accent
                run.backgroundColor = Color.theme.accentTint
                out += run
            case .wikilink(let title, let alias):
                var run = AttributedString(alias ?? title)
                run.link = link("note", title)
                run.foregroundColor = Color.theme.link
                run.underlineStyle = .single
                out += run
            case .lineBreak:
                out += AttributedString("\n")
            }
        }
        return out
    }

    private static func styled(_ text: AttributedString, _ apply: (inout AttributedString) -> Void) -> AttributedString
    {
        var text = text
        apply(&text)
        return text
    }

    private static func link(_ host: String, _ value: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = [URLQueryItem(name: "v", value: value)]
        return components.url
    }
}
