import SwiftUI
import UIKit

// Ask inline: tap a word within a message to highlight text, and a small pill of tinted
// Liquid Glass comes up where you can ask a follow-up right in line. It takes the place of
// the older Ask About a Passage card.
//
// SwiftUI's Text selects only the whole of itself. So a tap on a word in one of the agent's
// replies lays a UITextView over that paragraph for the while, laid out as the Text is (same
// font, weights, line spacing and width, no insets) with its words in clear ink: the Text goes
// on drawing them, so nothing moves, and the selection over them is the system's own, its
// highlight, handles and loupe. (Drawing the words in the text view instead put a line a pixel
// off now and then, where UIKit and SwiftUI round a baseline differently.) A pill of tinted
// glass rises by the words with a field and send. What goes is your message with those words
// as its passage quote, as Ask did, and the answer comes in the thread. A tap anywhere else or
// a long scroll lets the words go.

/// The reply whose words a tap picks: set on the agent's words in the thread, never on their lift.
struct InlineAskScope: Equatable {
    let message: Message
    let threadID: String
}

extension EnvironmentValues {
    @Entry var inlineAskScope: InlineAskScope? = nil
}

/// The words picked in a reply and the question being asked about them. One for the chat.
@MainActor @Observable
final class InlineAsk {
    /// Which paragraph has the pick: the reply's id and the paragraph's place in it.
    private(set) var key: String? {
        didSet {
            guard key != oldValue else { return }
            if let oldValue { picks[oldValue]?.on = false }
            if let key { picks[key]?.on = true }
        }
    }
    /// Whether one paragraph has the pick. Each reads its own, so a pick redraws the paragraph it
    /// lands on and the one it leaves, and the pill following a scroll redraws the pill alone.
    @MainActor @Observable
    final class Pick {
        fileprivate(set) var on: Bool
        init(on: Bool) { self.on = on }
    }
    @ObservationIgnored private var picks: [String: Pick] = [:]

    func pick(of key: String) -> Pick {
        if let pick = picks[key] { return pick }
        let pick = Pick(on: key == self.key)
        picks[key] = pick
        return pick
    }
    private(set) var scope: InlineAskScope?
    /// The picked words, as the text view has them.
    private(set) var range = NSRange(location: 0, length: 0)
    private(set) var words = ""
    /// The words' bounds in their paragraph, and the paragraph's frame on screen.
    private(set) var bounds: CGRect = .zero
    private(set) var paragraph: CGRect = .zero
    /// The pill's field has the keyboard.
    var typing = false
    var question = ""
    /// Counts picks, so a tap that began on one pick ends only that one.
    private(set) var generation = 0
    /// Where the pill is on screen: a touch there is the pill's.
    @ObservationIgnored var pillFrame: CGRect = .zero
    /// The screen the thread is on: words scrolled out of it let go.
    @ObservationIgnored var screen: CGRect = .infinite

    /// The picked words on screen.
    var rect: CGRect { bounds.offsetBy(dx: paragraph.minX, dy: paragraph.minY) }

    /// Picked, and placed: the text view has laid the words out and their paragraph has its place
    /// on screen, so the pill rises where they are, not where the last pick was.
    var placed: Bool { key != nil && laidOut && seen }
    private var laidOut = false
    private var seen = false

    func pick(key: String, scope: InlineAskScope, range: NSRange, words: String) {
        generation += 1
        if self.key != key { question = "" }
        self.key = key
        self.scope = scope
        self.range = range
        self.words = words
        laidOut = false
        seen = false
        typing = false
    }

    /// The handles moved, or the pick first took its place.
    func update(range: NSRange, words: String, bounds: CGRect) {
        self.range = range
        self.words = words
        self.bounds = bounds
        laidOut = bounds != .zero
    }

    /// The paragraph moved on screen (a scroll, the keyboard). Out of sight while you aren't
    /// typing, the pick lets go.
    func place(_ frame: CGRect) {
        paragraph = frame
        seen = true
        let words = rect
        if !typing, laidOut, words.maxY < screen.minY || words.minY > screen.maxY { end() }
    }

    /// Lets the words go. With a generation, only if it's still that pick. Where they were, the
    /// question and whether you were typing stay as they were, so the pill leaves from where it is.
    func end(_ generation: Int? = nil) {
        guard key != nil, generation == nil || generation == self.generation else { return }
        key = nil
        scope = nil
        pillFrame = .zero
    }
}

