import Foundation
import SwiftUI

/// Block-level markdown for replies. Inline styling (bold,
/// italic, code, links) is left to Foundation's markdown parser per block.
enum MarkdownBlock: Hashable, Identifiable {
    struct ListItem: Hashable {
        let text: String
        let checked: Bool?
        let number: Int?
    }

    case heading(level: Int, text: String)
    case paragraph(String)
    case list(ordered: Bool, items: [ListItem])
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
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph = []
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code. Card fences are stripped by the server; skip any that slip through.
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let info = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i]); i += 1
                }
                i += 1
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

            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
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

            if let first = listItem(trimmed) {
                flushParagraph()
                let ordered = first.number != nil
                var items = [first]
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if let item = listItem(nextTrimmed), (item.number != nil) == ordered {
                        items.append(item); i += 1
                    } else if !nextTrimmed.isEmpty, next.hasPrefix("  "), let last = items.popLast() {
                        // Indented continuation joins the previous item.
                        items.append(.init(text: last.text + " " + nextTrimmed, checked: last.checked, number: last.number))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.list(ordered: ordered, items: items))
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

    /// A wiki link's words: `[[Title|shown]]` reads as "shown", `[[Title]]` as "Title".
    static func plainWikilinks(_ text: String) -> String {
        guard text.contains("[[") else { return text }
        var output = ""
        var rest = Substring(text)
        while let open = rest.range(of: "[["), let close = rest.range(of: "]]", range: open.upperBound..<rest.endIndex) {
            output += rest[..<open.lowerBound]
            let parts = rest[open.upperBound..<close.lowerBound].split(separator: "|", maxSplits: 1).map(String.init)
            output += parts.count > 1 ? parts[1] : (parts.first ?? "")
            rest = rest[close.upperBound...]
        }
        return output + rest
    }
}
