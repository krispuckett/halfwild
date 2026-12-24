import SwiftUI
import UIKit

// Replying to one message, as in iMessage: kept organized in the chat, and the agent knows
// you're replying to that one message. Reply in a message's menu, or a swipe right on it,
// puts its quote over the field; the quote goes with your next words, the server keeps it
// on your message and tells the agent which message you mean.

/// The inset as you use it: a tap unfolds it to the whole message and folds it back; a long
/// press goes to the message itself, with a light tap. Under a flight it hides, and says
/// where it is so the flying copy lands on it.
struct QuoteInsetControl: View {
    @Environment(QuoteFlight.self) private var flight: QuoteFlight?
    /// The message (or queued send) the inset is on.
    let id: String
    let quote: MessageQuote
    var words: String?
    var open = false
    var radius = Inset.radius
    var toggle: () -> Void = {}
    var jump: (String) -> Void = { _ in }

    private struct Spot: Equatable {
        let frame: CGRect
        let landing: Bool
    }

    var body: some View {
        let landing = flight?.targetID == id
        QuoteInset(quote: quote, words: words, open: open, radius: radius)
            .gesture(InsetTap(onTap: toggle))
            .gesture(InsetHold { jump(quote.id) })
            .opacity(landing ? 0 : 1)
            .onGeometryChange(for: Spot.self) { Spot(frame: $0.frame(in: .global), landing: landing) } action: { spot in
                if spot.landing { flight?.arrive(at: spot.frame) }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(quote.isPassage ? "Asking about: \(quote.excerpt)" : "Replying to: \(quote.excerpt)")
            // Its tap and its long press.
            .accessibilityAction(named: open ? "Fold quote" : "Unfold quote", toggle)
            .accessibilityAction(named: "Go to message") { jump(quote.id) }
    }
}

/// The inset's tap, UIKit's like its long press: a SwiftUI tap kept waiting on the long press
/// never came back to fire.
struct InsetTap: UIGestureRecognizerRepresentable {
    let onTap: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer { UITapGestureRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { onTap() }
    }
}

/// The inset's long press. UIKit's, so the bubble's own menu waits for it to fail on the
/// inset and never opens there; drags (the thread's scroll, the swipe to reply) don't wait.
struct InsetHold: UIGestureRecognizerRepresentable {
    let onHold: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.35
        press.delegate = context.coordinator
        return press
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        guard recognizer.state == .began else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onHold()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }
    }
}

/// Your words in your bubble, the quote's inset at its top.
struct WordsBubble: View {
    @Environment(QuoteFlight.self) private var flight: QuoteFlight?
    /// The message (or queued send) it shows.
    let id: String
    let words: AttributedString
    var quote: MessageQuote?
    /// The quoted message's words, and whether its inset is unfolded.
    var quoteWords: String?
    var quoteOpen = false
    var toggle: () -> Void = {}
    var jump: (String) -> Void = { _ in }
    /// It hasn't gone yet.
    var waiting = false

    var body: some View {
        // While its quote flies in, the bubble forms around where it will land.
        let forming = flight?.targetID == id && flight?.bubbleShown == false
        FillWidthStack {
            if let quote {
                QuoteInsetControl(id: id, quote: quote, words: quoteWords, open: quoteOpen, toggle: toggle, jump: jump)
                    .padding([.top, .horizontal], 6)
            }
            Text(words)
                .font(Theme.Message.bubbleFont)
                .lineSpacing(Theme.Message.bubbleLineSpacing)
                .textSelection(.enabled)
                .padding(quote == nil ? Theme.Message.bubblePadding
                                      : EdgeInsets(top: 9, leading: 18, bottom: 13, trailing: 18))
        }
        .background(Theme.bubble.opacity(waiting ? 0.6 : 1), in: .rect(cornerRadius: Theme.Message.bubbleRadius))
        .opacity(forming ? 0 : 1)
        .scaleEffect(forming ? 0.96 : 1, anchor: .top)
    }
}

/// A column as wide as its widest child (up to what's offered), each child laid out at that
/// width: the inset fills your bubble without widening a short reply past its words.
struct FillWidthStack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(proposal, subviews)
        let height = subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }

    private func width(_ proposal: ProposedViewSize, _ subviews: Subviews) -> CGFloat {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return min(ideal, proposal.width ?? ideal)
    }
}

// MARK: Send morph

/// The flying copy, over the whole chat. Frames are global, drawn here in this layer's own
/// space.
struct QuoteFlightLayer: View {
    let flight: QuoteFlight