// MARK: The words

/// What a tap on a paragraph's words landed on.
enum WordHit: Equatable {
    case word(NSRange)
    case link(URL)

    /// The word under `point`, or the link, laid out at `width` as the Text lays it out. Only on
    /// the lines themselves: past a line's end or between paragraphs is nothing.
    static func at(_ point: CGPoint, in text: NSAttributedString, width: CGFloat) -> WordHit? {
        guard text.length > 0, width > 0 else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let glyph = layout.glyphIndex(for: point, in: container)
        var lineGlyphs = NSRange()
        let line = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        guard line.insetBy(dx: -12, dy: -6).contains(point) else { return nil }
        let index = layout.characterIndexForGlyph(at: glyph)
        if index < storage.length, let url = storage.attribute(.link, at: index, effectiveRange: nil) as? URL {
            return .link(url)
        }
        let lineChars = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        return word(near: index, in: storage.string as NSString, line: lineChars).map(WordHit.word)
    }

    /// The word at `index`, or the nearest on its line when it falls on a space or a mark.
    static func word(near index: Int, in string: NSString, line: NSRange) -> NSRange? {
        var best: (range: NSRange, distance: Int)?
        string.enumerateSubstrings(in: line, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if NSLocationInRange(index, range) {
                best = (range, 0)
                stop.pointee = true
                return
            }
            let distance = index < range.location ? range.location - index : index - NSMaxRange(range) + 1
            if best == nil || distance < best!.distance { best = (range, distance) }
        }
        return best?.range
    }
}

/// A paragraph of a reply, as the text view lays it out: the Text's runs in UIKit's terms, in
/// clear ink, since the Text under it draws the words.
enum PickedText {
    /// `rightToLeft`: in a list laid out from the right, whose lines start there.
    static func make(_ text: AttributedString, size: CGFloat, lineSpacing: CGFloat, rightToLeft: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        if rightToLeft {
            paragraph.alignment = .right
            paragraph.baseWritingDirection = String(text.characters).readsRightToLeft ? .rightToLeft : .leftToRight
        }
        let base = UIFont.systemFont(ofSize: size)
        let output = NSMutableAttributedString()
        for run in text.runs {
            var font = base
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: UIColor.clear, .paragraphStyle: paragraph]
            if let intent = run.inlinePresentationIntent {
                // Bold as the Text bolds: the system font's own bold weight.
                if intent.contains(.code) {
                    font = .monospacedSystemFont(ofSize: size, weight: intent.contains(.stronglyEmphasized) ? .bold : .regular)
                } else if intent.contains(.stronglyEmphasized) {
                    font = .systemFont(ofSize: size, weight: .bold)
                }
                if intent.contains(.emphasized), let descriptor = font.fontDescriptor.withSymbolicTraits(
                    font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                    font = UIFont(descriptor: descriptor, size: size)
                }
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attributes[.strikethroughColor] = UIColor.clear
                }
            }
            if let link = run.link {
                attributes[.link] = link
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = UIColor.clear
            }
            attributes[.font] = font
            output.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return output
    }
}

/// A paragraph of the agent's reply that a tap picks words in. Elsewhere (the lift, the reader,
/// a card) there's no scope, and the Text is left as it is.
struct PickableWords: ViewModifier {
    @Environment(\.inlineAskScope) private var scope
    @Environment(InlineAsk.self) private var ask: InlineAsk?
    @Environment(\.layoutDirection) private var direction
    /// Its place in the reply: the paragraph's index, and the item's in a list.
    let block: String
    let text: AttributedString
    let size: CGFloat
    let lineSpacing: CGFloat
    /// Off for a done item in a list, struck through in the quiet ink.
    var enabled = true
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        if enabled, let scope, let ask, scope.message.isStored {
            let key = "\(scope.message.id)#\(block)"
            let picked = ask.pick(of: key).on
            content
                // The Text draws the words; the text view over them, the selection.
                .overlay {
                    if picked {
                        PickedWords(text: made,
                                    ask: ask, generation: ask.generation, typing: ask.typing)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ask.place($0) }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .gesture(SpatialTapGesture().onEnded { tap($0.location, key: key, scope: scope, ask: ask) }, isEnabled: !picked)
        } else {
            content
        }
    }

    private var made: NSAttributedString {
        PickedText.make(text, size: size, lineSpacing: lineSpacing, rightToLeft: direction == .rightToLeft)
    }

