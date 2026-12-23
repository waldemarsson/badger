import Foundation

/// Formulas in ```` ```calc ```` blocks, ported from `src/lib/calc.ts` (rules in
/// `docs/architecture.md`, Calculations). The case table `tests/fixtures/calc-cases.json` is shared
/// with the Mac: change a rule on both platforms and add a case there.
///
/// Works on Unicode scalars and spells out JavaScript's `\s` and `\d`, which `Character` and Swift's
/// regexes read differently.
public enum Calc {
    public enum Kind: String, Sendable {
        case value, sum, error, comment, blank
    }

    public struct Line: Equatable, Sendable {
        public var kind: Kind
        /// The result slot: `12 424,50`, `9 850 ⚠`, or an error message; empty for comments and blanks.
        public var text = ""
        /// What tapping the result copies: the number as shown, without ⚠; empty when there is none.
        public var copy = ""
    }

    /// A line as the reader draws it.
    public struct Row: Equatable, Sendable {
        /// The line as written, trimmed.
        public var expression: String
        public var result: Line

        /// What VoiceOver reads: the expression, then the result or error.
        public var accessibilityLabel: String {
            result.text.isEmpty ? expression : "\(expression), \(result.text)"
        }

        /// The row's line in the block's selectable text: what is drawn, so nothing for a blank row
        /// (an indented comment counts as one).
        public var selectableText: String { result.kind == .blank ? "" : expression }
    }

    /// The text a selection in the block copies from: one line per row, without results.
    public static func selectableText(_ rows: [Row]) -> String {
        rows.map(\.selectableText).joined(separator: "\n")
    }

    /// Whether a code block's info string (or its first word) names a calc block, in any case.
    static func isCalc(info: String?) -> Bool {
        info?.split(whereSeparator: \.isWhitespace).first?.lowercased() == "calc"
    }

    // MARK: Format

    /// Results from this size on (and NaN, ±infinity) show as `too large`: doubles lose the cents.
    private static let limit = 1e15

    /// `n` rounded to 2 decimals: whole results bare (`16 900`), others with exactly two
    /// (`12 424,50`). Groups with U+00A0, a decimal comma and an ASCII minus; never `-0`.
    /// `nil` when `n` is not finite or too large to show to the cent.
    static func format(_ n: Double) -> String? {
        let abs = n.magnitude
        guard abs < limit else { return nil }  // false for NaN too
        guard abs >= 1e-6 else { return "0" }
        // 15 significant digits drop binary noise (1.005 is stored as 1.00499…), then round half up
        // on the decimal digits. Rounded by hand from the exact value (a double this size has at most
        // 72 decimals), because `%.15g` rounds ties to even and JavaScript's `toPrecision` up.
        let exact = String(format: "%.72f", abs).utf8.filter { $0 != UInt8(ascii: ".") }.map { Int($0) - 48 }
        let whole = exact.count - 72
        let first = exact.firstIndex { $0 != 0 } ?? 0
        var digits = Array(exact[..<(first + 15)])
        if exact[first + 15] >= 5 { increment(&digits) }
        // Up to the thousandths; a carry past the front made the number one digit longer.
        let carried = digits.count - (first + 15)
        let kept = whole + carried + 3
        let thousandths = (digits + Array(repeating: 0, count: max(0, kept - digits.count))).prefix(kept)
            .reduce(0) { $0 * 10 + $1 }
        guard thousandths < Int(limit) * 1000 else { return nil }
        let cents = (thousandths + 5) / 10
        guard cents > 0 else { return "0" }

        var out = n < 0 ? "-" : ""
        let integer = String(cents / 100)
        for (index, digit) in integer.enumerated() {
            if index > 0, (integer.count - index).isMultiple(of: 3) { out += "\u{a0}" }
            out.append(digit)
        }
        let rest = cents % 100
        return rest == 0 ? out : out + (rest < 10 ? ",0" : ",") + String(rest)
    }

    /// Adds one to the last decimal digit, carrying.
    private static func increment(_ digits: inout [Int]) {
        for index in digits.indices.reversed() {
            if digits[index] < 9 {
                digits[index] += 1
                return
            }
            digits[index] = 0
        }
        digits.insert(1, at: 0)
    }
}

// MARK: - Evaluation

/// Evaluates a note's calc blocks in note order: variables carry from block to block, `sum` starts
/// afresh in each.
struct CalcEvaluator {
    /// A variable: its value (flagged when it came from a ⚠ sum), or failed.
    fileprivate enum Binding {
        case failed
        case value(Double, warn: Bool)
    }

