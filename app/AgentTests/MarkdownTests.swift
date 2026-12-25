import SwiftUI
import Testing
@testable import Agent

/// How a reply's markdown becomes the blocks a thread shows.
struct MarkdownTests {
    private typealias Item = MarkdownBlock.ListItem

    private func bullet(_ text: String, _ level: Int = 0, spaced: Bool = false) -> Item {
        .init(text: text, checked: nil, number: nil, level: level, spaced: spaced)
    }

    private func step(_ number: Int, _ text: String, _ level: Int = 0, spaced: Bool = false) -> Item {
        .init(text: text, checked: nil, number: number, level: level, spaced: spaced)
    }

    private func check(_ done: Bool, _ text: String, _ level: Int = 0) -> Item {
        .init(text: text, checked: done, number: nil, level: level)
    }

    // MARK: The shapes of a reply

    @Test func eachShapeIsItsOwnBlock() {
        #expect(MarkdownParser.parse("""
        # Lisbon
        Start in Alfama,
        and walk downhill.

        - Tram 28
        - The castle
        1. Coffee
        2) Pastry

        > Slow down.
        > \u{2014} A sign in Graca

        | Day | High |
        |:--|--:|
        | Fri | 61 |
        | Sat |

        ---
        ```sh
        open map
          deep
        ```
        Done.
        """) == [
            .heading(level: 1, text: "Lisbon"),
            .paragraph("Start in Alfama,\nand walk downhill."),
            .list([bullet("Tram 28"), bullet("The castle")]),
            .list([step(1, "Coffee"), step(2, "Pastry")]),
            .quote(text: "Slow down.", attribution: "A sign in Graca"),
            .table(header: ["Day", "High"], rows: [["Fri", "61"], ["Sat", ""]]),
            .rule,
            .code("open map\n  deep"),
            .paragraph("Done."),
        ])
    }

    @Test func aNumberInASentenceIsNoList() {
        for words in ["12.5 miles is the long loop.", "2024. A dry year.", "-5 by morning", "1.Preheat"] {
            #expect(MarkdownParser.parse(words) == [.paragraph(words)])
        }
    }

    /// The server takes cards out of the words. One that slips through isn't shown as code.
    @Test func aCardIsNeverShownAsCode() {
        #expect(MarkdownParser.parse("Here.\n```card\n{}\n```\nThere.") == [.paragraph("Here."), .paragraph("There.")])
        #expect(MarkdownParser.parse("1. Here:\n   ```card\n   {}\n   ```\n2. There") == [.list([step(1, "Here:")]), .list([step(2, "There")])])
    }

    // MARK: Lists in lists

    @Test(arguments: ["  ", "   ", "    ", "\t"])
    func subPointsSitUnderTheirStep(_ indent: String) {
        #expect(MarkdownParser.parse("1. **Eggs**\n\(indent)- large\n\(indent)- free range\n2. Milk\n\(indent)- oat")
                == [.list([step(1, "**Eggs**"), bullet("large", 1), bullet("free range", 1), step(2, "Milk"), bullet("oat", 1)])])
        #expect(MarkdownParser.parse("- Morning\n\(indent)1. Run\n\(indent)2. Shower\n- Night")
                == [.list([bullet("Morning"), step(1, "Run", 1), step(2, "Shower", 1), bullet("Night")])])
        #expect(MarkdownParser.parse("- a\n\(indent)- b\n\(indent)\(indent)- c\n\(indent)\(indent)\(indent)- d\n\(indent)- e\n- f")
                == [.list([bullet("a"), bullet("b", 1), bullet("c", 2), bullet("d", 2), bullet("e", 1), bullet("f")])])
    }

    @Test func aListSetInAsAWholeStaysAtTheEdge() {
        #expect(MarkdownParser.parse("Bring:\n  - rope\n  - tape") == [.paragraph("Bring:"), .list([bullet("rope"), bullet("tape")])])
        // Numbers lined up on their right edge.
        #expect(MarkdownParser.parse(" 9. Rinse\n10. Dry") == [.list([step(9, "Rinse"), step(10, "Dry")])])
        // A list after other words is a new one, whatever came before them.
        #expect(MarkdownParser.parse("- rope\n\nThen:\n  - tape") == [.list([bullet("rope")]), .paragraph("Then:"), .list([bullet("tape")])])
    }

    @Test func checksKeepTheirPlace() {
        #expect(MarkdownParser.parse("- [ ] Pack\n  - [x] Socks\n  - Tent\n- [X] Lock up")
                == [.list([check(false, "Pack"), check(true, "Socks", 1), bullet("Tent", 1), check(true, "Lock up")])])
    }

    @Test(arguments: ["  ", "   ", "\t"])
    func aWrappedLineJoinsItsItem(_ indent: String) {
        #expect(MarkdownParser.parse("1. Mix the flour\n\(indent)and water.\n2. Rest\n\(indent)- covered,\n\(indent)\(indent)somewhere warm")
                == [.list([step(1, "Mix the flour and water."), step(2, "Rest"), bullet("covered, somewhere warm", 1)])])
    }

    /// Blank lines between items keep one list, so its numbers share a column.
    @Test func blankLinesBetweenItemsKeepOneList() {
        #expect(MarkdownParser.parse("1. Chop\n\n   - small\n\n   - even\n\n2. Fry\n\nServe.\n\n3. Eat")
                == [.list([step(1, "Chop"), bullet("small", 1, spaced: true), bullet("even", 1, spaced: true), step(2, "Fry", spaced: true)]),
                    .paragraph("Serve."), .list([step(3, "Eat")])])
        // The other kind at the edge is another list, as it is with no blank line.
        #expect(MarkdownParser.parse("1. Chop\n\n- salt") == [.list([step(1, "Chop")]), .list([bullet("salt")])])
    }

    // MARK: Code

    @Test(arguments: ["  ", "   ", "\t"], ["", "\n"])
    func codeUnderAStepIsCode(_ indent: String, blank: String) {
        let source = "1. Run:\n\(blank)\(indent)```sh\n\(indent)npm install\n\n\(indent)  npm start\n\(indent)```\n\(blank)2. Open it\n\(indent)- in a tab"
        #expect(MarkdownParser.parse(source) == [
            .list([step(1, "Run:")]), .code("npm install\n\n  npm start"), .list([step(2, "Open it"), bullet("in a tab", 1)]),
        ])
    }

    @Test func aSubPointAfterCodeIsStillUnderItsStep() {
        #expect(MarkdownParser.parse("1. Run:\n   ```\n   ls\n   ```\n   - as yourself\n2. Read")
                == [.list([step(1, "Run:")]), .code("ls"), .list([bullet("as yourself", 1), step(2, "Read")])])
    }

    /// A quote or a table set in under a step is its own block, as code there is. Its marks ran on in the step's
    /// words, bars and all.
    @Test(arguments: ["  ", "   ", "\t"], ["", "\n"])
    func aQuoteOrTableUnderAStepIsItsOwn(_ indent: String, blank: String) {
        #expect(MarkdownParser.parse("1. Say:\n\(blank)\(indent)> Hello\n\(indent)> there\n\(blank)2. Wait\n\(indent)- a minute") == [
            .list([step(1, "Say:")]), .quote(text: "Hello\nthere", attribution: nil), .list([step(2, "Wait"), bullet("a minute", 1)]),
        ])
        #expect(MarkdownParser.parse("1. Pick:\n\(blank)\(indent)| Size | Price |\n\(indent)|---|---|\n\(indent)| Small | $90 |\n\(indent)- either\n2. Pay") == [
            .list([step(1, "Pick:")]), .table(header: ["Size", "Price"], rows: [["Small", "$90"]]),
            .list([bullet("either", 1), step(2, "Pay")]),
        ])
        // A bar with no table under it is only words.
        #expect(MarkdownParser.parse("1. Type\n\(indent)| to pipe") == [.list([step(1, "Type | to pipe")])])
    }

    /// Only the step's own indent comes off.
    @Test func codeKeepsItsOwnIndent() {
        #expect(MarkdownParser.parse("1. Save:\n   ```\ndef f():\n    return 1\n   ```") == [.list([step(1, "Save:")]), .code("def f():\n    return 1")])
        #expect(MarkdownParser.parse("```\n    in\n```") == [.code("    in")])
        #expect(MarkdownParser.parse("1. Save:\n  ```\n\tin\n  ```") == [.list([step(1, "Save:")]), .code("  in")])
    }

    @Test func codeRightAfterTheNumberIsCode() {
        #expect(MarkdownParser.parse("1. ```sh\n   npm install\n   ```\n2. Open it")
                == [.list([step(1, "")]), .code("npm install"), .list([step(2, "Open it")])])
    }

    /// The command was missing, and the rest of the reply was one block of code.
    @Test func codeFencedOnOneLineKeepsItsWords() {
        #expect(MarkdownParser.parse("Run this:\n```npm install```\n\n- one") == [.paragraph("Run this:\n```npm install```"), .list([bullet("one")])])
        #expect(MarkdownParser.parse("- Run\n  ```npm install```\n- Open") == [.list([bullet("Run ```npm install```"), bullet("Open")])])
        #expect(String(InlineMarkdown.attributed("```npm install```").characters) == "npm install")
        for opening in ["```", "```js", "``` js title=x", "````md"] {
            #expect(MarkdownParser.parse("\(opening)\nlet a = 1\n```") == [.code("let a = 1")])
        }
    }

    @Test(arguments: [
        ("See [[Garden plan]] and [[Rain barrels|the barrels]].", "See Garden plan and the barrels."),
        ("Write `if [[ -f a || -f b ]]; then`.", "Write if [[ -f a || -f b ]]; then."),
        ("`[[1, 2], [3, 4]]` in [[Maths]]", "[[1, 2], [3, 4]] in Maths"),
        ("``a ` [[b]]`` then [[c]]", "a ` [[b]] then c"),
        ("A stray ` and [[Garden]]", "A stray ` and Garden"),
        ("[one] and [[two", "[one] and [[two"),
    ])
    func linkedNotesReadAsTheirWordsAndCodeStaysAsWritten(_ source: String, shown: String) {
        #expect(String(InlineMarkdown.attributed(source).characters) == shown)
    }

    // MARK: While it streams

    /// A reply cut anywhere keeps every word that has come. What a code block's first line says after
    /// its backticks is the language, which is never shown.
    @Test func halfAReplyKeepsItsWords() {
        let reply = """
        ## Rain garden
        Two **days**, with [[Soil|the soil]] first:
        ```npm install```

