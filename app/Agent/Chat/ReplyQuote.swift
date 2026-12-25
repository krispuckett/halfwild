import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// The quote of a message you reply to, in shared pieces: its plain words, the inset that
// unfolds in your bubble, the strip over the field, and the flight between them. The phone's
// gestures on the inset and the swipe to reply stay in Replies.swift.

extension MessageQuote {
    /// The quote of a message on screen, its words made plain the way the server makes them.
    static func of(_ message: Message) -> MessageQuote {
        MessageQuote(id: message.id, role: message.role, excerpt: excerpt(message))
    }

    /// At most `max` characters of plain words; with no words, what it carried.
    static func excerpt(_ message: Message, max: Int = 160) -> String {
        var words = message.audio != nil ? VoiceMemoText.words(message.body) : PlainReply.from(message.body)
        for (pattern, replacement) in [("(?m)^[ \\t]*(>\\s?|[-*+]\\s+|\\d{1,3}[.)]\\s+)", ""), ("[*_`~|]", ""), ("\\s+", " ")] {
            words = words.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        words = words.trimmingCharacters(in: .whitespaces)
        if words.isEmpty {
            words = message.audio != nil ? "Voice memo" : message.images?.isEmpty == false ? "Photo" : ""
        }
        guard words.count > max else { return words }
        return String(words.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    /// The whole of a message as plain words, one line to each of its lines, for the inset.
    /// No blank lines: folded to two, a blank second line showed nothing. Made once for the same
    /// message: a bubble with a quote on screen made them again for every streamed word.
    @MainActor
    static func whole(_ message: Message) -> String {
        let key = Source(body: message.body, audio: message.audio != nil, images: message.images?.isEmpty == false)
        if let done = kept[key] { return done }
        if kept.count >= 64 { kept.removeAll(keepingCapacity: true) }
        let made = wholeWords(message)
        kept[key] = made
        return made
    }

    /// What the words are made from.
    private struct Source: Hashable {
        let body: String, audio: Bool, images: Bool
    }
    @MainActor private static var kept: [Source: String] = [:]

    private static func wholeWords(_ message: Message) -> String {
        var words = message.audio != nil ? VoiceMemoText.words(message.body) : PlainReply.from(message.body)
        for (pattern, replacement) in [("(?m)^[ \\t]*(>\\s?|[-*+]\\s+|\\d{1,3}[.)]\\s+)", ""), ("[*_`~|]", ""),
                                       ("[ \\t]+", " "), ("\\s*\\n\\s*", "\n")] {
            words = words.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? excerpt(message) : words
    }

    /// A message as VoiceOver reads it: its words with no marks, link addresses or table rules, and
    /// its code, which a quote leaves out. Not kept: a reply still coming in is new at every word.
    static func spoken(_ message: Message) -> String {
        var message = message
        message.markdown = message.markdown.map {
            codeKept($0).replacingOccurrences(of: "(?m)^[ \\t]*[ \\t|:-]*-{2,}[ \\t|:-]*$", with: "", options: .regularExpression)
        }
        return String(String.UnicodeScalarView(wholeWords(message).unicodeScalars.map { signs[$0] ?? $0 }))
    }

    /// Code's signs are its words: taken out as marks, `git log --oneline | head -3 > my_log` was read without
    /// its bar, its arrow and its underscore. Each stands aside as one no pattern knows, and comes back at the end.
    private static let asides: [Unicode.Scalar: Unicode.Scalar] = Dictionary(uniqueKeysWithValues: "*_~|#>-+.`[]()!".unicodeScalars.map {
        ($0, Unicode.Scalar(0xE000 + $0.value)!)
    })
    private static let signs = Dictionary(uniqueKeysWithValues: asides.map { ($1, $0) })
    /// A block of code without its fences, a span in backticks, and the underscore inside a name.
    private static let code = [("(?ms)^[ \\t]*(`{3,}|~{3,})[^`\\n]*\\n(.*?)(?:^[ \\t]*\\1[`~]*[ \\t]*$|\\z)", 2),
                               ("(?<!`)(`+)(?!`)([^\\n]*?[^`\\n])\\1(?!`)", 2),
                               ("(?<=[\\p{L}\\p{N}])(_+)(?=[\\p{L}\\p{N}])", 1)]
        .map { (find: try! NSRegularExpression(pattern: $0.0), words: $0.1) }

    private static func codeKept(_ markdown: String) -> String {
        guard markdown.contains(where: { "`_~".contains($0) }) else { return markdown }
        let text = NSMutableString(string: markdown)
        for (find, words) in code {
            for match in find.matches(in: text as String, range: NSRange(location: 0, length: text.length)).reversed() {
                let kept = text.substring(with: match.range(at: words)).unicodeScalars.map { asides[$0] ?? $0 }
                text.replaceCharacters(in: match.range, with: String(String.UnicodeScalarView(kept)))
            }
        }
        return text as String
    }
}

// MARK: The inset

/// The quote's well, an inset: a shade deeper than what holds it, in
/// light and in dark. No rule beside it; the well is the whole mark.
struct InsetWell: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? Theme.paper.opacity(0.55) : Theme.ink.opacity(0.06)
    }
}

enum Inset {
    /// The well inside your bubble, concentric with it.
    static let radius = Theme.Message.bubbleRadius - 6
    /// The well at the top of the composer's glass bar.
    static let stripRadius = Theme.Radius.field - 8
    /// An unfolded quote grows to this, then scrolls inside.
    static let cap: CGFloat = 240
    /// Unfolding and folding: soft, a touch underdamped, and it turns from wherever it is.
    static let unfold = Animation.spring(response: 0.5, dampingFraction: 0.85)
    /// The quoted words, in the bubble, over the field and on the way between. In the quiet ink they
    /// were hard to read on the well by day.
    static var ink: Color { Theme.ink.opacity(0.8) }
    /// One line of the quote's footnote at this text size.
    #if os(iOS)
    static var line: CGFloat { UIFont.preferredFont(forTextStyle: .footnote).lineHeight }
    #else
    static var line: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .footnote)
        return font.ascender - font.descender + font.leading
    }
    #endif
    /// The strip's close control and its gap, beside its words (in place of a 12pt margin).
    static let close: CGFloat = 40
}

