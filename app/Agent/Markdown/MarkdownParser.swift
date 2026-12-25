import Foundation
import SwiftUI

/// Block-level markdown for replies. Inline styling (bold,
/// italic, code, links) is left to Foundation's markdown parser per block.
enum MarkdownBlock: Hashable, Identifiable {
    struct ListItem: Hashable {
        var text: String
        let checked: Bool?
        let number: Int?
        /// How far in it sits: 0 at the edge, 1 under another item, 2 under that and for any deeper.
        var level = 0
        /// A blank line came before it.
        var spaced = false
    }

    case heading(level: Int, text: String)
    case paragraph(String)
    case list([ListItem])
    case quote(text: String, attribution: String?)
    case code(String)
    case table(header: [String], rows: [[String]])
    case rule

    var id: Int { hashValue }
}

enum MarkdownParser {
    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        // The items a line can still sit under, outermost first: how far in each one's marker is. They
        // outlast a code block or a paragraph set in under a step, so what follows keeps its place.
        var open: [Int] = []

        /// The level of an item whose marker is this far in: under the last one two or more to its left.
        func level(at indent: Int) -> Int {
            while let last = open.last, indent < last + 2 { open.removeLast() }
            open.append(indent)
            return min(open.count - 1, 2)
        }

        /// A row of names with the rule under it.
        func startsTable(at i: Int) -> Bool {
            i + 1 < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") && isTableSeparator(lines[i + 1])
        }

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = Self.indent(of: line)
            // Back at the edge, no list is open.
            if !trimmed.isEmpty, indent < 2 { open = [] }

            // Fenced code. Card fences are stripped by the server; skip any that slip through.
            if opensFence(trimmed) {
                flushParagraph()
                let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i]); i += 1
                }
                i += 1
                // Under a step, the step's indent comes off, so a copied command is clean. Never more
                // than the line furthest left has, so the code keeps its own.
                if indent > 0 {
                    let inset = body.filter { !$0.allSatisfy(\.isWhitespace) }.map(Self.indent(of:)).min() ?? 0
                    body = body.map { outdented($0, by: min(indent, inset)) }
                }
                if info != "card" { blocks.append(.code(body.joined(separator: "\n"))) }
                continue
            }

            if trimmed.isEmpty { flushParagraph(); i += 1; continue }

            if let heading = heading(trimmed) {
                flushParagraph(); blocks.append(heading); i += 1; continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph(); blocks.append(.rule); i += 1; continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    var content = lines[i].trimmingCharacters(in: .whitespaces).dropFirst()
                    if content.first == " " { content = content.dropFirst() }
                    quoted.append(String(content)); i += 1
                }
                var attribution: String?
                if let last = quoted.last, let author = attributionText(last) {
                    attribution = author
                    quoted.removeLast()
                }
                blocks.append(.quote(text: quoted.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                                     attribution: attribution))
                continue
            }

            if startsTable(at: i) {
                flushParagraph()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    var row = cells(lines[i].trimmingCharacters(in: .whitespaces))
                    if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
                    rows.append(Array(row.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            if listItem(trimmed) != nil {
                flushParagraph()
                var items: [MarkdownBlock.ListItem] = []
                // Whether the items at the edge are numbered. The other kind there starts a new list.
                var ordered: Bool?
                var spaced = false
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    let nextIndent = Self.indent(of: next)
                    if nextTrimmed.isEmpty {
                        // The list goes on when another item comes after the blank line.
                        spaced = true
                        i += 1
                    } else if var item = listItem(nextTrimmed) {
                        item.level = level(at: nextIndent)
                        item.spaced = spaced
                        spaced = false
                        if item.level == 0 {
                            guard ordered == nil || ordered == (item.number != nil) else { break }
                            ordered = item.number != nil
                        }
                        let code = item.text.drop { $0 == " " }
                        if opensFence(code) {
                            // Code right after the marker: the marker, then the code as its own block.
                            item.text = ""
                            items.append(item)
                            lines[i] = String(repeating: " ", count: nextIndent + nextTrimmed.count - code.count) + code
                            break
                        }
                        items.append(item)
                        i += 1
                    } else if !spaced, nextIndent >= 2, !opensFence(nextTrimmed), !nextTrimmed.hasPrefix(">"), !startsTable(at: i), !items.isEmpty {
                        // Indented continuation joins the previous item.
                        items[items.count - 1].text += " " + nextTrimmed
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.list(items))
                continue
            }

            paragraph.append(trimmed)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    /// A pull quote's attribution: a final quote line of a dash and the author.
    static func attributionText(_ line: String) -> String? {
        for prefix in ["— ", "-- ", "– "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// Three backticks open a code block, unless more come later on the line: ```npm install``` is
    /// code within a line, and taken as a block it lost its words and ran on to the reply's end.
    private static func opensFence(_ line: some StringProtocol) -> Bool {
        line.hasPrefix("```") && !line.drop { $0 == "`" }.contains("`")
    }

    /// How far in a line starts. A tab goes on to the next stop of four.
    private static func indent(of line: String) -> Int {
        var columns = 0
        for byte in line.utf8 {
            if byte == UInt8(ascii: " ") { columns += 1 } else if byte == UInt8(ascii: "\t") { columns += 4 - columns % 4 } else { break }
        }
        return columns
    }

    /// The line without its first `columns` of indent.
    private static func outdented(_ line: String, by columns: Int) -> String {
        var passed = 0
        var rest = Substring(line)
        while passed < columns, let first = rest.first, first == " " || first == "\t" {
            passed += first == " " ? 1 : 4 - passed % 4
            rest.removeFirst()
        }
        // What's left of a tab that reached past it.
        return String(repeating: " ", count: max(passed - columns, 0)) + rest
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, text: line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces))
    }

    private static func listItem(_ line: String) -> MarkdownBlock.ListItem? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            let rest = String(line.dropFirst(2))
            if rest.hasPrefix("[ ] ") { return .init(text: String(rest.dropFirst(4)), checked: false, number: nil) }
            if rest.lowercased().hasPrefix("[x] ") { return .init(text: String(rest.dropFirst(4)), checked: true, number: nil) }
            return .init(text: rest, checked: nil, number: nil)
        }
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < 4 else { return nil }
        let after = line.dropFirst(digits.count)
        guard let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " else { return nil }
        return .init(text: String(after.dropFirst(2)), checked: nil, number: Int(digits))
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|"), trimmed.contains("-") else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var parts = line.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if parts.first == "" { parts.removeFirst() }
        if parts.last == "" { parts.removeLast() }
        return parts
    }
}

