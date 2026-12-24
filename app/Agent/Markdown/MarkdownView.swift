import SwiftUI

/// Renders markdown blocks as native views in the app's typography.
struct MarkdownView: View {
    enum Style {
        case reply, reader, panel

        var bodySize: CGFloat {
            switch self {
            case .reply: Theme.Message.replySize
            case .reader: Theme.Reader.bodySize
            case .panel: 17
            }
        }

        var lineSpacing: CGFloat {
            self == .reader ? Theme.Reader.bodyLineSpacing : Theme.Message.replyLineSpacing
        }

        var blockSpacing: CGFloat { self == .reader ? 20 : 14 }
    }

    let blocks: [MarkdownBlock]
    var style: Style = .reply
    /// Reader only: paragraphs become selectable with an Ask menu item for your agent.
    var onAsk: ((String) -> Void)?
    /// How many of the words are there yet, the last part of one as it fades in; nil for all. The
    /// rest hold their room unseen, so no word moves as the next ones come (the welcome's).
    var shown: Double?
    /// A message's or page's parse, kept across redraws; without an id, parsed each time.
    private let parsed: ParsedMarkdown?

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `messageID`: the reply these words are, so its parse is kept rather than made again on
    /// every redraw.
    init(_ markdown: String, style: Style = .reply, onAsk: ((String) -> Void)? = nil,
         messageID: String? = nil, shown: Double? = nil) {
        let parsed = messageID.map { ParsedMarkdown.of(markdown, message: $0) }
        self.parsed = parsed
        self.blocks = parsed?.blocks ?? MarkdownParser.parse(markdown)
        self.style = style
        self.onAsk = onAsk
        self.shown = shown
    }

    private func attributed(_ text: String) -> AttributedString {
        parsed?.attributed(text) ?? InlineMarkdown.attributed(text)
    }

    /// The words with those past `shown` unseen. `block`, `item`: where they are, to count the ones
    /// before them.
    private func coming(_ text: String, block: Int, item: Int = 0) -> AttributedString {
        let whole = attributed(text)
        guard let shown else { return whole }
        let left = shown - Double(words(before: block, item: item))
        return Self.fading(whole, after: left)
    }

    private func words(before block: Int, item: Int = 0) -> Int {
        let earlier = blocks[..<block].flatMap(\.styledTexts) + (item > 0 ? blocks[block].styledTexts.prefix(item) : [])
        return earlier.reduce(0) { $0 + Welcome.wordEnds(in: String(attributed($1).characters)).count }
    }

