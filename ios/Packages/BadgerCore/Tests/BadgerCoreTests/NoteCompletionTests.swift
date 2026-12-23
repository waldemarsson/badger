import Foundation
import Testing

@testable import BadgerCore

/// `#tag` and `[[wikilink]]` suggestions. `^` marks the cursor.
struct NoteCompletionTests {
    private let targets = NoteLinkTargets(
        titles: ["Weekly sync", "Sync log", "Async ideas", "Plan", "Åre 🎿", "Zebra"], ownTitle: "My week",
        tags: ["meeting", "northwind", "northwind/checkout", "wind", "task/3", "issue/12", "task/home", "åre"])

    private func complete(_ start: String, tagKey: Bool = false) -> NoteCompletion? {
        let (text, selection) = markedText(start)
        return NoteCompletion(text: text, cursor: selection.lowerBound, afterTagKey: tagKey, targets: targets)
    }

    private func labels(_ start: String, tagKey: Bool = false) -> [String] {
        complete(start, tagKey: tagKey)?.suggestions.map(\.label) ?? []
    }

    private func choose(_ suggestion: NoteSuggestion, in start: String, tagKey: Bool = false) throws -> String {
        let edit = try #require(complete(start, tagKey: tagKey), "nothing offered for \(start)").choose(suggestion)
        return marked(edit.applied(to: markedText(start).text), edit.selection)
    }

    // MARK: AC6

    @Test func linksOpenAtOnceAndRankTitles() {
        let all = ["Async ideas", "Plan", "Sync log", "Weekly sync", "Zebra", "Åre 🎿"]
        #expect(Set(labels("[[^")) == Set(all))
        #expect(labels("[[^").filter { $0 != "Åre 🎿" } == all.filter { $0 != "Åre 🎿" })
        #expect(labels("[[^]]").count == 6)
        // Start, then a word's start, then anywhere.
        #expect(labels("Hej 🎉 [[sync^") == ["Sync log", "Weekly sync", "Async ideas", "Create “sync”"])
        #expect(labels("[[ÅR^") == ["Åre 🎿", "Create “ÅR”"])
        #expect(labels("[[ plan ^") == ["Plan"])
        #expect(labels("[[New idea^") == ["Create “New idea”"])
    }

    @Test func theOpenNoteIsNeitherOfferedNorCreated() {
        #expect(labels("[[my^") == ["Create “my”"])
        #expect(labels("[[my week^") == [])
    }

    @Test func aTitleTheAppRefusesIsNotOffered() {
        #expect(labels("[[a`b^") == [])
        #expect(labels("[[" + String(repeating: "x", count: 201) + "^") == [])
    }

    @Test func linksStayClosedElsewhere() {
        for start in ["[^", "[[a]]^", "[[a|^", "[[a#^", "![[a^", "\\[[a^", "`[[a^", "[[[a^", "[[\n^"] {
            #expect(complete(start) == nil, "\(start)")
        }
    }

    // MARK: AC7

    @Test func tagsOpenFromTheFirstCharacterAndRank() {
        #expect(labels("Å 🎉 #wind^") == ["#wind", "#northwind", "#northwind/checkout"])
        #expect(labels("(#check^") == ["#northwind/checkout"])
        #expect(labels("#NORTHWIND^") == ["#northwind", "#northwind/checkout"])
        #expect(labels("- [ ] #å^") == ["#åre"])
        for start in ["#^", "# ^", "# Heading^", "##^", "##a^", "a#wind^", "x/#wind^", "see #^", "#zzz^", "[a](#wind^"]
        {
            #expect(complete(start) == nil, "\(start)")
        }
    }