    /// The running `sum`: results since the last boundary, and whether any was skipped or flagged.
    fileprivate struct Run {
        var total = 0.0
        var warn = false
    }

    private var variables: [String: Binding] = [:]

    mutating func evaluate(_ lines: [String]) -> [Calc.Line] {
        var run = Run()
        return lines.map { evaluate(line: $0, &run) }
    }

    /// The block's rows, without blank lines at its edges.
    mutating func rows(_ source: String) -> [Calc.Row] {
        let lines = source.components(separatedBy: "\n")
        let rows = zip(lines, evaluate(lines)).map { line, result in
            Calc.Row(expression: line.trimmingCharacters(in: .whitespacesAndNewlines), result: result)
        }
        guard let first = rows.firstIndex(where: { $0.result.kind != .blank }),
            let last = rows.lastIndex(where: { $0.result.kind != .blank })
        else { return [] }
        return Array(rows[first...last])
    }

    private mutating func evaluate(line source: String, _ run: inout Run) -> Calc.Line {
        // NFC: a name typed with a combining accent (a + ◌́) is the same name as á.
        let text = Self.withoutComment(Array(source.precomposedStringWithCanonicalMapping.unicodeScalars))
        if text.isEmpty {
            run = Run()
            return Calc.Line(kind: .blank)
        }
        if text.first == "#" || text.starts(with: ["/", "/"]) { return Calc.Line(kind: .comment) }

        let (lexed, lexError) = CalcToken.tokenize(text)
        var tokens = lexed[...]
        var name: String?
        if case .name(let assigned, _)? = tokens.first, tokens.dropFirst().first?.isOperator("=") == true {
            name = assigned
            tokens = tokens.dropFirst(2)
        }
        let isSum = tokens.contains { if case .name("sum", _) = $0 { true } else { false } }

        do throws(CalcError) {
            if let name, CalcParser.reserved.contains(name) { throw CalcError("\(name) is reserved") }
            if let lexError { throw lexError }
            var parser = CalcParser(tokens: try CalcToken.droppingCurrency(tokens), variables: variables, run: run)
            let value = try parser.line()
            guard let shown = Calc.format(value) else { throw CalcError("too large") }
            if let name { variables[name] = .value(value, warn: parser.warn) }
            if isSum {
                run = Run()
            } else {
                run.total += value
                run.warn = run.warn || parser.warn
            }
            return Calc.Line(kind: isSum ? .sum : .value, text: parser.warn ? shown + " ⚠" : shown, copy: shown)
        } catch {
            if let name, !CalcParser.reserved.contains(name) { variables[name] = .failed }
            if isSum {
                run = Run()
            } else {
                run.warn = true  // skipped by the next sum
            }
            return Calc.Line(kind: .error, text: error.message)
        }
    }

    /// The line without a trailing ` // text` comment, trimmed.
    private static func withoutComment(_ line: [Unicode.Scalar]) -> ArraySlice<Unicode.Scalar> {
        let comment = line.indices.first {
            line[$0].isCalcSpace && line[($0 + 1)...].starts(with: ["/", "/"])
        }
        let text = line[..<(comment ?? line.endIndex)].drop(while: \.isCalcSpace)
        return text.prefix((text.lastIndex { !$0.isCalcSpace } ?? text.startIndex - 1) + 1 - text.startIndex)
    }
}

private struct CalcError: Error {
    let message: String

    init(_ message: String) { self.message = message }

    static func cantRead(_ raw: String) -> CalcError { CalcError("can’t read “\(raw)”") }
}

// MARK: - Tokens

private enum CalcToken {
    case number(Double, raw: String)
    /// `spaced`: after whitespace (or at the start), so it can be a label.
    case name(String, spaced: Bool)
    /// `op` is `raw` with the typographic minus as `-`.
    case op(Unicode.Scalar, raw: String)
    case currency(String)

    var raw: String {
        switch self {
        case .number(_, let raw), .name(let raw, _), .op(_, let raw), .currency(let raw): raw
        }
    }

    var isNumber: Bool { if case .number = self { true } else { false } }

    func isOperator(_ wanted: Unicode.Scalar) -> Bool { if case .op(wanted, _) = self { true } else { false } }