    /// A tap on a word picks it. A tap on a link is the link's: the Text opens it.
    private func tap(_ point: CGPoint, key: String, scope: InlineAskScope, ask: InlineAsk) {
        let made = made
        guard case .word(let range) = WordHit.at(point, in: made, width: width) else { return }
        let words = (made.string as NSString).substring(with: range)
        UISelectionFeedbackGenerator().selectionChanged()
        ask.pick(key: key, scope: scope, range: range, words: words)
    }
}

/// The picked paragraph's words in a text view over the Text, the selection the system's.
struct PickedWords: UIViewRepresentable {
    let text: NSAttributedString
    let ask: InlineAsk
    let generation: Int
    /// The pill's field has the keyboard: the words keep their highlight without the handles.
    let typing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(ask: ask, generation: generation) }

    func makeUIView(context: Context) -> PickedTextView {
        let view = PickedTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.clipsToBounds = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.adjustsFontForContentSizeCategory = false
        view.tintColor = UIColor(Theme.accent)
        view.linkTextAttributes = [:]
        view.attributedText = text
        context.coordinator.shown = text
        view.delegate = context.coordinator
        view.attached = { [weak coordinator = context.coordinator] view in coordinator?.attached(view) }
        return view
    }

    func updateUIView(_ view: PickedTextView, context: Context) {
        context.coordinator.ask = ask
        // New words only when the reply's are (its text view's own copy comes back changed).
        if context.coordinator.shown.map(text.isEqual(to:)) != true, !typing {
            context.coordinator.shown = text
            view.attributedText = text
        }
        context.coordinator.setTyping(typing, in: view)
    }

    /// Exactly the Text's frame: the overlay offers it.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PickedTextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleUIView(_ view: PickedTextView, coordinator: Coordinator) {
        coordinator.detach()
        if view.isFirstResponder { view.resignFirstResponder() }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var ask: InlineAsk
        let generation: Int
        /// The words as last given to the text view.
        var shown: NSAttributedString?
        private weak var view: PickedTextView?
        private var typing = false
        private var recognizers: [UIGestureRecognizer] = []

        init(ask: InlineAsk, generation: Int) {
            self.ask = ask
            self.generation = generation
        }

        /// In the window: the pick selected and shown with its handles, and the window watched
        /// for a tap elsewhere or a long drag.
        func attached(_ view: PickedTextView) {
            guard let window = view.window else { return detach() }
            self.view = view
            view.becomeFirstResponder()
            view.selectedRange = ask.range
            report(view)
            guard recognizers.isEmpty else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tappedElsewhere))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
            for recognizer in [tap, pan] {
                recognizer.cancelsTouchesInView = false
                recognizer.delaysTouchesEnded = false
                recognizer.delegate = self
                window.addGestureRecognizer(recognizer)
            }
            recognizers = [tap, pan]
        }

        func detach() {
            for recognizer in recognizers { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizers = []
        }

        /// The field took the keyboard: the words hold a highlight of their own until it's given back,
        /// then the system's selection returns.
        func setTyping(_ typing: Bool, in view: PickedTextView) {
            guard typing != self.typing else { return }
            self.typing = typing
            let range = ask.range
            guard NSMaxRange(range) <= view.textStorage.length else { return }
            if typing {
                view.textStorage.addAttribute(.backgroundColor, value: Self.highlight, range: range)
            } else {
                view.textStorage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: view.textStorage.length))
                view.becomeFirstResponder()
                view.selectedRange = range
            }
        }

        /// The system's selection tint, as near as a highlight of our own can be.
        static var highlight: UIColor { UIColor(Theme.accent).withAlphaComponent(0.2) }

        func report(_ view: UITextView) {
            let range = view.selectedRange
            guard range.length > 0, NSMaxRange(range) <= (view.text as NSString).length,
                  let selected = view.selectedTextRange else { return }
            let bounds = view.selectionRects(for: selected).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
                .reduce(CGRect.null) { $0.union($1) }
            let words = (view.text as NSString).substring(with: range)
            ask.update(range: range, words: words, bounds: bounds.isNull ? .zero : bounds)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if textView.selectedRange.length > 0 {
                report(textView)
                return
            }
            // A collapse: a tap in the words (pick the word there instead), or the field taking
            // the keyboard (keep the pick). Judged once the touch is done.
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView = textView as? PickedTextView, !self.typing,
                      textView.isFirstResponder, textView.selectedRange.length == 0 else { return }
                if let touch = textView.lastTouch, Date.now.timeIntervalSince(touch.at) < 1,
                   case .word(let range) = WordHit.at(touch.point, in: textView.attributedText, width: textView.bounds.width) {
                    textView.selectedRange = range
                    UISelectionFeedbackGenerator().selectionChanged()
                } else {
                    self.ask.end(self.generation)
                }
            }
        }

        /// No edit menu: the pill is what a pick is for.
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            UIMenu(children: [])
        }

        @objc private func tappedElsewhere() { ask.end(generation) }

        /// A drag of more than a short way, outside the words and the pill, is a scroll away.
        @objc private func dragged(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .changed, !typing, abs(pan.translation(in: nil).y) > 120 else { return }
            ask.end(generation)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let point = touch.location(in: nil)
            if ask.pillFrame.insetBy(dx: -6, dy: -6).contains(point) { return false }
            guard let view else { return true }
            if let touched = touch.view, touched.isDescendant(of: view) { return false }
            if view.convert(view.bounds, to: nil).contains(point) { return false }
            // The handles' knobs hang a little outside the words, at their start and end.
            guard let range = view.selectedTextRange else { return true }
            let start = view.convert(view.caretRect(for: range.start), to: nil)
            let end = view.convert(view.caretRect(for: range.end), to: nil)
            return ![start, end].contains { $0.insetBy(dx: -22, dy: -22).contains(point) }
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// The picked words' text view: it remembers where the last touch landed, so a tap in the words
/// moves the pick, and has no edit menu of its own.
final class PickedTextView: UITextView {
    var lastTouch: (point: CGPoint, at: Date)?
    var attached: (PickedTextView) -> Void = { _ in }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { attached(self) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first { lastTouch = (touch.location(in: self), .now) }
        super.touchesBegan(touches, with: event)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
}

// MARK: The pill

/// The composer while a pick's pill has the keyboard (the pill is the only field
/// then). Faded and out of reach from outside, the bar itself as it is; it comes back when the
/// pick goes, by a send or a tap elsewhere. A tap where it was is a tap elsewhere.
struct InlineAskStepsAside: ViewModifier {
    @Environment(InlineAsk.self) private var ask: InlineAsk?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let away = ask.map { $0.key != nil && $0.typing } ?? false
        content
            .opacity(away ? 0 : 1)
            .scaleEffect(away && !reduceMotion ? 0.96 : 1, anchor: .bottom)
            .allowsHitTesting(!away)
            .accessibilityHidden(away)
            .animation(reduceMotion ? Theme.content : Theme.spring, value: away)
    }
}

/// The chat's host for picks: the pill over everything, and the pick let go with the thread.
struct InlineAskHost: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ask = InlineAsk()
    /// The composer's resting height: the pill keeps clear of it beside the words.
    let reserve: CGFloat

    func body(content: Content) -> some View {
        content
            .environment(ask)
            .overlay { InlineAskLayer(ask: ask, reserve: reserve, send: send) }
            .onChange(of: model.currentThreadID) { ask.end() }
    }

    /// Your question goes as your message, the picked words its passage quote, and the pick lets go.
    private func send() {
        guard let scope = ask.scope,
              model.ask(ask.question, about: ask.words, in: scope.message, threadID: scope.threadID) else { return }
        withAnimation(reduceMotion ? Theme.content : Theme.spring) { ask.end() }
    }
}

