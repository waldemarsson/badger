import Foundation
import Testing

@testable import BadgerCore

/// Ported from `tests/json-format.test.mjs`.
struct JsonFormatterTests {
    /// A case of the table the Mac runs too (`tests/json-format.test.mjs`): `error`, or the other two.
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        struct Position: Decodable {
            let line: Int
            let col: Int
        }

        let text: String
        let formatted: String?
        let minified: String?
        let error: Position?

        var testDescription: String { text.debugDescription }
    }

    static func cases() throws -> [Case] { try ParserFixtureTests.load("jsonc-cases.json", as: [Case].self) }

    @Test func theSharedTableIsComplete() throws {
        let cases = try Self.cases()
        #expect(cases.count == 37)
        #expect(cases.filter { $0.error != nil }.count == 19)
    }

    @Test(arguments: try cases())
    func matchesSharedCase(_ c: Case) throws {
        if let error = c.error {
            #expect(JsonFormatter.lint(c.text)?.message == "Invalid JSON: line \(error.line), col \(error.col)")
            for run in [JsonFormatter.format, JsonFormatter.minify] {
                #expect(throws: JsonFormatter.SyntaxError.self) { try run(c.text).get() }
            }
        } else {
            let formatted = try #require(c.formatted)
            #expect(JsonFormatter.lint(c.text) == nil)
            #expect(ok(JsonFormatter.format(c.text)) == formatted)
            #expect(ok(JsonFormatter.format(formatted)) == formatted)
            #expect(ok(JsonFormatter.minify(c.text)) == c.minified)
            #expect(ok(JsonFormatter.minify(formatted)) == c.minified)
        }
    }

    /// The Mac editor turns these line breaks into `\n` before Format sees them.
    @Test func carriageReturnsAreLineBreaks() {
        #expect(ok(JsonFormatter.format("[1, // c\r\n2,\r/* d */ 3]")) == "[\n  1, // c\n  2,\n  /* d */ 3\n]")
        #expect(ok(JsonFormatter.format("[\r\n/*\r\n* a\r* b */ 1]")) == "[\n  /*\n   * a\n   * b */ 1\n]")
        #expect(ok(JsonFormatter.format("/* a\r\nb */ 1")) == "/* a\nb */ 1")
        #expect(ok(JsonFormatter.minify("// c\r1")) == "1")
    }

    @Test func randomCommentsAndTrailingCommasSurviveFormatWhichIsStable() throws {
        var generator = RandomDocument()
        for _ in 0..<2000 {
            let text = generator.document()
            let pretty = try JsonFormatter.format(text).get()
            #expect(try JsonFormatter.format(pretty).get() == pretty, "\(text.debugDescription)")
            #expect(comments(pretty) == comments(text), "\(text.debugDescription)")
            let plain = try JsonFormatter.minify(text).get()
            #expect(try JsonFormatter.minify(pretty).get() == plain, "\(text.debugDescription)")
            #expect(comments(plain).isEmpty, "\(text.debugDescription)")
            _ = try JSONSerialization.jsonObject(with: Data(plain.utf8), options: .fragmentsAllowed)
        }
    }

    private func comments(_ text: String) -> [Substring] { text.matches(of: /\bc\d+\b/).map(\.output) }

    /// JSON with numbered comments, line breaks and trailing commas in random places.
    private struct RandomDocument {
        private var seed = 1
        private var count = 0

        private mutating func random(_ n: Int) -> Int {
            seed = seed * 48271 % 2_147_483_647
            return seed % n
        }

        mutating func document() -> String { filler() + value(0) + filler() }

        private mutating func filler() -> String {
            var out = ""
            for _ in 0..<random(4) {
                count += 1
                out += [" ", "\n", "// c\(count) ,]\"\n", "/* c\(count) // */", "/*\n * c\(count)\n */"][random(5)]
            }
            return out
        }

        private mutating func value(_ depth: Int) -> String {
            let kind = random(depth > 3 ? 4 : 7)
            if kind < 4 {
                return ["1.0", "12345678901234567890", #""// \" /* x */""#, "null", "true", "-2e5"][random(6)]
            }
            let isArray = kind == 4
            var items: [String] = []
            for _ in 0..<random(4) {
                let key = isArray ? "" : #""k""# + filler() + ":" + filler()
                items.append(filler() + key + value(depth + 1) + filler())
            }
            let comma = !items.isEmpty && random(2) == 1 ? "," : ""
            let body = items.joined(separator: ",") + comma + filler()
            return isArray ? "[\(body)]" : "{\(body)}"
        }
    }

    private func ok(_ result: Result<String, JsonFormatter.SyntaxError>) -> String? {
        guard case .success(let text) = result else {
            Issue.record("Expected success, got \(result)")
            return nil
        }
        return text
    }

    @Test func formatPrettyPrintsWithTwoSpacesAndKeepsEmptyContainersCompact() {
        #expect(
            ok(JsonFormatter.format(#"{"a":[1,{"b":null}],"c":{},"d":[],"e":true,"f":false}"#))
                == "{\n  \"a\": [\n    1,\n    {\n      \"b\": null\n    }\n  ],\n  \"c\": {},\n  \"d\": [],\n"
                + "  \"e\": true,\n  \"f\": false\n}")
        #expect(ok(JsonFormatter.format(" [ { } , [ ] ] ")) == "[\n  {},\n  []\n]")
        #expect(ok(JsonFormatter.format("{ }")) == "{}")
        #expect(ok(JsonFormatter.format("\n  42 \n")) == "42")
        #expect(ok(JsonFormatter.format("\"x\"")) == "\"x\"")
    }

    @Test func minifyDropsWhitespaceAndRoundTripsWithFormat() {
        let pretty = "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": {\n    \"c\": \"d e\"\n  }\n}"
        #expect(ok(JsonFormatter.minify(pretty)) == #"{"a":[1,2],"b":{"c":"d e"}}"#)
        let minified = ok(JsonFormatter.minify(pretty))
        #expect(minified.flatMap { ok(JsonFormatter.format($0)) } == pretty)
        #expect(ok(JsonFormatter.minify("\t[ ]\r\n")) == "[]")
    }

    @Test func tokensAreCopiedVerbatim() {
        let text =
            #"{"n":12345678901234567890,"f":1.0,"e":1e5,"E":-2.50E-3,"s":"tab\t \u00e5 \"q\" \/","u":"åäö 🚀","k":1,"k":2}"#
        let pretty = ok(JsonFormatter.format(text))
        #expect(
            pretty
                == "{\n  \"n\": 12345678901234567890,\n  \"f\": 1.0,\n  \"e\": 1e5,\n  \"E\": -2.50E-3,\n"
                + #"  "s": "tab\t \u00e5 \"q\" \/","# + "\n  \"u\": \"åäö 🚀\",\n  \"k\": 1,\n  \"k\": 2\n}")
        #expect(pretty.flatMap { ok(JsonFormatter.minify($0)) } == text)
    }

    @Test func invalidInputIsRefusedWithLineAndColumnOfTheFirstError() {
        let cases: [(String, Int, Int)] = [
            ("", 1, 1),
            ("   ", 1, 4),
            (#"{"a":1,,}"#, 1, 8),
            ("[1 2]", 1, 4),
            ("{\n  \"a\": 1\n  \"b\": 2\n}", 3, 3),
            ("{} x", 1, 4),
            ("\"open", 1, 1),
            ("01", 1, 2),
            (#"{"a": 1}}"#, 1, 9),
            ("// c", 1, 5),
            ("{\"a\": \"\t\"}", 1, 7),
            ("[\"🚀\", x]", 1, 8),
        ]
        for (text, line, col) in cases {
            for run in [JsonFormatter.format, JsonFormatter.minify] {
                guard case .failure(let error) = run(text) else {
                    Issue.record("\(text.debugDescription) must be refused")
                    continue
                }
                #expect(error.line == line && error.col == col, "\(text.debugDescription)")
            }
            let lint = JsonFormatter.lint(text)
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                #expect(lint == nil)
            } else {
                #expect(lint?.message == "Invalid JSON: line \(line), col \(col)", "\(text.debugDescription)")
            }
        }
        #expect(JsonFormatter.SyntaxError(offset: 0, line: 3, col: 7).message == "Invalid JSON: line 3, col 7")
    }

    @Test func lintIsQuietForBlankAndValidText() {
        #expect(JsonFormatter.lint("") == nil)
        #expect(JsonFormatter.lint(" \n\t") == nil)
        #expect(JsonFormatter.lint(#"{"ok": [1, 2.5, "x"]}"#) == nil)
        #expect(JsonFormatter.lint("[1,,]")?.message == "Invalid JSON: line 1, col 4")
        #expect(JsonFormatter.lint(#"{"a":"#)?.message == "Invalid JSON: line 1, col 6")
    }

    @Test func deepNestingDoesNotOverflowTheStack() {
        let depth = 100_000
        let text = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        #expect(ok(JsonFormatter.minify(text)) == text)
    }
}
