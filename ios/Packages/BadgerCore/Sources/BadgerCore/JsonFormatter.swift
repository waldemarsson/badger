import Foundation

/// Lossless JSON Format / Minify / lint for JSON notes, ported from
/// `src/lib/json-format.ts`; both pass `tests/fixtures/jsonc-cases.json`. A token-based validator
/// (RFC 8259 plus comments and one trailing comma per object or array) copies every string, key and
/// number as written, so big integers (`> 2^53`), number spelling (`1.0`, `1e5`), escapes and
/// duplicate keys survive. Positions count UTF-16 units, like the Mac editor.
public enum JsonFormatter {
    /// The first syntax error: its UTF-16 offset and 1-based line and column.
    public struct SyntaxError: Error, Equatable, Sendable, CustomStringConvertible {
        public var offset: Int
        public var line: Int
        public var col: Int

        /// `Invalid JSON: line 3, col 7`.
        public var message: String { "Invalid JSON: line \(line), col \(col)" }
        public var description: String { message }
    }

    /// Pretty-prints with a 2-space indent; empty `{}` and `[]` stay compact, comments and trailing
    /// commas stay.
    public static func format(_ text: String) -> Result<String, SyntaxError> {
        let units = Array(text.utf16)
        return tokens(units).map { pretty(units, $0) }
    }

    /// Removes insignificant whitespace, comments and trailing commas: the result is plain JSON.
    public static func minify(_ text: String) -> Result<String, SyntaxError> {
        let units = Array(text.utf16)
        return tokens(units).map { compact(units, $0) }
    }