    /// The first `count` words as they are, the one after as far in as the part of it left over.
    static func fading(_ whole: AttributedString, after count: Double) -> AttributedString {
        var text = whole
        let ends = Welcome.wordEnds(in: String(whole.characters))
        // An item with only code under it has no words of its own.
        guard !ends.isEmpty, count < Double(ends.count) else { return whole }
        let plain = String(whole.characters), full = max(Int(count), 0)
        func place(_ word: Int) -> AttributedString.Index {
            word == 0 ? text.startIndex : text.index(text.startIndex, offsetByCharacters: plain.distance(from: plain.startIndex, to: ends[word - 1]))
        }
        let from = place(full), next = place(full + 1)
        text[from..<next].foregroundColor = Theme.ink.opacity(max(count - Double(full), 0))
        text[next...].foregroundColor = .clear
        text[from...].underlineStyle = nil
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block, at: index)
                    // One with no words to count comes in whole.
                    .opacity(shown.map { block.styledTexts.isEmpty && $0 < Double(words(before: index)) ? 0 : 1 } ?? 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bodyFont: Font { .system(size: style.bodySize * scale) }

    /// Where picked words raise Ask: a reader page's.
    /// The phone asks about a reply's words through its own tap, so its replies never take onAsk.
    private var asks: Bool {
        #if os(macOS)
        style == .reader || style == .reply
        #else
        style == .reader
        #endif
    }

    /// `index`: the block's place in the reply, which names its words when you pick some.
    @ViewBuilder
    private func view(for block: MarkdownBlock, at index: Int) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(coming(text, block: index))
                .font(headingFont(level))
                .tracking(level <= 2 ? -0.5 : -0.2)
                .padding(.top, style == .reader ? 8 : 4)
                .accessibilityAddTraits(.isHeader)

        case .paragraph(let text):
            if let onAsk, asks {
                SelectableText(markdown: text, size: style.bodySize * scale,
                               lineSpacing: style.lineSpacing, onAsk: onAsk)
            } else {
                Text(coming(text, block: index))
                    .font(bodyFont)
                    .lineSpacing(style.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    #if os(iOS)
                    // A tap on a word in one of the agent's replies picks it, to ask about (InlineAsk).
                    .modifier(PickableWords(block: "\(index)", text: attributed(text), size: style.bodySize * scale,
                                            lineSpacing: style.lineSpacing))
                    #endif
            }

        case .list(let items):
            let rightToLeft = items.map(\.text).joined(separator: " ").readsRightToLeft
            let columns = Self.columns(for: items, size: style.bodySize * scale)
            VStack(alignment: .leading, spacing: Self.itemSpacing) {
                ForEach(Array(items.enumerated()), id: \.offset) { itemIndex, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(for: item, rightToLeft: rightToLeft)
                            .fixedSize()
                            .frame(width: columns[item.level], alignment: .trailing)
                            .opacity(shown.map { $0 > Double(words(before: index, item: itemIndex)) ? 1 : 0 } ?? 1)
                        Text(coming(item.text, block: index, item: itemIndex))
                            .font(bodyFont)
                            .lineSpacing(style.lineSpacing)
                            .strikethrough(item.checked == true, color: Theme.quiet)
                            .foregroundStyle(item.checked == true ? Theme.quiet : Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            #if os(iOS)
                            .modifier(PickableWords(block: "\(index).\(itemIndex)", text: attributed(item.text),
                                                    size: style.bodySize * scale, lineSpacing: style.lineSpacing,
                                                    enabled: item.checked != true))
                            #endif
                    }
                    // Under another item, the marker starts where that one's words do. At the largest
                    // text sizes that left too little room and split words, so the step in is small.
                    .padding(.leading, columns.prefix(item.level).reduce(0) { $0 + (typeSize.isAccessibilitySize ? 24 : $1 + 8) })
                    // Written with a blank line between, items stand as far apart as blocks.
                    .padding(.top, item.spaced ? style.blockSpacing - Self.itemSpacing : 0)
                }
            }
            .textSelection(.enabled)
            // Arabic and Hebrew start at the right, and so do their bullets and numbers. The app is laid
            // out left to right, which put them at the end of each line.
            .modifier(RightToLeft(on: rightToLeft))

        case .quote(let text, let attribution):
            PullQuote(text: text, attribution: attribution, size: style.bodySize * scale * 0.94,
                      onAsk: asks ? onAsk : nil)

        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(3)
                    .padding(14)
                    .textSelection(.enabled)
            }
            .background(Theme.panelWash, in: .rect(cornerRadius: Theme.Radius.input))

        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)

        case .rule:
            Rectangle().fill(Theme.line).frame(height: 0.5).padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func marker(for item: MarkdownBlock.ListItem, rightToLeft: Bool) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: style.bodySize * scale * 0.8))
                .foregroundStyle(checked ? Theme.accent : Theme.quiet)
        } else if let number = item.number {
            Text(Self.marker(number, rightToLeft: rightToLeft))
                .font(bodyFont.monospacedDigit())
                .foregroundStyle(Theme.quiet)
        } else {
            Text("•")
                .font(bodyFont)
                .foregroundStyle(Theme.quiet)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        let base = style.bodySize * scale
        switch level {
        case 1: return .system(size: base * 1.45, weight: .semibold)
        case 2: return .system(size: base * 1.18, weight: .semibold)
        default: return .system(size: base, weight: .semibold)
        }
    }
}

/// A reply's markdown parsed once: its blocks, and each block's styled words as
/// they're first drawn. Every redraw parsed it all again, and scrolling back through older
/// messages redraws each one as it comes into view. Kept per message while its words stay the
/// same, so a streaming reply's newest words
/// replace its last parse instead of piling up. While they stream in, the blocks whose
/// words haven't changed keep their styled words, so only the growing last one is styled again.
@MainActor
final class ParsedMarkdown {
    let source: String
    let blocks: [MarkdownBlock]
    private var inline: [String: AttributedString]

    private init(_ source: String, keeping earlier: ParsedMarkdown? = nil) {
        self.source = source
        blocks = MarkdownParser.parse(source)
        // Only the words still in a block here: the growing block's earlier versions go.
        if let earlier, !earlier.inline.isEmpty {
            let texts = Set(blocks.flatMap(\.styledTexts))
            inline = earlier.inline.filter { texts.contains($0.key) }
        } else {
            inline = [:]
        }
    }

    func attributed(_ text: String) -> AttributedString {
        if let kept = inline[text] { return kept }
        let made = InlineMarkdown.attributed(text)
        inline[text] = made
        return made
    }

    private static var byMessage: [String: ParsedMarkdown] = [:]

