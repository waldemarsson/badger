import Testing

@testable import BadgerCore

/// Ported from `tests/json-format.test.mjs`.
struct JsonFormatterTests {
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
            (#"{"a":1,}"#, 1, 8),
            ("[1 2]", 1, 4),
            ("{\n  \"a\": 1\n  \"b\": 2\n}", 3, 3),
            ("{} x", 1, 4),
            ("\"open", 1, 1),
            ("01", 1, 2),
            (#"{"a": 1}}"#, 1, 9),
            ("// c\n{}", 1, 1),
            ("{\"a\": \"\t\"}", 1, 7),
            ("[\"🚀\", x]", 1, 8),
        ]
        for (text, line, col) in cases {
            for run in [JsonFormatter.format, JsonFormatter.minify] {
                guard case .failure(let error) = run(text) else {
                    Issue.record("\(text.debugDescription) must be refused")
                    continue
                }
                #expect([error.line, error.col] == [line, col], "\(text.debugDescription)")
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
        #expect(JsonFormatter.lint("[1,]")?.message == "Invalid JSON: line 1, col 4")
        #expect(JsonFormatter.lint(#"{"a":"#)?.message == "Invalid JSON: line 1, col 6")
    }

    @Test func deepNestingDoesNotOverflowTheStack() {
        let depth = 100_000
        let text = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        #expect(ok(JsonFormatter.minify(text)) == text)
    }
}