    /// The editor's inline error: `nil` for valid JSON and for blank text (a fresh JSON note).
    public static func lint(_ text: String) -> SyntaxError? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if case .failure(let error) = tokens(Array(text.utf16)) { return error }
        return nil
    }

    // MARK: Tokens

    private enum Kind {
        /// `verbatim` is a string, number or literal.
        case open, close, comma, colon, verbatim, lineComment, blockComment

        var isComment: Bool { self == .lineComment || self == .blockComment }
    }

    private struct Token {
        var kind: Kind
        /// Whether the source has a line break between the previous token and this one.
        var newline: Bool
        var range: Range<Int>
    }

    private static let quote = UInt16(UInt8(ascii: "\""))
    private static let slash = UInt16(UInt8(ascii: "/"))
    private static let backslash = UInt16(UInt8(ascii: "\\"))

    private static func pretty(_ units: [UInt16], _ list: [Token]) -> String {
        var out: [UInt16] = []
        out.reserveCapacity(units.count + units.count / 4)
        var depth = 0
        for (index, token) in list.enumerated() {
            if token.kind == .close { depth -= 1 }
            switch gap(list, index) {
            case .none: break
            case .space: out.append(32)
            case .newline:
                out.append(10)
                out.append(contentsOf: repeatElement(32, count: depth * 2))
            }
            if token.kind == .blockComment {
                out.append(contentsOf: blockComment(units[token.range], indent: depth * 2))
            } else {
                out.append(contentsOf: units[token.range])
            }
            if token.kind == .open { depth += 1 }
        }
        return String(decoding: out, as: UTF16.self)
    }

    private static func compact(_ units: [UInt16], _ list: [Token]) -> String {
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        // A comma waits for the next token, which tells whether it is a trailing one.
        var comma = false
        for token in list where !token.kind.isComment {
            if comma, token.kind != .close { out.append(44) }
            comma = token.kind == .comma
            if !comma { out.append(contentsOf: units[token.range]) }
        }
        return String(decoding: out, as: UTF16.self)
    }

    private enum Gap {
        case none, space, newline
    }

    /// What Format puts between tokens `index - 1` and `index`.
    private static func gap(_ list: [Token], _ index: Int) -> Gap {
        if index == 0 { return .none }
        let before = list[index - 1].kind
        let token = list[index]
        if before == .lineComment { return .newline }
        switch token.kind {
        case .lineComment, .blockComment: return token.newline || leadsValue(list, index) ? .newline : .space
        case .comma, .colon: return .none
        case .close: return before == .open ? .none : .newline  // Empty stays compact.
        case .open, .verbatim:
            if before == .colon { return .space }
            if before == .blockComment { return token.newline ? .newline : .space }
            return .newline
        }
    }

    /// `1, /* two */ 2`: the comment at `index` belongs to what follows it on its line, not to what it follows.
    private static func leadsValue(_ list: [Token], _ index: Int) -> Bool {
        let before = list[index - 1].kind
        guard before == .comma || before == .open else { return false }
        var next = index
        while next < list.count, list[next].kind == .blockComment {
            next += 1
            if next < list.count, list[next].newline { return false }
        }
        guard next < list.count, list[next].kind != .lineComment else { return false }
        return !(before == .comma && list[next].kind == .close)
    }

    /// A block comment as written, except that a `*`-aligned one stays aligned at `indent` and line
    /// breaks become `\n`, as in the Mac editor.
    private static func blockComment(_ comment: ArraySlice<UInt16>, indent: Int) -> [UInt16] {
        guard comment.contains(where: isBreak) else { return Array(comment) }
        let text = String(decoding: comment, as: UTF16.self)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.utf16.split(separator: 10, omittingEmptySubsequences: false)
        let rest = lines.dropFirst().map { $0.drop(while: isSpace) }
        guard rest.allSatisfy({ $0.first == 42 }) else { return Array(text.utf16) }
        var out = Array(lines[0])
        for line in rest {
            out.append(10)
            out.append(contentsOf: repeatElement(32, count: indent + 1))
            out.append(contentsOf: line)
        }
        return out
    }

    /// A line break; the Mac editor reads `\r` and `\r\n` as one too.
    private static func isBreak(_ c: UInt16) -> Bool { c == 10 || c == 13 }

    /// JavaScript's `\s`, which the Mac aligns comments with.
    private static func isSpace(_ c: UInt16) -> Bool {
        switch c {
        case 9...13, 32, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    private enum State {
        case value, arrayValueOrEnd, keyOrEnd, colon, afterValue
    }

    /// Validates `units` into tokens, or the first error's position.
    private static func tokens(_ units: [UInt16]) -> Result<[Token], SyntaxError> {
        var out: [Token] = []
        var stack: [UInt16] = []
        var state = State.value
        var pos = 0
        let end = units.count
        var newline = false
        func add(_ kind: Kind, to stop: Int) {
            out.append(Token(kind: kind, newline: newline, range: pos..<stop))
            newline = false
            pos = stop
        }
        func fail(_ at: Int) -> Result<[Token], SyntaxError> { .failure(locate(units, at)) }
        while true {
            while pos < end, units[pos] == 32 || units[pos] == 9 || units[pos] == 10 || units[pos] == 13 {
                if isBreak(units[pos]) { newline = true }
                pos += 1
            }
            let c: UInt16? = pos < end ? units[pos] : nil
            if c == slash {
                guard let (kind, stop) = commentEnd(units, pos) else { return fail(pos) }
                add(kind, to: stop)
                continue
            }
            switch state {
            case .value, .arrayValueOrEnd:
                if state == .arrayValueOrEnd, c == 93 {
                    add(.close, to: pos + 1)
                    stack.removeLast()
                    state = .afterValue
                    continue
                }
                switch c {
                case 123?, 91?:
                    stack.append(units[pos])
                    state = c == 123 ? .keyOrEnd : .arrayValueOrEnd
                    add(.open, to: pos + 1)
                case quote?:
                    guard let stop = stringEnd(units, pos) else { return fail(pos) }
                    add(.verbatim, to: stop)
                    state = .afterValue
                case let digit? where digit == 45 || (48...57).contains(digit):
                    guard let stop = numberEnd(units, pos) else { return fail(pos) }
                    add(.verbatim, to: stop)
                    state = .afterValue
                case 116?, 102?, 110?:
                    let word = units[pos] == 116 ? "true" : units[pos] == 102 ? "false" : "null"
                    let literal = Array(word.utf16)
                    guard pos + literal.count <= end, Array(units[pos..<(pos + literal.count)]) == literal else {
                        return fail(pos)
                    }
                    add(.verbatim, to: pos + literal.count)
                    state = .afterValue
                default:
                    return fail(pos)
                }
            case .keyOrEnd:
                if c == 125 {
                    add(.close, to: pos + 1)
                    stack.removeLast()
                    state = .afterValue
                    continue
                }
                guard c == quote, let stop = stringEnd(units, pos) else { return fail(pos) }
                add(.verbatim, to: stop)
                state = .colon
            case .colon:
                guard c == 58 else { return fail(pos) }
                add(.colon, to: pos + 1)
                state = .value
            case .afterValue:
                guard let top = stack.last else {
                    return pos == end ? .success(out) : fail(pos)
                }
                if c == 44 {
                    add(.comma, to: pos + 1)
                    state = top == 123 ? .keyOrEnd : .arrayValueOrEnd
                } else if c == (top == 123 ? 125 : 93) {
                    add(.close, to: pos + 1)
                    stack.removeLast()
                } else {
                    return fail(pos)
                }
            }
        }
    }

    /// The comment starting at `start` and its end; `nil` for a lone `/` or an unclosed block comment.
    private static func commentEnd(_ units: [UInt16], _ start: Int) -> (Kind, Int)? {
        guard start + 1 < units.count else { return nil }
        var pos = start + 2
        switch units[start + 1] {
        case slash:
            while pos < units.count, !isBreak(units[pos]) { pos += 1 }
            return (.lineComment, pos)
        case 42:
            while pos + 1 < units.count {
                if units[pos] == 42, units[pos + 1] == slash { return (.blockComment, pos + 2) }
                pos += 1
            }
            return nil
        default:
            return nil
        }
    }

    /// The end of the string starting at `start`, `nil` when it is unterminated or invalid.
    private static func stringEnd(_ units: [UInt16], _ start: Int) -> Int? {
        var pos = start + 1
        while pos < units.count {
            let c = units[pos]
            if c == quote { return pos + 1 }
            if c < 0x20 { return nil }
            if c == backslash {
                guard pos + 1 < units.count else { return nil }
                let escape = units[pos + 1]
                if escape == 117 {  // \uXXXX
                    guard pos + 5 < units.count,
                        units[(pos + 2)...(pos + 5)].allSatisfy({ isHex($0) })
                    else { return nil }
                    pos += 6
                    continue
                }
                guard "\"\\/bfnrt".utf16.contains(escape) else { return nil }
                pos += 2
                continue
            }
            pos += 1
        }
        return nil
    }

    private static func isHex(_ c: UInt16) -> Bool {
        (48...57).contains(c) || (65...70).contains(c) || (97...102).contains(c)
    }

    /// `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?` from `start`; `nil` when malformed.
    private static func numberEnd(_ units: [UInt16], _ start: Int) -> Int? {
        var pos = start
        func digits() -> Int {
            let from = pos
            while pos < units.count && (48...57).contains(units[pos]) { pos += 1 }
            return pos - from
        }
        if units[pos] == 45 { pos += 1 }
        guard pos < units.count, (48...57).contains(units[pos]) else { return nil }
        if units[pos] == 48 { pos += 1 } else { _ = digits() }
        if pos < units.count && units[pos] == 46 {
            pos += 1
            guard digits() > 0 else { return nil }
        }
        if pos < units.count && (units[pos] == 101 || units[pos] == 69) {
            pos += 1
            if pos < units.count && (units[pos] == 43 || units[pos] == 45) { pos += 1 }
            guard digits() > 0 else { return nil }
        }
        return pos
    }

    private static func locate(_ units: [UInt16], _ offset: Int) -> SyntaxError {
        var line = 1
        var lineStart = 0
        for index in 0..<min(offset, units.count) where units[index] == 10 {
            line += 1
            lineStart = index + 1
        }
        return SyntaxError(offset: offset, line: line, col: offset - lineStart + 1)
    }
}