    var body: some View {
        GeometryReader { proxy in
            if flight.quote != nil {
                let origin = proxy.frame(in: .global).origin
                let from = flight.from.offsetBy(dx: -origin.x, dy: -origin.y)
                FlyingInset(words: flight.words, from: from,
                            to: flight.to?.offsetBy(dx: -origin.x, dy: -origin.y) ?? from,
                            progress: flight.progress)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// One shape from the strip's well to the bubble's: its frame and corners move together, the
/// words reflow and a second line comes into view as it grows, and the bubble's tint comes up
/// under the well as it leaves the glass.
struct FlyingInset: View, Animatable {
    let words: String
    let from: CGRect
    let to: CGRect
    var progress: CGFloat
    /// The words run past two lines where it lands, so it arrives with the inset's fade.
    @State private var more = false

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = progress
        let rect = CGRect(x: from.minX + (to.minX - from.minX) * t, y: from.minY + (to.minY - from.minY) * t,
                          width: from.width + (to.width - from.width) * t, height: from.height + (to.height - from.height) * t)
        let shape = RoundedRectangle(cornerRadius: Inset.stripRadius + (Inset.radius - Inset.stripRadius) * t, style: .continuous)
        // The words' own column: the strip's beside its close control at the start, the
        // inset's at the end, so the first line breaks where it did in the strip and lands
        // breaking where the inset does.
        let column = max(1, rect.width - 24 - (Inset.close - 12) * (1 - t))
        // Read here, on the main actor: the geometry closure below may run off it.
        let twoLines = QuoteInset.twoLines
        quoteText
            .frame(width: column, height: max(1, rect.height - 16), alignment: .topLeading)
            .clipped()
            .modifier(RevealFade(strength: more ? t : 0))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(width: max(rect.width, 1), height: max(rect.height, 1), alignment: .topLeading)
            .background {
                shape.fill(Theme.bubble.opacity(min(1, t * 2.5)))
                shape.fill(InsetWell())
            }
            .clipShape(shape)
            .background {
                // Measured at the column it lands in, unseen.
                quoteText.frame(width: max(1, to.width - 24)).hidden()
                    .onGeometryChange(for: Bool.self) { $0.size.height > twoLines + 1 } action: { more = $0 }
            }
            .position(x: rect.midX, y: rect.midY)
    }

    private var quoteText: some View {
        Text(words)
            .font(.footnote)
            .lineSpacing(2)
            .multilineTextAlignment(.leading)
            .foregroundStyle(Inset.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Swipe to reply

/// A swipe right on a message replies to it, as in Messages: it slides with the finger, the
/// reply mark comes up in the space it leaves, a tap of the haptic says it will reply once
/// it's far enough, and it springs back either way. Only a mostly sideways drag that starts on
/// the message and clear of the screen's left edge (the threads panel's swipe) takes it.
struct ReplySwipe: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let id: String
    let enabled: Bool
    /// Where the mark sits beside the message: the first line of a reply, a bubble's middle.
    var alignment: Alignment = .leading
    let onReply: () -> Void
    @State private var offset: CGFloat = 0

    /// How far it goes before letting go replies.
    static let threshold: CGFloat = 60

    /// The finger's travel, followed one for one up to the threshold, then held back.
    static func travel(_ x: CGFloat) -> CGFloat {
        let x = max(0, x)
        return x <= threshold ? x : threshold + (x - threshold) * 0.3
    }

    private var progress: CGFloat { min(1, offset / Self.threshold) }
    private var armed: Bool { offset >= Self.threshold }

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .offset(x: offset)
                .background(alignment: alignment) {
                    // In the space the message leaves, centered in it.
                    Image(systemName: "arrowshape.turn.up.left")
                        .foregroundStyle(armed ? Theme.accent : Theme.quiet)
                        .opacity(Double(progress))
                        .scaleEffect(0.7 + 0.3 * progress)
                        .offset(x: max(0, (min(offset, Self.threshold) - 17) / 2))
                        .padding(.top, alignment == .topLeading ? 6 : 0)
                        .animation(.easeOut(duration: 0.15), value: armed)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .gesture(ReplyPan(changed: { offset = Self.travel($0) }, ended: release))
                .sensoryFeedback(.impact(weight: .light), trigger: armed) { _, now in now }
                .accessibilityAction(named: "Reply", onReply)
        } else {
            content
        }
    }

    private func release(_ x: CGFloat) {
        let replies = Self.travel(x) >= Self.threshold
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Theme.spring) { offset = 0 }
        if replies { onReply() }
    }

}

/// The swipe's own pan, so a drag up or down still scrolls the thread: it begins only for a
/// rightward, mostly sideways move that started clear of the left edge, and a long press, a
/// tap on a link or a card's button never moves it.
struct ReplyPan: UIGestureRecognizerRepresentable {
    /// The screen's left edge, where a drag opens the threads panel (RootView's edge swipe).
    static let edge: CGFloat = 30
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let x = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: changed(x)
        case .ended: ended(x)
        case .cancelled, .failed: ended(0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// A touch that comes down at the screen's left edge is the threads panel's, never this.
        /// Judged where it lands: by the time the pan could begin, the finger has moved on.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touch.location(in: nil).x >= ReplyPan.edge
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            return velocity.x > 0 && velocity.x > abs(velocity.y) * 1.4
        }

        /// A wide table or a code block in a reply scrolls sideways itself: its drag comes first.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer else { return false }
            return scroll.contentSize.width > scroll.bounds.width + 1
        }
    }
}