/// Where the pill goes: over the picked words, as the system's edit menu sits, so the words after
/// them stay clear for the end handle; under them when there's no room above; and while you type,
/// in the composer's place just above the keyboard, as wide as its bar, the words quoted in it.
struct InlineAskLayer: View {
    @Bindable var ask: InlineAsk
    let reserve: CGFloat
    let send: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var size = CGSize(width: 236, height: 44)
    /// The pill's width by the words, growing with the text.
    @ScaledMetric(relativeTo: .body) private var small: CGFloat = 236

    /// The pill's glass: ink at 80%, its words in paper. A breath of the accent on clear glass
    /// let the words under it read through; ink was picked over gold and paper as a bit less
    /// harsh, and 80% over 65% and a quieter tint.
    private var glass: Glass { .regular.tint(Theme.ink.opacity(0.8)).answering }

    var body: some View {
        GeometryReader { proxy in
            let screen = proxy.frame(in: .global)
            // The pill comes and goes in its own frame, which is then placed: its rise and its
            // scale are the pill's, not the screen's.
            ZStack {
                if ask.placed {
                    pill
                        .frame(width: pillWidth(proxy))
                        .glassEffect(glass, in: .rect(cornerRadius: Theme.Radius.pill, style: .continuous))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            ask.pillFrame = frame
                        }
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.94, anchor: .bottom)),
                            removal: .opacity.combined(with: .scale(scale: 0.94))))
                }
            }
            .position(place(in: proxy, screen: screen))
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ask.screen = $0 }
        .animation(reduceMotion ? Theme.content : Theme.spring, value: ask.placed)
        .animation(reduceMotion ? Theme.content : Theme.spring, value: ask.typing)
        .onChange(of: focused) { _, now in
            guard ask.key != nil else { return }
            ask.typing = now
        }
        .onChange(of: ask.key) { _, key in if key == nil { focused = false } }
    }

    /// The pill's center: over the words with air for the start handle's knob, under them (clear
    /// of the end handle's) when above runs under the header, and where the composer's bar was
    /// while you type.
    private func place(in proxy: GeometryProxy, screen: CGRect) -> CGPoint {
        let width = proxy.size.width
        // Inside the safe area, whose bottom is the keyboard's top while you type: clear of the
        // header at the top and the composer at the bottom.
        let top: CGFloat = 64
        let bottom = proxy.size.height - reserve - 8
        if ask.typing {
            // The bar's own bottom: its 9 points above the keyboard.
            return CGPoint(x: width / 2, y: proxy.size.height - 9 - size.height / 2)
        }
        let words = ask.rect.offsetBy(dx: -screen.minX, dy: -screen.minY)
        let x = min(max(words.midX, 16 + size.width / 2), width - 16 - size.width / 2)
        let above = words.minY - 18 - size.height
        // Over a reply's first paragraph, above runs up onto the agent's name: under the words instead.
        let first = ask.key.map { $0.hasSuffix("#0") || $0.hasSuffix("#0.0") } ?? false
        let onName = first && above < ask.paragraph.minY - screen.minY
        if (above >= top && !onName) || words.maxY + 22 + size.height > bottom {
            return CGPoint(x: x, y: max(above, top) + size.height / 2)
        }
        return CGPoint(x: x, y: words.maxY + 22 + size.height / 2)
    }

    /// Small by the words; the composer bar's own width while you type.
    private func pillWidth(_ proxy: GeometryProxy) -> CGFloat {
        let bar = min(proxy.size.width, Theme.Message.maxWidth) - 2 * Theme.glassInset
        return ask.typing ? bar : min(small, bar)
    }

    private var canSend: Bool { !ask.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A field and send in one piece of glass, tinted as the composer's send is.
    private var pill: some View {
        VStack(alignment: .leading, spacing: 0) {
            if ask.typing {
                Text("\u{201C}\(ask.words.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}")
                    .font(.footnote)
                    .foregroundStyle(Theme.paper.opacity(0.7))
                    .lineLimit(1)
                    .padding(.leading, 18)
                    .padding(.trailing, 14)
                    .padding(.top, 11)
                    .transition(.opacity)
                    .accessibilityLabel("Asking about \(ask.words)")
            }
            HStack(spacing: 4) {
                TextField("Ask \(Brand.name)", text: $ask.question, prompt: Text("Ask \(Brand.name)").foregroundStyle(Theme.paper.opacity(0.7)))
                    .font(.body)
                    .foregroundStyle(Theme.paper)
                    .focused($focused)
                    .accessibilityLabel("Ask \(Brand.name)")
                    .submitLabel(.send)
                    .onSubmit { if canSend { send() } }
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.paper.opacity(canSend ? 1 : 0.35))
                        .frame(width: 38, height: 38)
                        .fingerTap(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("Send")
            }
            .padding(.leading, 18)
            .padding(.trailing, 3)
            .frame(minHeight: 44)
        }
    }
}

extension AppModel {
    /// Your question on words you picked in a reply: sent as your message with those words as
    /// its passage quote, the way Ask About a Passage sent them. Only on a message the server has.
    @discardableResult
    func ask(_ question: String, about words: String, in message: Message, threadID: String) -> Bool {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard message.isStored, !question.isEmpty else { return false }
        let quote = MessageQuote.passage(words, in: message)
        guard !quote.excerpt.isEmpty else { return false }
        send(question, in: threadID, quote: quote)
        return true
    }
}
