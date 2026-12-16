import Testing

@testable import BadgerCore

struct MarkdownDocumentTests {
    typealias Doc = MarkdownDocument

    @Test func frontmatterHeadingsAndParagraphs() {
        let doc = Doc(
            parsing: "---\ntags: [acme]\n---\n# Title\n\nSome **bold** and *it* ~~gone~~ `code`.\n### Small ###")
        #expect(
            doc.blocks == [
                .frontmatter("tags: [acme]\n"),
                .heading(level: 1, [.text("Title")]),
                .paragraph([
                    .text("Some "), .strong([.text("bold")]), .text(" and "), .emphasis([.text("it")]), .text(" "),
                    .strikethrough([.text("gone")]), .text(" "), .code("code"), .text("."),
                ]),
                .heading(level: 3, [.text("Small")]),
            ])
    }

    @Test func setextHeadingsRulesAndLineBreaks() {
        let doc = Doc(parsing: "Big\n===\n\nline one  \nline two\\\nline three\nsoft\n\n---\n")
        #expect(
            doc.blocks == [
                .heading(level: 1, [.text("Big")]),
                .paragraph([
                    .text("line one"), .lineBreak, .text("line two"), .lineBreak, .text("line three soft"),
                ]),
                .rule,
            ])
    }

    @Test func tagsWikilinksAndExternalLinksOnly() {
        let doc = Doc(
            parsing:
                "See [[Foo|the foo]] #Acme/Web [site](https://x.se) [rel](other.md) <mailto:a@b.se> ![logo](https://x.se/a.png) ![local](a.png) \\#not"
        )
        #expect(
            doc.blocks == [
                .paragraph([
                    .text("See "), .wikilink(title: "Foo", alias: "the foo"), .text(" "),
                    .tag(text: "#Acme/Web", target: "acme/web"), .text(" "), .link(text: "site", url: "https://x.se"),
                    .text(" rel "), .link(text: "a@b.se", url: "mailto:a@b.se"), .text(" "),
                    .link(text: "logo", url: "https://x.se/a.png"), .text(" local #not"),
                ])
            ])
    }

    @Test func listsWithTaskCheckboxIndexesMatchingToggle() {
        let source =
            "Intro\n\n- [ ] one\n  - [x] nested\n* plain\n\n```\n- [ ] in code\n```\n\n1. [ ] ordered\n- [X] last"
        let doc = Doc(parsing: source)
        guard case .list(let first) = doc.blocks[1], case .list(let ordered) = doc.blocks[3] else {
            Issue.record("Unexpected blocks \(doc.blocks)")
            return
        }
        #expect(first.map(\.level) == [0, 1, 0])
        #expect(first.map(\.checkbox) == [Doc.Checkbox(checked: false, index: 0), .init(checked: true, index: 1), nil])
        #expect(first[0].content == [.text("one")])
        #expect(doc.blocks[2] == .code(language: nil, text: "- [ ] in code"))
        // The code line counts as checkbox 2 for toggling, as on the handover card.
        #expect(ordered[0].checkbox == Doc.Checkbox(checked: false, index: nil))
        #expect(ordered[0].ordered && ordered[0].number == 1)
        #expect(ordered[1].checkbox == Doc.Checkbox(checked: true, index: 3))
        let toggled = HandoverRepository.toggleCheckbox(in: source, index: 3)
        #expect(toggled?.hasSuffix("- [ ] last") == true)
    }

    @Test func quotesCodeBlocksCalcAndTables() {
        let doc = Doc(
            parsing:
                "> quoted #t\n> more\n\n```calc\n2 + 2\n```\n\n~~~sql title\nSELECT 1;\n~~~\n\n    indented\n\n| A | B |\n|---|:-:|\n| [[X]] | 2 |"
        )
        #expect(
            doc.blocks == [
                .quote([.paragraph([.text("quoted "), .tag(text: "#t", target: "t"), .text(" more")])]),
                .code(language: "calc", text: "2 + 2"),
                .code(language: "sql", text: "SELECT 1;"),
                .code(language: nil, text: "indented"),
                .table(
                    header: [[.text("A")], [.text("B")]], rows: [[[.wikilink(title: "X", alias: nil)], [.text("2")]]]),
            ])
    }

    @Test func plainTextDropsMarkersAndURLs() {
        let text = Doc.plainText(
            "# Head\n\nA **b** [link](https://x.se) `c`\n\n- item\n\n| a | b |\n|---|---|\n| 1 | 2 |")
        #expect(text == "Head\nA b link c\nitem\na b\n1 2")
    }

    @Test func excerptSkipsFrontmatterMarkersAndRepeatedTitle() {
        let body = "---\ntags: [a]\n---\n# Groceries\n\n- [ ] Milk and eggs"
        #expect(Doc.excerpt(body: body, title: "groceries") == "Milk and eggs")
        #expect(Doc.excerpt(body: "```\ncode\n```\nTitle\n===\n> quoted", title: "Other") == "code")
        #expect(Doc.excerpt(body: String(repeating: "å", count: 130), title: "x").count == 120)
        #expect(Doc.excerpt(body: "\n\n", title: "x") == "")
    }

    @Test func wikilinkRewritePreservesAliasesAndSkipsCode() {
        let body = "[[Old]] [[old|alias]] `[[Old]]`\n\n```\n[[Old]]\n```\n<b>[[Old]]</b> [x [[Old]]](https://a.se)"
        #expect(
            NoteLinksExtractor.rewriteWikilinks(in: body, from: "OLD", to: "New")
                == "[[New]] [[New|alias]] `[[Old]]`\n\n```\n[[Old]]\n```\n<b>[[New]]</b> [x [[Old]]](https://a.se)")
        #expect(NoteLinksExtractor.rewriteWikilinks(in: "[[Other]]", from: "Old", to: "New") == nil)
    }
}