/// The quote's words in their well, unfolding far smoother than an open and close.
/// The whole quote is laid out once, at its final line breaks; only the
/// height that shows moves, between two lines and all of it (held to the cap, scrolling past
/// it), and a fade at its foot dissolves as it opens and comes back as it closes. No second
/// text, no line limit swapped, nothing reflows.
struct QuoteInset: View {
    let quote: MessageQuote
    /// The quoted message's whole words when it's in the thread; its excerpt otherwise.
    var words: String?
    var open = false
    var radius = Inset.radius
    /// There's more than two lines to show.
    @State private var more = false
    @State private var scroll = ScrollPosition(edge: .top)

    var body: some View {
        let words = words ?? quote.excerpt
        let openness: CGFloat = open ? 1 : 0
        RevealLayout(openness: openness) {
            quoteText(words).hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full in
                    more = full > Self.twoLines + 1
                }
            quoteText(words).lineLimit(2).hidden()
            ScrollView { quoteText(words) }
                .scrollPosition($scroll)
                .scrollDisabled(!open)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
        }
        .modifier(RevealFade(strength: more ? 1 - openness : 0))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(InsetWell(), in: .rect(cornerRadius: radius, style: .continuous))
        .contentShape(.rect(cornerRadius: radius, style: .continuous))
        // Folding from partway down a long quote goes back to its start on the way.
        .onChange(of: open) { _, open in
            if !open { withAnimation(Inset.unfold) { scroll.scrollTo(edge: .top) } }
        }
    }

    /// Two lines of footnote at this text size, for telling whether there's more.
    static var twoLines: CGFloat { Inset.line * 2 + 2 }

    private func quoteText(_ words: String) -> some View {
        Text(words)
            .font(.footnote)
            .lineSpacing(2)
            .multilineTextAlignment(.leading)
            .foregroundStyle(Inset.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The reveal's frame: as wide as the whole quote wants (up to what's offered), as tall as
/// `openness` puts it between two lines of it and all of it (held to the cap). Its first two
/// children are measured, never seen; the third, what shows, is laid out in that frame, so it
/// keeps its line breaks and is only clipped. Animatable, so each frame of the spring lays out
/// the bubble, and your words below ride with it.
struct RevealLayout: Layout {
    var openness: CGFloat

    nonisolated var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let across = ProposedViewSize(width: proposal.width, height: nil)
        let whole = subviews[0].sizeThatFits(across)
        let open = min(whole.height, Inset.cap)
        let shut = min(subviews[1].sizeThatFits(across).height, open)
        return CGSize(width: whole.width, height: shut + (open - shut) * max(0, openness))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let across = ProposedViewSize(width: bounds.width, height: nil)
        subviews[0].place(at: bounds.origin, proposal: across)
        subviews[1].place(at: bounds.origin, proposal: across)
        subviews[2].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The fade at the inset's foot: most of the way down when folded over more words,
/// gone when open.
struct RevealFade: ViewModifier, Animatable {
    var strength: CGFloat

    nonisolated var animatableData: CGFloat {
        get { strength }
        set { strength = newValue }
    }

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(1 - 0.8 * min(1, max(0, strength)))],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 16)
            }
        }
    }
}

