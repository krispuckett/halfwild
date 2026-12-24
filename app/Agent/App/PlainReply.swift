import Foundation

/// Markdown down to plain words: a quote's, and the thinking island's reply.
enum PlainReply {
    static func from(_ markdown: String) -> String {
        // Code fenced on one line is part of the words, as the thread shows it. A block of it goes.
        let unfenced = markdown.replacingOccurrences(of: "`{3,}([^`\\n]+)`{3,}", with: "`$1`", options: .regularExpression)
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: "", options: .regularExpression)
        var text = InlineMarkdown.plainWikilinks(unfenced)
        for (pattern, replacement) in [
            ("!\\[[^\\]]*\\]\\([^)]*\\)", ""),
            ("\\[([^\\]]+)\\]\\([^)]*\\)", "$1"),
            ("(?m)^#{1,6}\\s+", ""),
            ("\\*\\*([^*]+)\\*\\*", "$1"),
            ("(?<![*\\w])\\*([^*]+)\\*(?![*\\w])", "$1"),
            ("`([^`]+)`", "$1"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A Writing Tools rewrite: the reply with its markdown when the passage had marks
    /// of yours, so a rewrite of your note keeps its headings, bold and links; plain words for a
    /// passage from anywhere else. Plain words alone sent a rewrite back with every mark gone.
    static func rewrite(_ reply: String, of passage: String) -> String {
        marked(passage) ? reply.trimmingCharacters(in: .whitespacesAndNewlines) : from(reply)
    }

    /// Markdown marks in the words: a heading, a list, a quote, a rule, bold, italics, a link.
    static func marked(_ text: String) -> Bool {
        let marks = "(?m)^(#{1,6}\\s|\\s*[-*+]\\s|\\s*\\d+[.)]\\s|>|(-{3,}|\\*{3,})\\s*$)|\\*\\*[^*\\n]+\\*\\*|!?\\[\\[[^\\]\\n]+\\]\\]"
            + "|\\[[^\\]\\n]+\\]\\([^)\\n]+\\)|(?<![*\\w])\\*(?=\\S)[^*\\n]+(?<=\\S)\\*(?![*\\w])"
        return text.range(of: marks, options: .regularExpression) != nil
    }
}