        1. **Dig**
           - 18 inches
             down
        \t- [ ] level it
              1. twice
        2. Run:
           ```sh
           ./plan --beds 2

             now
           ```
           - then wait

        10. ```
            last
            ```
        > Slow down.
        > -- Ana

        | Bed | Size |
        |---|---|
        | One | 4 by 6 |

        - [x] Done
        """
        func letters(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }) }
        for end in reply.indices.dropFirst() + [reply.endIndex] {
            let half = String(reply[..<end])
            let shown = MarkdownParser.parse(half).map { block in
                switch block {
                case .heading(_, let text), .paragraph(let text), .code(let text): text
                case .list(let items): items.map { ($0.number.map(String.init) ?? "") + ($0.checked == true ? "x" : "") + $0.text }.joined()
                case .quote(let text, let author): text + (author ?? "")
                case .table(let header, let rows): (header + rows.joined()).joined()
                case .rule: ""
                }
            }
            let written = half.replacingOccurrences(of: "(?m)^([ \\t]*|10\\. )```[^`\\n]*$", with: "$1", options: .regularExpression)
            #expect(letters(shown.joined()) == letters(written), "cut after: \(half.suffix(24))")
        }
    }

    // MARK: On screen

    /// The height of a reply's words on a phone.
    @MainActor private func height(_ markdown: String, at size: DynamicTypeSize) -> CGFloat {
        let view = MarkdownView(markdown).environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 361, height: CGFloat.infinity)).height
    }

    /// A number of any length stays on one line, at any text size.
    @MainActor @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5])
    func aNumberStaysOnOneLine(_ size: DynamicTypeSize) {
        for number in [10, 28, 99, 100, 888] {
            #expect(height("\(number). a", at: size) == height("1. a", at: size), "\(number)")
            #expect(height("- a\n  \(number). a", at: size) == height("- a\n  1. a", at: size), "\(number) under another")
        }
        #expect(height("9. a\n\n10. a", at: size) == height("8. a\n\n9. a", at: size))
    }

    /// At the largest text sizes a point three levels in still has room for a long word.
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility1, .accessibility3, .accessibility5])
    func aDeepPointKeepsItsWordsWhole(_ size: DynamicTypeSize) {
        #expect(height("1. a\n   - b\n     - Dandelions", at: size) == height("1. a\n   - b\n     - c", at: size))
    }

    /// Each number fits its column, and one of a single digit has the column it always had.
    @MainActor @Test func theColumnHoldsItsBiggestNumber() {
        #expect(MarkdownView.columns(for: [step(9, "a"), bullet("b", 1)], size: 20) == [19, 19, 19])
        for size: CGFloat in [14, 17, 19, 30, 60] {
            for number in [9, 99, 999] {
                let marker = MarkdownView.marker(number, rightToLeft: false) as NSString
                let width = marker.size(withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)]).width
                #expect(width <= MarkdownView.columns(for: [step(1, "a"), step(number, "b")], size: size)[0], "\(number) at \(size)")
            }
        }
    }

    /// The welcome's words come one at a time, and a step with only code under it has none.
    @MainActor @Test func anItemWithNoWordsWaitsWithTheRest() {
        #expect(MarkdownView.fading(AttributedString(""), after: -1) == AttributedString(""))
    }

    /// VoiceOver reads a reply's points in order, each on its own line.
    @Test func aListIsSpokenPointByPoint() {
        let message = Message(id: "m1", role: .agent, via: .app, at: .now, markdown: "1. **Eggs**\n   - large\n   - free range\n2. Milk")
        #expect(MessageQuote.spoken(message) == "Eggs\nlarge\nfree range\nMilk")
    }
}
