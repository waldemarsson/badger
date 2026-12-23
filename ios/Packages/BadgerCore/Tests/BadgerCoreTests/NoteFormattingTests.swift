import Foundation
import Testing

@testable import BadgerCore

/// Splits `^` marks out of `marked`: one is the cursor, two are the selection's ends.
func markedText(_ marked: String) -> (text: String, selection: Range<Int>) {
    let parts = marked.components(separatedBy: "^")
    let lower = parts[0].utf16.count
    return (parts.joined(), lower..<(parts.count > 2 ? lower + parts[1].utf16.count : lower))
}

func marked(_ text: String, _ selection: Range<Int>) -> String {
    let source = text as NSString
    let head = source.substring(to: selection.lowerBound)
    let inner = source.substring(with: NSRange(selection))
    return head + (selection.isEmpty ? "^" : "^\(inner)^") + source.substring(from: selection.upperBound)
}

/// The keys above the keyboard, from text and selection to text and selection.
struct NoteFormattingTests {
    private func press(_ keys: FormattingKey..., in start: String) -> String {
        var (text, selection) = markedText(start)
        for key in keys {
            let edit = key.edit(
                text, selection: selection, today: LocalDate("2026-11-11") ?? local("2026-11-11T10:00").date)
            text = edit.applied(to: text)
            selection = edit.selection
        }
        return marked(text, selection)
    }

