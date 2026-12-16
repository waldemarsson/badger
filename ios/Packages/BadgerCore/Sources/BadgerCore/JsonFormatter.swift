import Foundation

/// Lossless JSON Format / Minify / lint for JSON notes and the scratchpad, ported from
/// `src/lib/json-format.ts`. A token-based RFC 8259 validator copies every string, key and number
/// as written, so big integers (`> 2^53`), number spelling (`1.0`, `1e5`), escapes and duplicate
/// keys survive. Positions count UTF-16 units, like the Mac editor.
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

    /// Pretty-prints with a 2-space indent; empty `{}` and `[]` stay compact.
    public static func format(_ text: String) -> Result<String, SyntaxError> {
        print(text, pretty: true)
    }

    /// Removes all insignificant whitespace.
    public static func minify(_ text: String) -> Result<String, SyntaxError> {
        print(text, pretty: false)
    }

    /// The editor's inline error: `nil` for valid JSON and for blank text (a fresh JSON note).
    public static func lint(_ text: String) -> SyntaxError? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if case .failure(let error) = tokens(Array(text.utf16)) { return error }
        return nil
    }

    // MARK: Tokens

    private enum Token {
        case open(UInt16)
        case close(UInt16)
        case comma
        case colon
        /// A string, number or literal, copied verbatim.
        case verbatim(Range<Int>)
    }

    private static let quote = UInt16(UInt8(ascii: "\""))
    private static let backslash = UInt16(UInt8(ascii: "\\"))

    private static func print(_ text: String, pretty: Bool) -> Result<String, SyntaxError> {
        let units = Array(text.utf16)
        let list: [Token]
        switch tokens(units) {
        case .failure(let error): return .failure(error)
        case .success(let found): list = found
        }
        var out: [UInt16] = []
        out.reserveCapacity(units.count + units.count / 4)
        var depth = 0
        func newline() {
            out.append(10)
            out.append(contentsOf: repeatElement(32, count: depth * 2))
        }
        var index = 0
        while index < list.count {
            switch list[index] {
            case .open(let bracket):
                let closing: UInt16 = bracket == 123 ? 125 : 93
                out.append(bracket)
                if index + 1 < list.count, case .close = list[index + 1] {
                    out.append(closing)  // Empty stays compact.
                    index += 1
                } else {
                    depth += 1
                    if pretty { newline() }
                }
            case .close(let bracket):
                depth -= 1
                if pretty { newline() }
                out.append(bracket)
            case .comma:
                out.append(44)
                if pretty { newline() }
            case .colon:
                out.append(58)
                if pretty { out.append(32) }
            case .verbatim(let range):
                out.append(contentsOf: units[range])
            }
            index += 1
        }
        return .success(String(decoding: out, as: UTF16.self))
    }

    private enum State {
        case value, arrayValueOrEnd, keyOrEnd, key, colon, afterValue
    }

    /// Validates `units` into tokens, or the first error's position.
    private static func tokens(_ units: [UInt16]) -> Result<[Token], SyntaxError> {
        var out: [Token] = []
        var stack: [UInt16] = []
        var state = State.value
        var pos = 0
        let end = units.count
        func fail(_ at: Int) -> Result<[Token], SyntaxError> { .failure(locate(units, at)) }
        while true {
            while pos < end, units[pos] == 32 || units[pos] == 9 || units[pos] == 10 || units[pos] == 13 { pos += 1 }
            let c: UInt16? = pos < end ? units[pos] : nil
            switch state {
            case .value, .arrayValueOrEnd:
                if state == .arrayValueOrEnd, c == 93 {
                    out.append(.close(93))
                    stack.removeLast()
                    pos += 1
                    state = .afterValue
                    continue
                }
                switch c {
                case 123?, 91?:
                    out.append(.open(units[pos]))
                    stack.append(units[pos])
                    pos += 1
                    state = units[pos - 1] == 123 ? .keyOrEnd : .arrayValueOrEnd
                case quote?:
                    guard let stop = stringEnd(units, pos) else { return fail(pos) }
                    out.append(.verbatim(pos..<stop))
                    pos = stop
                    state = .afterValue
                case let digit? where digit == 45 || (48...57).contains(digit):
                    guard let stop = numberEnd(units, pos) else { return fail(pos) }
                    out.append(.verbatim(pos..<stop))
                    pos = stop
                    state = .afterValue
                case 116?, 102?, 110?:
                    let word = units[pos] == 116 ? "true" : units[pos] == 102 ? "false" : "null"
                    let literal = Array(word.utf16)
                    guard pos + literal.count <= end, Array(units[pos..<(pos + literal.count)]) == literal else {
                        return fail(pos)
                    }
                    out.append(.verbatim(pos..<(pos + literal.count)))
                    pos += literal.count
                    state = .afterValue
                default:
                    return fail(pos)
                }
            case .keyOrEnd, .key:
                if state == .keyOrEnd, c == 125 {
                    out.append(.close(125))
                    stack.removeLast()
                    pos += 1
                    state = .afterValue
                    continue
                }
                guard c == quote, let stop = stringEnd(units, pos) else { return fail(pos) }
                out.append(.verbatim(pos..<stop))
                pos = stop
                state = .colon
            case .colon:
                guard c == 58 else { return fail(pos) }
                out.append(.colon)
                pos += 1
                state = .value
            case .afterValue:
                guard let top = stack.last else {
                    return pos == end ? .success(out) : fail(pos)
                }
                if c == 44 {
                    out.append(.comma)
                    pos += 1
                    state = top == 123 ? .key : .value
                } else if c == (top == 123 ? 125 : 93) {
                    out.append(.close(units[pos]))
                    stack.removeLast()
                    pos += 1
                } else {
                    return fail(pos)
                }
            }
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