    @Test func theTagKeyOpensTheListAtOnce() {
        #expect(
            Set(labels("x #^", tagKey: true)) == [
                "#meeting", "#northwind", "#northwind/checkout", "#task/home", "#wind", "#åre",
            ])
        #expect(complete("a#^", tagKey: true) == nil)
        #expect(complete("# ^", tagKey: true) == nil)
        #expect(complete("##^", tagKey: true) == nil)
    }

    @Test func unsavedTagsAreOfferedButNotTheOneBeingTyped() {
        #expect(labels("#mötesrum and #Möte\n#möt^") == ["#möte", "#mötesrum"])
        #expect(labels("---\ntags: [budget]\n---\n#bud^") == ["#budget"])
        #expect(labels("#bud^") == [])
        #expect(labels("`#budget` #bud^") == [])
        #expect(labels("`#budget` `#budget`\n`#budget` #budget\n#bud^") == ["#budget"])
        #expect(labels("**#budget** #bud^") == ["#budget"])
    }

    @Test func entityTagsAreNotOffered() {
        #expect(labels("#task/42 #task^") == ["#task/home"])
        #expect(labels("#issue^") == [])
    }

    // MARK: AC8

    @Test func choosingReplacesWhatWasTyped() throws {
        let sync = NoteSuggestion.note(title: "Weekly sync")
        #expect(try choose(sync, in: "Åsa 👩‍👩‍👧 [[we^ later") == "Åsa 👩‍👩‍👧 [[Weekly sync]]^ later")
        #expect(try choose(sync, in: "Åsa 👩‍👩‍👧 [[we^]] later") == "Åsa 👩‍👩‍👧 [[Weekly sync]]^ later")
        #expect(try choose(sync, in: "[[we^] later") == "[[Weekly sync]]^ later")
        #expect(try choose(sync, in: "[[^") == "[[Weekly sync]]^")
        #expect(try choose(sync, in: "a\n[[we^\nb [[Plan]]") == "a\n[[Weekly sync]]^\nb [[Plan]]")
        #expect(try choose(sync, in: "[[we^ and [[Plan]]") == "[[Weekly sync]]^ and [[Plan]]")
        #expect(try choose(.create(title: "New idea"), in: "å [[New idea^]]") == "å [[New idea]]^")
        #expect(try choose(.tag("wind"), in: "Å 🎉 #wi^, x") == "Å 🎉 #wind^, x")
        #expect(try choose(.tag("wind"), in: "Å 🎉 #^ x", tagKey: true) == "Å 🎉 #wind^ x")
    }

    @Test func choosingInsideAClosedLinkReplacesItsTitle() throws {
        let sync = NoteSuggestion.note(title: "Weekly sync")
        #expect(try choose(sync, in: "a [[Pl^an]] b") == "a [[Weekly sync]]^ b")
        #expect(try choose(sync, in: "a [[Pl^an|the plan]] b") == "a [[Weekly sync|the plan]]^ b")
        #expect(try choose(sync, in: "| [[Pl^an\\|x]] | b |") == "| [[Weekly sync\\|x]]^ | b |")
    }

    @Test func aTagIsNotCompletedInFrontOfAWord() {
        #expect(complete("#wi^nd") == nil)
        #expect(complete("#^word", tagKey: true) == nil)
    }

    // MARK: AC9

    @Test(arguments: [
        "```\n#wind^\n```", "```\n#wind^", "~~~ #wind^", "text\n\n    #wind^", "`#wind^`", "` #wind^",
        "a `code\n#wind^ more` b", "https://x.se/ (`a #wind^`", "https://x.se/(#wind^", "see https://x.se/#wind^",
        "<https://x.se/(#wind^>", "\\#wind^", "x \\#wind^", "> ```\n> #wind^\n> ```", "```calc\n#^\n```",
    ])
    func tagsAreNotOfferedInCodeOrURLs(start: String) {
        #expect(complete(start, tagKey: true) == nil)
    }

    @Test(arguments: [
        "```\n[[we^\n```", "```calc\n[[^]]\n```", "text\n\n    [[we^", "`[[we^`", "a `code\n[[we^ more` b",
        "https://x.se/[[we^", "\\[[we^", "| a |\n| - |\n| `x [[we^` |",
    ])
    func linksAreNotOfferedInCodeOrURLs(start: String) {
        #expect(complete(start) == nil)
    }

    @Test(arguments: [
        "```\ncode\n```\n#wind^", "`code` #wind^", "- a\n    #wind^", "https://x.se/ #wind^",
        "| a |\n| - |\n| #wind^ |",
        "---\ntags: a\n---\n#wind^", "a `b\n\n#wind^", "\r\n```\r\ncode\r\n```\r\n#wind^",
    ])
    func suggestionsReturnOutsideCode(start: String) {
        #expect(labels(start).first == "#wind")
    }

    // MARK: AC10

    /// 5,000 lines, with 2,000 other notes and 2,000 tags. Run it optimised to check the budget:
    /// `swift test -c release -Xswiftc -enable-testing --filter typingInALongNote`.
    @Test func typingInALongNoteStaysSmooth() throws {
        let block = [
            "## Möte 🎉 heading", "- [ ] Call Åsa about the **budget** #topic",
            "Some text with a [link](https://x.se) here",
            "- item with `code` and [[Note 12]]", "", "A longer paragraph that goes on for a while, as notes do.",
            "```", "let x = 1 // #not-a-tag", "```", "> quoted text, #quoted",
        ]
        var lines: [String] = []
        for line in 0..<5_000 {
            lines.append(block[line % 10].replacingOccurrences(of: "#topic", with: "#topic-\(line % 400)"))
        }
        let long = NoteLinkTargets(
            titles: (0..<2_000).map { "Note \($0) about something" }, ownTitle: "Long",
            tags: (0..<2_000).map { "tag-\($0)/sub" })
        let clock = ContinuousClock()
        var worst: [String: Duration] = [:]
        var median: [String: Duration] = [:]
        for (typed, tagKey) in [
            ("#", true), ("#t", false), ("#tag-1", false), ("[[", false), ("[[n", false), ("[[Note 12", false),
            ("wor", false),
        ] {
            let text = lines.joined(separator: "\n") + "\n" + typed + "\nlast line"
            let cursor = (text as NSString).length - "\nlast line".utf16.count
            var times: [Duration] = []
            for _ in 0..<20 {
                var found: NoteCompletion?
                times.append(
                    clock.measure {
                        found = NoteCompletion(text: text, cursor: cursor, afterTagKey: tagKey, targets: long)
                    })
                #expect((found == nil) == (typed == "wor"))
            }
            worst[typed] = times.max()
            median[typed] = times.sorted()[10]
        }
        for (typed, slowest) in worst.sorted(by: { $0.key < $1.key }) {
            print("AC10 \(typed): median \(median[typed] ?? .zero), slowest of 20 \(slowest)")
        }
        #if !DEBUG
            #expect(worst.values.allSatisfy { $0 < .milliseconds(16) })
        #endif
    }
}