    @Test func barOrderKeepsTheOldKeysFirst() {
        #expect(
            FormattingKey.allCases == [
                .checkbox, .tag, .wikilink, .code, .bold, .italic, .heading, .list, .quote, .calc, .date,
            ])
    }

    @Test(arguments: [
        (FormattingKey.tag, "Möte 👩‍👩‍👧 ^", "Möte 👩‍👩‍👧 #^"),
        (.tag, "a ^plan^ b", "a #plan^ b"),
        (.wikilink, "Å 🎉 ^", "Å 🎉 [[^]]"),
        (.wikilink, "se ^Veckomöte^ nu", "se [[Veckomöte^]] nu"),
        (.date, "Åäö 🎉 ^ x", "Åäö 🎉 2026-11-11^ x"),
        (.date, "due ^soon^", "due 2026-11-11^"),
    ])
    func insertKeys(key: FormattingKey, start: String, end: String) {
        #expect(press(key, in: start) == end)
    }

    // MARK: AC2

    @Test(arguments: [
        (FormattingKey.bold, "Blåbär 🫐 ^söt^ nu", "Blåbär 🫐 **^söt^** nu"),
        (.italic, "Blåbär 🫐 ^söt^ nu", "Blåbär 🫐 *^söt^* nu"),
        (.bold, "Å 🎉 ^", "Å 🎉 **^**"),
        (.italic, "Å 🎉 ^", "Å 🎉 *^*"),
        // The markers must touch the words, or Markdown shows them.
        (.bold, "a^ word ^b", "a **^word^** b"),
        // Bold and italic combine.
        (.italic, "**^both^**", "***^both^***"),
        (.bold, "*^both^*", "***^both^***"),
    ])
    func inlineKeysWrap(key: FormattingKey, start: String, end: String) {
        #expect(press(key, in: start) == end)
    }

    @Test(arguments: [
        (FormattingKey.bold, "Å 🎉 **^fet^** x", "Å 🎉 ^fet^ x"),
        (.bold, "Å 🎉 ^**fet**^ x", "Å 🎉 ^fet^ x"),
        (.bold, "Å 🎉 **två o^rd** x", "Å 🎉 två o^rd x"),
        (.bold, "Å 🎉 **två ^ord^** x", "Å 🎉 två ^ord^ x"),
        (.bold, "x __^fet^__", "x ^fet^"),
        (.italic, "x _ku^rsiv_", "x ku^rsiv"),
        (.italic, "🎉 *^kursiv^*", "🎉 ^kursiv^"),
        (.bold, "**^**", "^"),
        (.italic, "*^*", "^"),
        // Only the pressed kind goes.
        (.bold, "***^both^***", "*^both^*"),
        (.italic, "***^both^***", "**^both^**"),
        (.italic, "**a *b^c* d**", "**a b^c d**"),
    ])
    func inlineKeysRemove(key: FormattingKey, start: String, end: String) {
        #expect(press(key, in: start) == end)
    }

    @Test(arguments: ["Åsa ^och 🎉 Bo^ x", "Åsa ^", "^", "o^r^d", "a\n^b\nc^\nd", "f^o^o **bar**"])
    func pressingInlineKeysTwiceRestoresTheText(start: String) {
        #expect(press(.bold, .bold, in: start) == start)
        #expect(press(.italic, .italic, in: start) == start)
        #expect(press(.bold, .italic, .bold, .italic, in: start) == start)
    }

    @Test func aCursorOutsideTheMarkersIsNotInBoldText() {
        #expect(press(.bold, in: "**a** x^") == "**a** x**^**")
        #expect(press(.italic, in: "**a^b**") == "**a*^*b**")
    }

    // MARK: AC3

    @Test(arguments: [
        (FormattingKey.checkbox, "Åka 🚲 h^em", "- [ ] Åka 🚲 h^em"),
        (.checkbox, "^", "- [ ] ^"),
        (.checkbox, "x\n^hem\ny", "x\n- [ ] ^hem\ny"),
        (.checkbox, "- [ ] h^em", "h^em"),
        (.checkbox, "- [x] hem^", "hem^"),
        (.checkbox, "- h^em", "- [ ] h^em"),
        (.checkbox, "* hem^", "* [ ] hem^"),
        (.checkbox, "2. hem^", "2. [ ] hem^"),
        (.checkbox, "-^", "- [ ] ^"),
        (.checkbox, "  - h^em", "  - [ ] h^em"),
        (.checkbox, "> h^em", "> - [ ] h^em"),
        (.list, "h^em", "- h^em"),
        (.list, "- h^em", "h^em"),
        (.list, "^- hem", "^hem"),
        (.list, "- [ ] h^em", "- h^em"),
        (.list, "3) h^em", "- h^em"),
        (.list, "-hem^", "- -hem^"),
        (.list, "**fet**^", "- **fet**^"),
        (.quote, "h^em", "> h^em"),
        (.quote, "> h^em", "h^em"),
        (.quote, ">h^em", "h^em"),
        (.quote, "> > h^em", "> h^em"),
        (.heading, "h^em", "## h^em"),
        (.heading, "## h^em", "### h^em"),
        (.heading, "### h^em", "h^em"),
        (.heading, "# h^em", "## h^em"),
        (.heading, "#hem^", "## #hem^"),
        (.heading, "^", "## ^"),
        (.heading, "#^# hem", "### ^hem"),
    ])
    func lineKeys(key: FormattingKey, start: String, end: String) {
        #expect(press(key, in: start) == end)
    }

    @Test func lineKeysActOnEverySelectedLine() {
        let lines = "å\nE^tt 🎉\nTvå\nTr^e\nz"
        #expect(press(.checkbox, in: lines) == "å\n- [ ] E^tt 🎉\n- [ ] Två\n- [ ] Tr^e\nz")
        #expect(press(.list, in: lines) == "å\n- E^tt 🎉\n- Två\n- Tr^e\nz")
        #expect(press(.quote, in: lines) == "å\n> E^tt 🎉\n> Två\n> Tr^e\nz")
        #expect(press(.heading, in: lines) == "å\n## E^tt 🎉\n## Två\n## Tr^e\nz")
        for key in [FormattingKey.checkbox, .list, .quote] { #expect(press(key, key, in: lines) == lines) }
        #expect(press(.heading, .heading, .heading, in: lines) == lines)
        // Mixed lines all get the marker first; blank ones too.
        #expect(press(.list, in: "^- a\nb\n\n- [ ] c^") == "^- a\n- b\n- \n- c^")
        #expect(press(.heading, in: "^## a\nb^") == "### ^a\n### b^")
        // Nothing of the last line is selected.
        #expect(press(.quote, in: "^a\nb\n^c") == "> ^a\n> b\n^c")
    }

    // MARK: AC4

    @Test(arguments: [
        (FormattingKey.code, "^", "```\n^\n```"),
        (.calc, "^", "```calc\n^\n```"),
        (.code, "Å 🎉^", "Å 🎉\n```\n^\n```"),
        (.code, "Å 🎉\n^\nb", "Å 🎉\n```\n^\n```\nb"),
        (.code, "ett^två", "ett\n```\n^\n```\ntvå"),
        (.calc, "a\n^x = 1\ny = 2^\nb", "a\n```calc\nx = 1\ny = 2^\n```\nb"),
        (.calc, "a\n^x = 1\ny = 2\n^b", "a\n```calc\nx = 1\ny = 2^\n```\nb"),
        (.code, "ett ^två^ tre", "ett \n```\ntvå^\n```\n tre"),
        (.code, "^```\na\n```^", "````\n```\na\n```^\n````"),
    ])
    func blockKeys(key: FormattingKey, start: String, end: String) {
        #expect(press(key, in: start) == end)
    }
}