    /// The line's tokens, up to the first character that doesn't read (the error).
    static func tokenize(_ text: ArraySlice<Unicode.Scalar>) -> ([CalcToken], CalcError?) {
        var tokens: [CalcToken] = []
        var rest = text
        while let c = rest.first {
            if c.isCalcSpace {
                rest = rest.dropFirst()
                continue
            }
            var taken = rest.prefix(1)
            if c.isCalcDigit {
                taken = rest.prefix(numberLength(rest))
                guard let value = readNumber(taken) else { return (tokens, .cantRead(string(taken))) }
                tokens.append(.number(value, raw: string(taken)))
            } else if c == "_" || c.isCalcLetter {
                taken = rest.prefix { $0 == "_" || $0.isCalcLetter || $0.isCalcDigit }
                let spaced = rest.startIndex == text.startIndex || text[rest.startIndex - 1].isCalcSpace
                tokens.append(.name(string(taken), spaced: spaced))
            } else if c.properties.generalCategory == .currencySymbol {
                tokens.append(.currency(string(taken)))
            } else if c == "−" {
                tokens.append(.op("-", raw: string(taken)))
            } else if "+-*/^()%=".unicodeScalars.contains(c) {
                tokens.append(.op(c, raw: string(taken)))
            } else {
                return (tokens, .cantRead(string(taken)))
            }
            rest = rest.dropFirst(taken.count)
        }
        return (tokens, nil)
    }

    /// Currency symbols are labels next to a number (`€ 120`, `$5`, `120 €`): dropped.
    static func droppingCurrency(_ tokens: ArraySlice<CalcToken>) throws(CalcError) -> [CalcToken] {
        var out: [CalcToken] = []
        for (index, token) in zip(tokens.indices, tokens) {
            guard case .currency(let raw) = token else {
                out.append(token)
                continue
            }
            let after = tokens[(index + 1)...].first?.isNumber == true
            guard after || tokens[..<index].last?.isNumber == true else { throw .cantRead(raw) }
        }
        return out
    }

    /// How many scalars the number at the start of `s` spans: digits, grouping spaces only in 3-digit
    /// groups after a 1–3 digit lead, then `.`/`,` parts.
    private static func numberLength(_ s: ArraySlice<Unicode.Scalar>) -> Int {
        func digits(_ at: Int) -> Int { s[at...].prefix(while: \.isCalcDigit).count }
        var end = s.startIndex + digits(s.startIndex)
        if end - s.startIndex <= 3 {
            while end < s.endIndex, s[end].isCalcGroupSpace, digits(end + 1) == 3 { end += 4 }
        }
        while end < s.endIndex, s[end] == "." || s[end] == ",", digits(end + 1) > 0 { end += 1 + digits(end + 1) }
        return end - s.startIndex
    }

    /// A number as typed: `.` and `,` are both decimal separators; with both, the last one is and the
    /// others group thousands (in 3s, like spaces). `nil` when it doesn't read.
    private static func readNumber(_ raw: ArraySlice<Unicode.Scalar>) -> Double? {
        let plain = raw.filter { !$0.isCalcGroupSpace }
        guard let point = plain.lastIndex(where: { !$0.isCalcDigit }) else { return Double(string(plain[...])) }
        let integer = plain[..<point]
        if let group = integer.first(where: { !$0.isCalcDigit }) {
            let parts = integer.split(omittingEmptySubsequences: false) { !$0.isCalcDigit }
            guard plain.count == raw.count, !integer.contains(plain[point]), group != plain[point],
                parts[0].count <= 3, parts.dropFirst().allSatisfy({ $0.count == 3 })
            else { return nil }
        }
        return Double("\(string(integer.filter(\.isCalcDigit)[...])).\(string(plain[(point + 1)...]))")
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        String(String.UnicodeScalarView(scalars))
    }
}

extension Unicode.Scalar {
    /// JavaScript's `\s`.
    fileprivate var isCalcSpace: Bool {
        switch value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    fileprivate var isCalcGroupSpace: Bool { self == " " || self == "\u{a0}" || self == "\u{202f}" }

    /// `0`–`9` only: `٣` is not a digit here, as on the Mac.
    fileprivate var isCalcDigit: Bool { ("0"..."9").contains(self) }

    /// `\p{L}`.
    fileprivate var isCalcLetter: Bool {
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }
}

// MARK: - Parser

/// Recursive descent over one line's tokens.
private struct CalcParser {
    static let reserved: Set<String> = ["sum", "of"]
    /// Far beyond real formulas, and well within a background thread's 512 KB stack in Debug.
    private static let maxDepth = 100

