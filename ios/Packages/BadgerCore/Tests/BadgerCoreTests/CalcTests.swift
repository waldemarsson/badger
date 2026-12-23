import Foundation
import Testing

@testable import BadgerCore

struct CalcTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        struct Line: Decodable, Equatable {
            let line: String
            let kind: String
            let text: String
            let copy: String
        }

        let name: String
        let blocks: [[Line]]

        var testDescription: String { name }
    }

    static func cases() throws -> [Case] { try ParserFixtureTests.load("calc-cases.json", as: [Case].self) }

    /// Each calc block's rows, quoted ones included, in note order.
    private func calcRows(_ source: String) -> [[Calc.Row]] {
        func rows(_ block: MarkdownDocument.Block) -> [[Calc.Row]] {
            switch block {
            case .calc(_, let rows): [rows]
            case .quote(let blocks): blocks.flatMap(rows)
            default: []
            }
        }
        return MarkdownDocument(parsing: source).evaluatingCalc().blocks.flatMap(rows)
    }

    private func results(_ source: String) -> [[String]] { calcRows(source).map { $0.map(\.result.text) } }

    // MARK: Evaluator

    @Test func theSharedTableIsComplete() throws {
        let cases = try Self.cases()
        #expect(cases.count == 41)
        #expect(cases.flatMap(\.blocks).joined().count == 216)
    }

    /// Every case of the table the Mac runs too (`tests/calc.test.mjs`).
    @Test(arguments: try cases())
    func matchesSharedCase(_ c: Case) {
        var evaluator = CalcEvaluator()
        for block in c.blocks {
            let actual = zip(block, evaluator.evaluate(block.map(\.line))).map { expected, result in
                Case.Line(line: expected.line, kind: result.kind.rawValue, text: result.text, copy: result.copy)
            }
            #expect(actual == block)
        }
    }

    /// Text repeated around a `1`, one for each kind of recursion.
    static let nested: [(before: String, after: String)] = [
        ("(", ")"), ("(", ""), ("-", ""), ("2^", ""), ("1% of ", ""),
    ]

    /// On a test thread's small stack.
    @Test(arguments: nested)
    func deepNestingIsAnErrorOnItsLine(_ before: String, _ after: String) {
        var evaluator = CalcEvaluator()
        let line = String(repeating: before, count: 50_000) + "1" + String(repeating: after, count: 50_000)
        let actual = evaluator.evaluate(["1 + 1", line, "sum"])
        #expect(actual.map(\.kind) == [.value, .error, .sum])
        #expect(actual.map(\.text) == ["2", "too nested", "2 ⚠"])
    }

    @Test func reasonableNestingEvaluates() {
        var evaluator = CalcEvaluator()
        let line = String(repeating: "(", count: 90) + "1" + String(repeating: ")", count: 90)
        #expect(evaluator.evaluate([line]).map(\.text) == ["1"])
    }

    // MARK: Blocks in a note

    @Test(arguments: [
        "```calc\n1 + 1\n```", "```Calc budget\n1 + 1\n```", "~~~ CALC\tbudget\n1 + 1\n~~~",
        "> ```calc\n> 1 + 1\n> ```",
        "```calc\r\n1 + 1\r\n```\r\n", "```calc\n1 + 1",
    ])
    func calcBlocksAreEvaluated(_ source: String) {
        #expect(
            calcRows(source) == [
                [Calc.Row(expression: "1 + 1", result: Calc.Line(kind: .value, text: "2", copy: "2"))]
            ])
    }

    @Test(arguments: ["```calculator\n1 + 1\n```", "```js calc\n1 + 1\n```", "```\n1 + 1\n```", "    1 + 1", "`calc`"])
    func otherBlocksStayAsTheyAre(_ source: String) {
        let document = MarkdownDocument(parsing: source)
        #expect(document.evaluatingCalc() == document)
    }

    @Test func variablesCrossBlocksAndQuotesButSumDoesNot() {
        let source = """
            ```calc
            early = late
            a = 2
            ```
            > ```calc
            > b = a * 3
            > sum
            > ```
            > > ```calc
            > > late = 1
            > > ```

            ```calc
            a + b
            sum
            sum
            ```
            """
        #expect(results(source) == [["unknown: late", "2"], ["6", "6"], ["1"], ["8", "8", "0"]])
    }

    @Test func blankLinesAreDroppedAtTheEdgesOnly() {
        let rows = calcRows("```calc\n\n  \n  a = 1  \n\n// note\n\n```")
        #expect(rows.map { $0.map(\.expression) } == [["a = 1", "", "// note"]])
        #expect(rows.map { $0.map(\.result.kind) } == [[.value, .blank, .comment]])
        #expect(calcRows("```calc\n\n \n```") == [[]])
        #expect(calcRows("```calc\n```") == [[]])
    }

    @Test func voiceOverReadsTheExpressionThenTheResult() {
        let rows = calcRows("```calc\nx = 2 * 8 450 // each\nnope\n# note\nsum\n```")[0]
        #expect(
            rows.map(\.accessibilityLabel) == [
                "x = 2 * 8 450 // each, 16\u{a0}900", "nope, unknown: nope", "# note", "sum, 16\u{a0}900 ⚠",
            ])
        #expect(rows.map(\.result.copy) == ["16\u{a0}900", "", "", "16\u{a0}900"])
    }

    @Test func selectableTextIsTheSourceWithoutResults() {
        let source = "x = 2 * 8 450 // each\nnope\n\n# note\nsum"
        #expect(Calc.selectableText(calcRows("```calc\n\(source)\n```")[0]) == source)
        // An indented comment counts as a blank line and isn't drawn, so it isn't copied either.
        #expect(Calc.selectableText(calcRows("```calc\n1\n  // hidden\n2\n```")[0]) == "1\n\n2")
    }

    /// Results are display-only: the search index and the list excerpt keep the source.
    @Test func plainTextAndExcerptKeepTheSource() {
        let source = "```calc\na = 1 + 1\n\nnope\n```\n\n> ```calc\n> a * 2\n> ```"
        #expect(MarkdownDocument.plainText(source) == "a = 1 + 1\n\nnope\na * 2")
        #expect(MarkdownDocument.excerpt(body: source, title: "x") == "a = 1 + 1")
    }
}