/// Inline parsing, shared by SwiftUI text and the reader's selectable UITextViews.
enum InlineMarkdown {
    /// `[[Title]]` and `[[Title|shown]]` read as their words.
    static func attributed(_ text: String) -> AttributedString {
        let prepared = plainWikilinks(text)
        var result = (try? AttributedString(
            markdown: prepared,
            options: .init(allowsExtendedAttributes: false,
                           interpretedSyntax: .inlineOnlyPreservingWhitespace,
                           failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(text)
        // Relative links go nowhere.
        for run in result.runs {
            guard let url = run.link, url.scheme == nil else { continue }
            result[run.range].link = nil
        }
        // Links read as links: a quiet underline (in the ink alone they read as prose).
        for run in result.runs where run.link != nil {
            result[run.range].underlineStyle = Text.LineStyle(pattern: .solid, color: Theme.quiet.opacity(0.7))
        }
        return result
    }

    /// A wiki link's words: `[[Title|shown]]` reads as "shown", `[[Title]]` as "Title". Between
    /// backticks it's code, such as a shell's [[ -f a ]], and stays as written.
    static func plainWikilinks(_ text: String) -> String {
        guard text.contains("[[") else { return text }
        var output = ""
        var rest = Substring(text)
        while let next = rest.firstIndex(where: { $0 == "`" || $0 == "[" }) {
            output += rest[..<next]
            rest = rest[next...]
            if rest.first == "`" {
                let ticks = rest.prefix { $0 == "`" }
                let end = closing(ticks, in: rest) ?? ticks.endIndex
                output += rest[..<end]
                rest = rest[end...]
            } else if rest.hasPrefix("[["), let close = rest.range(of: "]]") {
                let words = rest[..<close.lowerBound].dropFirst(2)
                let parts = words.split(separator: "|", maxSplits: 1).map(String.init)
                output += parts.count > 1 ? parts[1] : (parts.first ?? "")
                rest = rest[close.upperBound...]
            } else {
                output.append(rest.removeFirst())
            }
        }
        return output + rest
    }

    /// Where the code these backticks open ends: past the next run of just as many.
    private static func closing(_ ticks: Substring, in text: Substring) -> Substring.Index? {
        var after = text[ticks.endIndex...]
        while let start = after.firstIndex(of: "`") {
            let run = after[start...].prefix { $0 == "`" }
            if run.count == ticks.count { return run.endIndex }
            after = after[run.endIndex...]
        }
        return nil
    }
}