    /// A partial result: `isPercent` while it is a bare `N%`, which `+`, `-`, `*` and `/` read specially.
    private struct Value {
        var value: Double
        var isPercent = false

        var plain: Double { isPercent ? value / 100 : value }
    }

    private var tokens: ArraySlice<CalcToken>
    private let variables: [String: CalcEvaluator.Binding]
    private let run: CalcEvaluator.Run
    private var depth = 0
    /// Read a flagged variable or sum.
    private(set) var warn = false

    init(tokens: [CalcToken], variables: [String: CalcEvaluator.Binding], run: CalcEvaluator.Run) {
        self.tokens = tokens[...]
        self.variables = variables
        self.run = run
    }

    /// Consumes `op` if it is next.
    private mutating func take(_ op: Unicode.Scalar) -> Bool {
        guard tokens.first?.isOperator(op) == true else { return false }
        tokens.removeFirst()
        return true
    }

    private var unexpected: CalcError { tokens.first.map { .cantRead($0.raw) } ?? CalcError("incomplete") }

    /// The whole line: an expression, maybe followed by one label word set apart by a space
    /// (`1200 kr`); a word glued on (`1e3`, `2x`) is an error, not a label.
    mutating func line() throws(CalcError) -> Double {
        let result = try expression().plain
        guard let next = tokens.first else { return result }
        guard tokens.count == 1, case .name(let label, spaced: true) = next, !Self.reserved.contains(label) else {
            throw unexpected
        }
        if variables[label] != nil { throw CalcError("\(label) is a variable") }
        return result
    }

    private mutating func expression() throws(CalcError) -> Value {
        var left = try term()
        while true {
            let sign: Double
            if take("+") { sign = 1 } else if take("-") { sign = -1 } else { return left }
            let right = try term()
            // `x + 10%` is x·1.1, `x - 10%` is x·0.9.
            left = Value(
                value: right.isPercent
                    ? left.plain * (1 + (sign * right.value) / 100) : left.plain + sign * right.value)
        }
    }

    private mutating func term() throws(CalcError) -> Value {
        var left = try unary()
        while true {
            if take("*") {
                left = Value(value: left.plain * (try unary().plain))
            } else if take("/") {
                let right = try unary().plain
                if right == 0 { throw CalcError("÷ 0") }
                left = Value(value: left.plain / right)
            } else {
                return left
            }
        }
    }

    /// Below `^`, so `-2 ^ 2` is -4. All recursion passes here, so this is where it is limited: a stack
    /// overflow would crash the app.
    private mutating func unary() throws(CalcError) -> Value {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else { throw CalcError("too nested") }
        if take("-") {
            var inner = try unary()
            inner.value.negate()
            return inner
        }
        if take("+") { return try unary() }
        return try power()
    }

    /// Right-associative: `2 ^ 3 ^ 2` is 2⁹.
    private mutating func power() throws(CalcError) -> Value {
        let base = try percent()
        guard take("^") else { return base }
        let exponent = try unary().plain
        // JavaScript gives NaN where C's `pow` gives 1.
        if exponent.isNaN || (exponent.isInfinite && base.plain.magnitude == 1) { return Value(value: .nan) }
        return Value(value: pow(base.plain, exponent))
    }

    /// `N%` and `N% of x`.
    private mutating func percent() throws(CalcError) -> Value {
        let value = try primary()
        guard take("%") else { return Value(value: value) }
        if case .name("of", _)? = tokens.first {
            tokens.removeFirst()
            return Value(value: (value / 100) * (try unary().plain))
        }
        return Value(value: value, isPercent: true)
    }

    private mutating func primary() throws(CalcError) -> Double {
        switch tokens.first {
        case .number(let value, _)?:
            tokens.removeFirst()
            return value
        case .name(let name, _)? where name != "of":
            tokens.removeFirst()
            if name == "sum" {
                warn = warn || run.warn
                return run.total
            }
            switch variables[name] {
            case nil: throw CalcError("unknown: \(name)")
            case .failed?: throw CalcError("\(name) has an error")
            case .value(let value, let flagged)?:
                warn = warn || flagged
                return value
            }
        default:
            guard take("(") else { throw unexpected }
            let inner = try expression().plain
            guard take(")") else { throw unexpected }
            return inner
        }
    }
}