    /// A finished reply's parse, kept under the server's id for it: its row's id changes as it's done,
    /// and the same words were parsed again.
    static func carry(from old: String, to new: String) {
        guard old != new, byMessage[new] == nil, let kept = byMessage.removeValue(forKey: old) else { return }
        byMessage[new] = kept
    }

    /// The phone is short of memory: each is made again when its reply next draws.
    static func letGo() { byMessage.removeAll() }

    static func of(_ source: String, message id: String) -> ParsedMarkdown {
        let kept = byMessage[id]
        if let kept, kept.source == source { return kept }
        // A long session's worth, then start over.
        if byMessage.count >= 1000 { byMessage.removeAll(keepingCapacity: true) }
        let parsed = ParsedMarkdown(source, keeping: kept)
        byMessage[id] = parsed
        return parsed
    }
}

extension MarkdownView {
    private static let itemSpacing: CGFloat = 8

    /// The marker column of each level, wide enough for the biggest number in it, so every item's
    /// text there starts at the same indent.
    static func columns(for items: [MarkdownBlock.ListItem], size: CGFloat) -> [CGFloat] {
        (0...2).map { level in
            let biggest = items.lazy.filter { $0.level == level }.compactMap(\.number).max() ?? 0
            return size * (biggest < 10 ? 0.95 : biggest < 100 ? 1.6 : 2.2)
        }
    }

    /// An item's number and its dot. From the right, the dot goes at the number's left, between it and
    /// the words: with no letter of its own to go by, it was set as English, at the outer edge.
    static func marker(_ number: Int, rightToLeft: Bool) -> String {
        rightToLeft ? "\u{200F}\(number).\u{200F}" : "\(number)."
    }
}

private struct RightToLeft: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content.frame(maxWidth: .infinity, alignment: .leading).environment(\.layoutDirection, .rightToLeft)
        } else {
            content
        }
    }
}

extension String {
    /// Its first letter is in a script written right to left: Hebrew, Arabic and their neighbors.
    var readsRightToLeft: Bool {
        guard let first = unicodeScalars.first(where: \.properties.isAlphabetic)?.value else { return false }
        return switch first {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }
}

extension MarkdownBlock {
    /// The words of this block that MarkdownView styles through its parse.
    var styledTexts: [String] {
        switch self {
        case .heading(_, let text), .paragraph(let text): [text]
        case .list(let items): items.map(\.text)
        default: []
        }
    }
}

/// A quote: an olive rule and quiet text. Pull quotes get their attribution beneath.
struct PullQuote: View {
    let text: String
    let attribution: String?
    var size: CGFloat = 17
    var onAsk: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let onAsk {
                    SelectableText(markdown: text + "\u{201D}", size: size, lineSpacing: 5, color: Theme.ink, onAsk: onAsk)
                } else {
                    Text(quoted)
                        .font(.system(size: size))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            // Hanging punctuation: the opening mark sits in the margin, so the words keep
            // the column's edge (no side rule, on purpose). Gold, spent on the marks now.
            .overlay(alignment: .topLeading) {
                Text("\u{201C}")
                    .font(.system(size: size))
                    .foregroundStyle(Theme.quoteRule)
                    .offset(x: -size * 0.46)
                    .accessibilityHidden(true)
            }
            if let attribution {
                Text(attribution).font(.caption).foregroundStyle(Theme.quiet)
            }
        }
        .padding(.vertical, 2)
    }

    /// The quote with its closing mark, in the same gold as the opening one.
    private var quoted: AttributedString {
        var close = AttributedString("\u{201D}")
        close.foregroundColor = Theme.quoteRule
        return InlineMarkdown.attributed(text) + close
    }
}

/// Up to three columns wrap to fit the width; wider tables scroll sideways
/// with fixed columns rather than crush them.
struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]

    private var scrolls: Bool { header.count > 3 }

    var body: some View {
        if scrolls {
            ScrollView(.horizontal, showsIndicators: false) { grid }
                .scrollClipDisabled()
        } else {
            grid
        }
    }

    private var grid: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    self.cell(cell)
                        .font(.system(.footnote, weight: .semibold))
                        .foregroundStyle(Theme.quiet)
                        .padding(.bottom, 9)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Rectangle().fill(Theme.line).frame(height: 0.5).gridCellUnsizedAxes(.horizontal)
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, value in
                        self.cell(value)
                            .font(.subheadline)
                            .lineSpacing(2)
                            .padding(.vertical, 10)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func cell(_ text: String) -> some View {
        Text(InlineMarkdown.attributed(text))
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: scrolls ? 150 : nil, alignment: .leading)
            .frame(maxWidth: scrolls ? nil : .infinity, alignment: .leading)
    }
}