/// Over the field while you reply: the quote in a well at the top of the glass bar, with a
/// way to let it go. When you send, the well flies up into your new bubble (QuoteFlight).
struct QuoteStrip: View {
    @Environment(QuoteFlight.self) private var flight: QuoteFlight?
    let quote: MessageQuote
    /// The same words the inset will show, its first line here, cut where it breaks.
    var words: String?
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(words ?? quote.excerpt)
                .font(.footnote)
                .lineSpacing(2)
                .foregroundStyle(Inset.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: Inset.line, alignment: .top)
                .clipped()
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.quiet)
                    .frame(width: 36, height: 30)
                    .fingerTap(width: 36, height: 30)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Cancel reply")
        }
        .padding(.leading, 12)
        .padding(.vertical, 2)
        .background(InsetWell(), in: .rect(cornerRadius: Inset.stripRadius, style: .continuous))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flight?.stripFrame = $0 }
        // Its flying copy has taken its place.
        .opacity(flight?.quote?.id == quote.id ? 0 : 1)
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(quote.isPassage ? "Asking about \(quote.excerpt)" : "Replying to \(quote.excerpt)")
    }
}

// MARK: Send morph

/// The quote's flight on send: the composer's well lifts off, travels up and settles
/// into the top of your new bubble as its inset, one shape the whole way, while the bubble
/// forms around it. The strip hides as the copy takes its place; the inset shows when the
/// copy lands. Under Reduce Motion there's no flight: the strip fades and the bubble arrives.
@MainActor
@Observable
final class QuoteFlight {
    /// Where the strip's well is, kept current by the strip.
    @ObservationIgnored var stripFrame: CGRect = .zero
    private(set) var quote: MessageQuote?
    /// The words the copy carries, as the landed inset will show them.
    private(set) var words = ""
    private(set) var from: CGRect = .zero
    private(set) var to: CGRect?
    /// The message (or "queued-<id>") whose inset it lands in.
    private(set) var targetID: String?
    private(set) var progress: CGFloat = 0
    private(set) var bubbleShown = false

    static let motion = Animation.spring(response: 0.45, dampingFraction: 0.86)

    /// Lifts the copy off the strip; false when the strip hasn't been laid out yet.
    @discardableResult
    func launch(_ quote: MessageQuote, words: String) -> Bool {
        guard stripFrame.width > 0 else { return false }
        self.quote = quote
        self.words = words
        from = stripFrame
        to = nil
        targetID = nil
        progress = 0
        bubbleShown = false
        return true
    }

    /// Where it's going: the new bubble's id. With none (the send didn't make one), it's done.
    func aim(at id: String?) {
        guard quote != nil else { return }
        guard let id else { return end() }
        targetID = id
        // A bubble that never says where it is doesn't hold the copy up.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if let self, self.targetID == id, self.to == nil { self.end() }
        }
    }

    /// The target's inset is laid out here: the first time, the copy sets off; after, it
    /// follows the inset wherever the thread moves it.
    func arrive(at frame: CGRect) {
        guard targetID != nil, quote != nil else { return }
        let first = to == nil
        to = frame
        guard first else { return }
        withAnimation(Self.motion, completionCriteria: .logicallyComplete) {
            progress = 1
        } completion: { [weak self] in
            self?.end()
        }
        withAnimation(.easeOut(duration: 0.26).delay(0.1)) { bubbleShown = true }
    }

    private func end() {
        quote = nil
        to = nil
        targetID = nil
        progress = 0
        bubbleShown = false
    }
}
