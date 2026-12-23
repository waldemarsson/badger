import Foundation
import Testing

@testable import BadgerCore

/// The shared Mac/iOS parser case tables in `tests/fixtures/`, read in place from the repo root.
struct ParserFixtureTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // BadgerCoreTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // BadgerCore
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // ios
        .deletingLastPathComponent()  // repo root
        .appendingPathComponent("tests/fixtures")

    struct FrontmatterCase: Decodable {
        let name: String
        let md: String
        let body: String
        let tags: [String]
        let aliases: [String]
    }

    struct NoteLinksCases: Decodable {
        let extract: [ExtractCase]
    }

    struct ExtractCase: Decodable {
        let name: String
        let md: String
        let refs: [ExpectedRef]
    }

    struct ExpectedRef: Decodable, Equatable, CustomStringConvertible {
        let kind: String
        let target: String
        let text: String
        var title: String?
        var alias: String?

        var description: String { "\(kind) \(target) “\(text)” title=\(title ?? "-") alias=\(alias ?? "-")" }
    }

    struct PhraseCase: Codable, Equatable, Sendable {
        let now: String
        let input: String
        let title: String
        let date: String?
        let time: String?
        let `repeat`: String
        var weekdays: [Int]?
        var monthDay: Int?
        let highlights: [String]
    }

    static func load<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: fixtures.appendingPathComponent(name)))
    }

    static func frontmatterCases() throws -> [FrontmatterCase] {
        try load("frontmatter-cases.json", as: [FrontmatterCase].self)
    }

    static func noteLinkCases() throws -> [ExtractCase] {
        try load("note-links-cases.json", as: NoteLinksCases.self).extract
    }

    static func phraseCases() throws -> [PhraseCase] {
        try load("time-phrases-cases.json", as: [String: [PhraseCase]].self).sorted { $0.key < $1.key }
            .flatMap(\.value)
    }

    @Test func fixtureTablesAreFoundAndNonEmpty() throws {
        #expect(try Self.phraseCases().count == 225)
        #expect(try Self.frontmatterCases().count == 10)
        #expect(try Self.noteLinkCases().count == 21)
    }

    @Test(arguments: try frontmatterCases().map(\.name))
    func frontmatterMatchesSharedCase(_ name: String) throws {
        let cases = try Self.frontmatterCases()
        let c = try #require(cases.first { $0.name == name })
        #expect(FrontmatterParser.body(of: c.md) == c.body)
        #expect(FrontmatterParser.tags(c.md) == c.tags)
        #expect(FrontmatterParser.aliases(c.md) == c.aliases)
    }

    @Test(arguments: try noteLinkCases().map(\.name))
    func noteLinksMatchSharedCase(_ name: String) throws {
        let cases = try Self.noteLinkCases()
        let c = try #require(cases.first { $0.name == name })
        let src = Array(c.md.unicodeScalars)
        let actual = NoteLinksExtractor.extract(c.md).map { ref in
            ExpectedRef(
                kind: ref.kind.rawValue, target: ref.target, text: FrontmatterParser.string(src, ref.range),
                title: ref.kind == .link ? FrontmatterParser.string(src, ref.targetRange) : nil, alias: ref.alias)
        }
        #expect(actual == c.refs)
    }

    /// Every case of the table the Mac runs too (`tests/time-phrases.test.mjs`).
    @Test(arguments: try phraseCases())
    func phrasesMatchSharedCase(_ c: PhraseCase) throws {
        let analysis = TimePhrases.analyzeReminder(c.input, now: try #require(LocalDateTime(c.now)))
        var actual = PhraseCase(
            now: c.now, input: c.input, title: "", date: nil, time: nil, repeat: "none",
            highlights: analysis.phrases.map(\.text))
        switch analysis.parsed {
        case .parsed(let due):
            actual = PhraseCase(
                now: c.now, input: c.input, title: due.text, date: due.remindAt.date.description,
                time: due.hasTime ? due.remindAt.timeOfDay.description : nil, repeat: due.repeatKind.rawValue,
                weekdays: due.weekdays.isEmpty ? nil : due.weekdays, monthDay: due.monthDay,
                highlights: actual.highlights)
        case .noTime(let text), .noText(let text):
            actual = PhraseCase(
                now: c.now, input: c.input, title: text, date: nil, time: nil, repeat: "none",
                highlights: actual.highlights)
        }
        #expect(actual == c)
    }
}
