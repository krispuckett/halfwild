import SwiftUI
import UIKit

// The reminder deck: several reminder cards in one reply got unwieldy, so they stack,
// offset a little, and you swipe through what was created. Of three designs tried (a
// notification stack, a deck, a riffled hand), the deck won: the soonest
// reminder still ahead on top, the next ones beneath it a touch askew, swiped sideways a card
// at a time, a tap to fan them all out. Every card keeps its own Undo: its state lives on
// the to-do list in AppModel, so it holds through the deck opening and closing.

/// A reply's cards under its words, ten apart. Each run of reminder and reminder-update cards
/// side by side is one deck (a run of one is its card as it always was), and every other card
/// stays as it was. Links aren't here: the gallery above shows them.
struct CardColumn: View {
    let cards: [Card]
    let messageID: String
    /// The reply's row in the thread, which keeps its id as the reply takes the server's.
    let rowID: String
    let context: CardContext

    var body: some View {
        VStack(spacing: 10) {
            ForEach(CardRun.runs(cards)) { run in
                if run.isReminders {
                    ReminderStack(items: run.items, messageID: messageID, context: context)
                } else if let item = run.items.first {
                    CardView(card: item.card, context: context.keyed("\(messageID)#\(item.index)"))
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: CardSpots.self,
                                                       value: [.init(index: item.index, frame: geometry.frame(in: .named(ReplyStart.space)))])
                            }
                        }
                        .modifier(StartMark(id: ReplyStart.card(item.index, in: rowID)))
                }
            }
        }
    }
}

/// Where each of a reply's cards sits in it, top to bottom, for the thread to tell one that can't be
/// seen whole. A deck isn't counted: it's fanned out by hand, and holds the thread itself.
struct CardSpots: PreferenceKey {
    struct Spot: Equatable, Sendable {
        /// The card's place among the reply's cards.
        let index: Int
        let frame: CGRect
    }

    static let defaultValue: [Spot] = []

    static func reduce(value: inout [Spot], nextValue: () -> [Spot]) { value += nextValue() }
}

/// Which decks are fanned open, and which card tops each, by message and run, so a row rebuilt
/// as the thread scrolls stays as you left it.
@MainActor
@Observable
final class StackMemory {
    static let shared = StackMemory()
    var open: Set<String> = []
    /// The top card, by its index in the reply.
    var top: [String: Int] = [:]
}

/// Each deck's order, worked out when its cards change or a minute turns, and kept, because
/// swiping through cards was slow. Worked out on every read, it was read some seventy
/// times a frame, each parsing every card's time: about 47 ms a frame in a Release build, so a
/// swipe drew at about twenty frames a second.
@MainActor
final class DeckOrders {
    static let shared = DeckOrders()
    private var kept: [String: (cards: [Card], minute: Int, order: [Int])] = [:]

    func order(_ key: String, _ items: [CardRun.Item], minute: Int) -> [Int] {
        let cards = items.map(\.card)
        if let kept = kept[key], kept.minute == minute, kept.cards == cards { return kept.order }
        let order = CardRun.timeOrder(items)
        kept[key] = (cards, minute, order)
        return order
    }

    static func minute(_ date: Date = .now) -> Int { Int(date.timeIntervalSinceReferenceDate / 60) }
}

/// A run of reminder cards held as a deck: the soonest still ahead on top, the next ones beneath
/// it, a step lower and a touch askew; a sideways swipe turns to the next or the one before, and
/// a tap fans the deck out into a column, in the same order, until Collapse folds it back.
struct ReminderStack: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let items: [CardRun.Item]
    let messageID: String
    let context: CardContext

    /// Each card's own height, by its index in the reply, and the column's width.
    @State private var heights: [Int: CGFloat] = [:]
    @State private var width: CGFloat = 350
    /// The finger's sideways travel, and the card the deck is turning to (its place in the order)
    /// while a flick finishes; `turns` tells one flick's landing from the next.
    @State private var drag: CGFloat = 0
    @State private var turning: Int?
    @State private var turns = 0
    /// The top card as this row turns it, by its index in the reply; kept in the memory too.
    @State private var deckTop: Int?
    /// The minute the order holds for: a new one can move a card whose time has just passed.
    @State private var minute = DeckOrders.minute()
    /// Two fingers on the deck: how far it's fanned toward the column while they move, which
    /// pinch it is, and whether it began open.
    @State private var reveal: CGFloat?
    @State private var pinches = 0
    /// Each step of the fingers, which the cards follow on their own short springs; and each
    /// landing, for the soft tap as it settles.
    @State private var pinchSteps = 0
    @State private var landings = 0
    @State private var pinchedOpen = false
    @State private var pinchClock = PinchClock()

    private final class PinchClock {
        var held = Date.distantPast
        var progress: CGFloat = 0
        /// Where the fingers came down, from the deck's top.
        var focus: CGFloat = 0
    }

    private var memory: StackMemory { .shared }
    private var key: String { "\(messageID)#\(items.first?.index ?? 0)" }
    private var count: Int { items.count }
    private var stacked: Bool { count > 1 }
    private var open: Bool { memory.open.contains(key) }

    /// Where every card sits, worked out once each time the deck draws.
    private var layout: Layout {
        let order = DeckOrders.shared.order(key, items, minute: minute)
        let index = deckTop ?? memory.top[key]
        let top = index.flatMap { index in order.firstIndex { items[$0].index == index } } ?? 0
        return Layout(order: order, top: top, heights: items.map { heights[$0.index] ?? 150 }, width: width,
                      drag: drag, open: open, reveal: reveal)
    }

    var body: some View {
        let deck = layout
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.element.id) { position, item in
                    card(item, slot: deck.slot(position), paper: deck.paper(position),
                         depth: (deck.place[position] - deck.top + count) % count)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: deck.height, alignment: .top)
            // Under the fingers the deck's height trails with its last card, so none runs past it.
            .animation(follow(depth: count - 1), value: pinchSteps)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(Rectangle())
            .onTapGesture { if stacked, !open { toggle() } }
            // Always ready for the next swipe, even while the last card is still in the air.
            .gesture(StackPan(enabled: stacked && !open, began: panBegan, ended: settle) { drag = $0 })
            .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: turns) { _, now in now > 0 }
            // Spread on the deck to fan it open, pinch the column to fold it, the cards following
            // the fingers like a pinch in Photos.
            .gesture(StackPinch(enabled: stacked && turning == nil, began: pinchBegan, changed: pinchChanged,
                                ended: pinchEnded))
            .sensoryFeedback(.selection, trigger: reveal.map { $0 >= 0.5 }) { old, now in
                old != nil && now != nil && old != now
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.5), trigger: landings) { _, now in now > 0 }
            .accessibilityElement(children: .contain)
            .accessibilityActions {
                if stacked {
                    Button(open ? "Collapse" : "Show all", action: toggle)
                    if !open {
                        Button("Next card") { turn(to: (deck.top + 1) % count) }
                        Button("Previous card") { turn(to: (deck.top - 1 + count) % count) }
                    }
                }
            }
            if stacked {
                footer(top: turning ?? deck.top, shown: reveal.map { Double(min(1, max(0, $0))) } ?? (open ? 1 : 0))
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? Theme.content : Theme.spring, value: stacked)
        .task(id: stacked) { await keepTime() }
    }

    // MARK: Cards

    private func card(_ item: CardRun.Item, slot: Slot, paper: CGFloat, depth: Int) -> some View {
        CardView(card: item.card, context: context.keyed("\(messageID)#\(item.index)"))
            .opacity(slot.content)
            .animation(faces, value: open)
            // A tall face never hangs past its paper as the card shrinks to the deck's size. A card
            // on its own has neither, and is drawn as it always was.
            .mask(alignment: .top) {
                if stacked {
                    RoundedRectangle(cornerRadius: Theme.Radius.card).frame(height: paper)
                } else {
                    Rectangle()
                }
            }
            .background(alignment: .top) { plate(slot, height: paper) }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured($0, for: item.index) }
            // Every card on the one spring the deck opens or closes on, with its height and its
            // count: each on its own staggered spring, they crossed one another at different times
            // and the deck's foot moved apart from them.
            .modifier(Pose(x: slot.x, y: slot.y, scale: slot.scale, angle: slot.angle, pivot: slot.pivot))
            // Under the fingers each card follows on its own short spring, the front card first and
            // each one beneath a beat later, so the deck unfurls like a fan of paper.
            .animation(follow(depth: depth), value: pinchSteps)
            .zIndex(slot.z)
            .allowsHitTesting(slot.touchable)
            .accessibilityHidden(!slot.touchable)
    }

    /// The card's own paper under it, so a card never shows the one beneath through its wash;
    /// for a card whose face is hidden, the blank card: the wash and hairline of a card, and its
    /// shadow on the one below.
    private func plate(_ slot: Slot, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
        return shape.fill(Theme.paper.opacity(stacked ? 1 : 0))
            .overlay { shape.fill(Theme.Card.fill).opacity(slot.plate) }
            .overlay { shape.strokeBorder(Theme.line, lineWidth: Theme.Card.stroke).opacity(slot.plate) }
            .shadow(color: shadow.opacity(stacked ? slot.shadow : 0), radius: 14, y: 6)
            .animation(faces, value: open)
            // Its height travels with the card, so a tall face never hangs past its paper.
            .frame(height: height)
    }

    /// Soft and warm on paper; deeper at night, where ink would glow.
    private var shadow: Color { colorScheme == .dark ? .black.opacity(0.42) : Color(red: 0.2, green: 0.17, blue: 0.1).opacity(0.11) }

    private func measured(_ value: CGFloat, for index: Int) {
        guard heights[index] != value else { return }
        if heights[index] == nil || !stacked || open {
            // In the column the card has already grown; its paper keeps up at once.
            heights[index] = value
        } else {
            // A card's words changing (Moved, once it's applied) grows the deck in the spring.
            withAnimation(reduceMotion ? Theme.content : Theme.spring) { heights[index] = value }
        }
    }

    // MARK: Where each card sits

    /// One card's place: moved, scaled from its top center and turned about a pivot; whether its
    /// face shows, or only the blank card; its shadow; and whether it takes a tap.
    fileprivate struct Slot {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var scale: CGFloat = 1
        var angle: CGFloat = 0
        var pivot: CGPoint = .zero
        var content: Double = 1
        var plate: Double = 0
        var shadow: Double = 0
        var plateHeight: CGFloat?
        var z: Double = 0
        var touchable = true
    }

    /// The whole deck at one moment: the order, the top, each card's height, the drag. A value,
    /// so a frame of a swipe works it out once and reads it as often as it likes.
    fileprivate struct Layout {
        /// Places in the run, soonest still ahead first; and each card's place in that order.
        let order: [Int]
        let top: Int
        let heights: [CGFloat]
        let width: CGFloat
        let drag: CGFloat
        let open: Bool
        /// A pinch under way: how far the deck is fanned toward the column, 0 to 1.
        let reveal: CGFloat?
        let place: [Int]

        init(order: [Int], top: Int, heights: [CGFloat], width: CGFloat, drag: CGFloat, open: Bool,
             reveal: CGFloat? = nil) {
            self.order = order
            self.top = top
            self.heights = heights
            self.width = width
            self.drag = drag
            self.open = open
            self.reveal = reveal
            var place = Array(repeating: 0, count: order.count)
            for (at, position) in order.enumerated() { place[position] = at }
            self.place = place
        }

        var count: Int { order.count }
        var stacked: Bool { count > 1 }

        /// Each card beneath sits this much lower, a hair narrower, and a touch askew.
        static let peek: CGFloat = 8
        static let narrowing: CGFloat = 0.028
        static let tilts: [CGFloat] = [0, -1.3, 1.0]

        /// How far the drag has brought the next card up, or the one before in.
        var progress: CGFloat { min(1, abs(drag) / (width * 0.6)) }

        /// The card `steps` from the top, by its place in the run.
        func card(_ steps: Int) -> Int { order[(top + steps + count * 2) % count] }

        /// The top card's height, easing to the next one's as the drag brings it up.
        var deckHeight: CGFloat {
            if drag < 0 { return lerp(heights[card(0)], heights[card(1)], progress) }
            if drag > 0 { return lerp(heights[card(0)], heights[card(-1)], progress) }
            return heights[card(0)]
        }

        var columnHeight: CGFloat { heights.reduce(0, +) + CGFloat(count - 1) * 10 }
        var foldedHeight: CGFloat { deckHeight + Self.peek * CGFloat(min(count - 1, 2)) }

        var height: CGFloat {
            guard stacked else { return columnHeight }
            if let reveal { return lerp(foldedHeight, columnHeight, min(1, max(0, reveal))) * (1 + max(0, reveal - 1) * 0.6) }
            return open ? columnHeight : foldedHeight
        }

        /// The height of a card's paper, which its face is cut to.
        func paper(_ position: Int) -> CGFloat { slot(position).plateHeight ?? heights[position] }

        func slot(_ position: Int) -> Slot {
            guard stacked else { return columnSlot(position) }
            // Pinched: every card on the line between its place in the deck and in the column.
            if let reveal {
                let from = deckSlot(position), to = columnSlot(position), t = min(1, max(0, reveal))
                // Lifted while it travels: a whisper of shadow, gone as it lands at either end.
                let lift = Double(4 * t * (1 - t)) * 0.7
                // Past fully open the column breathes a little wider; past folded the deck draws in.
                let wider = 1 + max(0, reveal - 1) * 0.6
                let tighter = 1 + min(0, reveal) * 0.4
                return Slot(x: lerp(from.x, to.x, t), y: lerp(from.y, to.y, t) * wider,
                            scale: lerp(from.scale, to.scale, t) * tighter,
                            angle: lerp(from.angle, to.angle, t), pivot: from.pivot,
                            content: from.content + (to.content - from.content) * Double(t),
                            plate: from.plate * Double(1 - t), shadow: max(from.shadow * Double(1 - t), lift),
                            plateHeight: lerp(from.plateHeight ?? heights[position], heights[position], t),
                            z: from.z, touchable: false)
            }
            return open ? columnSlot(position) : deckSlot(position)
        }

        /// Open, or a run of one: the column, each card as it always was, in the order. Still
        /// stacked as the deck is, so the top card stays in front as it goes to its place and the
        /// one coming up to the top comes out from behind it, never blank in front.
        private func columnSlot(_ position: Int) -> Slot {
            let depth = (place[position] - top + count) % count
            let y = order.prefix(place[position]).reduce(CGFloat(0)) { $0 + heights[$1] + 10 }
            return Slot(y: y, z: Double(count - depth))
        }

        private func deckSlot(_ position: Int) -> Slot {
            let depth = (place[position] - top + count) % count
            let pivot = CGPoint(x: width / 2, y: heights[position] + 60)
            // Dragged right: the card at the back comes in from the left, over the top.
            if drag > 0, depth == count - 1 {
                let x = -(width + 28) + drag
                return Slot(x: x, angle: x / width * 7, pivot: pivot, shadow: 1, z: 200)
            }
            // Dragged left: the top card goes with the finger, turning a little as a card does.
            if drag < 0, depth == 0 {
                return Slot(x: drag, angle: drag / width * 7, pivot: pivot, shadow: 1, z: 150)
            }
            var level = CGFloat(depth)
            if drag < 0 { level = max(0, level - progress) } else if drag > 0 { level += progress }
            return slot(position, level: level)
        }

        /// A card `level` deep in the deck, between whole steps while a drag moves them all. Those
        /// deeper than the deck shows wait exactly behind the last edge, whole.
        private func slot(_ position: Int, level: CGFloat) -> Slot {
            let step = min(level, 2)
            let scale = 1 - Self.narrowing * step
            let face = max(0, 1 - level * 1.8)
            let plateHeight = level < 0.001 ? heights[position] : lerp(heights[position], deckHeight, min(1, level))
            let tilt = step <= 1 ? lerp(Self.tilts[0], Self.tilts[1], step) : lerp(Self.tilts[1], Self.tilts[2], step - 1)
            let fade = step <= 1 ? 1 : lerp(1, 0.62, step - 1)
            return Slot(y: deckHeight + Self.peek * step - plateHeight * scale, scale: scale, angle: tilt,
                        pivot: CGPoint(x: width / 2, y: plateHeight / 2), content: Double(face),
                        plate: Double(min(1, level * 1.8) * fade),
                        shadow: Double(level <= 1 ? 1 - 0.4 * level : max(0, 0.6 * (2 - level))),
                        plateHeight: plateHeight, z: Double(100 - level * 10), touchable: level < 0.5)
        }
    }

    // MARK: Motion

    /// Faces come and go quickly as the deck opens or closes, while the cards travel on the
    /// spring: coming up as they leave the deck, so none arrives blank at the top of the column;
    /// going as they gather, so the ones beneath come home as the blank cards they are at rest.
    private var faces: Animation {
        if reduceMotion { return Theme.content }
        return open ? .easeOut(duration: 0.16) : .easeOut(duration: 0.12)
    }

    private func toggle() {
        finishTurn()
        holdStill()
        if open, let thread = context.threadID {
            // What the deck gives back as it folds, for the thread to take up.
            let deck = layout
            let folded = Layout(order: deck.order, top: deck.top, heights: deck.heights, width: deck.width,
                                drag: 0, open: false)
            model.conversation(for: thread).shiftUp(by: max(0, deck.height - folded.height))
        }
        withAnimation(reduceMotion ? Theme.content : open ? Theme.panelCollapse : Theme.panelExpand) {
            if open { memory.open.remove(key) } else { memory.open.insert(key) }
            drag = 0
        }
    }

    /// The thread keeps still above the deck while it grows or shrinks, rather than keeping to
    /// the bottom.
    private func holdStill() {
        guard let thread = context.threadID else { return }
        model.conversation(for: thread).holdStill()
    }

    /// A new swipe lands any card still in the air at once, so it's never swallowed. (The deck
    /// turned only once the last flick's spring was done, about half a second, and took no swipe
    /// until then.)
    private func panBegan() {
        finishTurn()
        holdStill()
    }

    private func finishTurn() {
        guard let turning else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { turn(to: turning) }
    }

    /// Far enough, or flicked: the next card (left) or the one before (right); else it all goes
    /// back. Judged by where the throw would carry it: a fast flick can let go before it has
    /// travelled at all, and was dropped.
    private func settle(_ translation: CGFloat, _ velocity: CGFloat) {
        let far = width * 0.3
        let thrown = translation + velocity * 0.12
        if translation < -far || thrown < -width * 0.5 {
            flip(1, from: translation, velocity: velocity)
        } else if translation > far || thrown > width * 0.5 {
            flip(-1, from: translation, velocity: velocity)
        } else {
            withAnimation(carried(velocity, over: -translation, leaving: false)) { drag = 0 }
        }
    }

    /// The drag carries the top card off, or the one before all the way in, at the finger's speed;
    /// the deck turns once it's there, when nothing on screen moves. (Turned at the flick, the card
    /// changed its place mid-flight and blinked out for three frames.)
    private func flip(_ step: Int, from translation: CGFloat, velocity: CGFloat) {
        let deck = layout
        let target = (deck.top + step + count) % count
        let end = step > 0 ? -(width + 40) : width + 28
        turning = target
        turns += 1
        let flick = turns
        withAnimation(carried(velocity, over: end - translation, leaving: true), completionCriteria: .logicallyComplete) {
            drag = end
        } completion: {
            // Only this flick's landing: a newer swipe may have landed it already.
            guard turns == flick, turning == target else { return }
            if step > 0, count <= 3 {
                // To the back, slid under the deck where it shows.
                withAnimation(reduceMotion ? Theme.content : Theme.spring) { turn(to: target) }
            } else {
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet) { turn(to: target) }
            }
        }
    }

    /// A house spring that starts at the finger's speed, so a flicked card never stalls as it's let
    /// go: Theme.panelCollapse's for a card leaving or arriving, Theme.spring's for one going back.
    /// `distance` is how far it has to go.
    private func carried(_ velocity: CGFloat, over distance: CGFloat, leaving: Bool) -> Animation {
        if reduceMotion { return Theme.content }
        let spring = leaving ? Spring(response: 0.3, dampingRatio: 0.94) : Spring(response: 0.36, dampingRatio: 0.88)
        let speed = abs(distance) > 1 ? Double(velocity / distance) : 0
        return .interpolatingSpring(spring, initialVelocity: min(max(speed, 0), 40))
    }

    /// The deck's top, by its place in the order, kept by the card's index in the reply.
    private func turn(to place: Int) {
        let index = items[layout.order[place]].index
        deckTop = index
        memory.top[key] = index
        drag = 0
        turning = nil
    }

    // MARK: Pinch

    private func pinchBegan(_ focus: CGFloat) {
        pinchClock.focus = focus
        finishTurn()
        pinchedOpen = open
        // Numbered by the thread, so no two pinches in it share one.
        pinches = context.threadID.map { model.conversation(for: $0).nextPinch() } ?? pinches + 1
        pinchClock.progress = open ? 1 : 0
        holdStill()
        pinchClock.held = .now
    }

    /// Spread from folded: fully open at twice the span. Pinched from open: folded at 0.4 of it.
    /// Past either end it gives a little, with resistance, and settles back on letting go.
    private func pinchProgress(_ scale: CGFloat) -> CGFloat {
        let raw = pinchedOpen ? 1 - (1 - scale) / 0.6 : (scale - 1) / 1.0
        let give: CGFloat = 0.1
        if raw > 1 { return 1 + give * (1 - 1 / ((raw - 1) * 3 + 1)) }
        if raw < 0 { return -give * (1 - 1 / (-raw * 3 + 1)) }
        return raw
    }

    /// The short spring a card follows the fingers on: tens of milliseconds longer for each card
    /// further back.
    private func follow(depth: Int) -> Animation {
        .spring(response: 0.11 + 0.022 * Double(depth), dampingFraction: 0.9)
    }

    private func pinchChanged(_ scale: CGFloat) {
        let progress = pinchProgress(scale)
        pinchClock.progress = progress
        // Still held while the fingers are down: the hold lapses after a moment.
        if Date.now.timeIntervalSince(pinchClock.held) > 0.6 {
            holdStill()
            pinchClock.held = .now
        }
        // With Reduce Motion the deck doesn't follow; letting go past halfway fades between the two.
        guard !reduceMotion else { return }
        pinchSteps &+= 1
        reveal = progress
        // Folding the column: the thread moves with it so the deck gathers under your fingers,
        // wherever on the column they came down.
        if pinchedOpen, let thread = context.threadID {
            model.conversation(for: thread).shiftUp(by: (pinchClock.focus - layout.foldedHeight / 2) * (1 - progress),
                                                    pinch: pinches, animated: false)
        }
    }

    /// Past halfway, or thrown that way, it finishes on the house spring at the fingers' speed;
    /// short of that, it goes back.
    private func pinchEnded(_ scale: CGFloat, _ velocity: CGFloat) {
        let progress = pinchProgress(scale)
        let speed = velocity / (pinchedOpen ? 0.6 : 1.0)
        let opens = progress + speed * 0.15 >= 0.5
        holdStill()
        if reduceMotion {
            reveal = nil
            if opens != open { toggle() }
            return
        }
        if pinchedOpen, let thread = context.threadID {
            model.conversation(for: thread).shiftUp(by: opens ? 0 : pinchClock.focus - layout.foldedHeight / 2,
                                                    pinch: pinches, animated: true)
        }
        // The fingers' own speed, in the deck's progress, carried into a heavy settle: a touch
        // more damping than the house spring.
        let target: CGFloat = opens ? 1 : 0
        let rate = abs(target - progress) > 0.01 ? Double(speed / (target - progress)) : 0
        let spring = opens ? Spring(response: 0.44, dampingRatio: 0.96) : Spring(response: 0.36, dampingRatio: 0.96)
        withAnimation(.interpolatingSpring(spring, initialVelocity: min(max(rate, 0), 40)),
                      completionCriteria: .logicallyComplete) {
            if opens { memory.open.insert(key) } else { memory.open.remove(key) }
            reveal = nil
        } completion: {
            landings += 1
        }
    }

    /// A minute turning can move a card whose time has just passed; never mid-swipe.
    private func keepTime() async {
        guard stacked else { return }
        while !Task.isCancelled {
            let next = Double(minute + 1) * 60 - Date.now.timeIntervalSinceReferenceDate
            try? await Task.sleep(for: .seconds(max(1, next + 0.5)))
            guard !Task.isCancelled else { return }
            let now = DeckOrders.minute()
            guard now != minute, drag == 0, turning == nil else { continue }
            withAnimation(reduceMotion ? Theme.content : Theme.spring) { minute = now }
        }
    }

    // MARK: Footer

    /// The count in the card's own footer grammar, and the deck's place or Collapse in the one
    /// spot. Both are always there, one faded out: Collapse, taken out as the deck folded, stayed
    /// behind where it was for its fade while the count went down with the cards.
    private func footer(top: Int, shown: Double) -> some View {
        HStack(spacing: 8) {
            Text("\(count) to-dos")
                .font(.caption)
                .foregroundStyle(Theme.quiet)
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                StackDots(count: count, current: top)
                    .opacity(1 - shown)
                    .accessibilityHidden(open)
                Button(action: toggle) {
                    Text("Collapse")
                        .font(.system(.caption, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(minWidth: 44, minHeight: 36, alignment: .trailing)
                        .fingerTap(height: 36)
                }
                .buttonStyle(PressStyle())
                .opacity(shown)
                .allowsHitTesting(open)
                .accessibilityHidden(!open)
            }
        }
        .padding(.horizontal, Theme.Card.padding)
        .frame(minHeight: 36)
        .padding(.top, 4)
    }
}

/// Where the deck stands: a pixel dot for each card, the top one in ink.
struct StackDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index == current ? Theme.ink : Theme.quiet.opacity(0.32))
                    .frame(width: 4, height: 4)
            }
        }
        .animation(reduceMotion ? nil : Theme.spring, value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(current + 1) of \(count)")
    }
}

/// A card's place in the deck: moved, scaled from its top center and turned about a pivot, each
/// animated on its own, so a card swings on a curve rather than sliding through a matrix.
private struct Pose: GeometryEffect {
    var x: CGFloat
    var y: CGFloat
    var scale: CGFloat
    var angle: CGFloat
    var pivot: CGPoint

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(x, y), AnimatablePair(scale, angle)) }
        set {
            x = newValue.first.first
            y = newValue.first.second
            scale = newValue.second.first
            angle = newValue.second.second
        }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let half = size.width / 2
        var transform = CGAffineTransform(translationX: -half, y: 0)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: half, y: 0))
        if angle != 0 {
            transform = transform
                .concatenating(CGAffineTransform(translationX: -pivot.x, y: -pivot.y))
                .concatenating(CGAffineTransform(rotationAngle: angle * .pi / 180))
                .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
        }
        return ProjectionTransform(transform.concatenating(CGAffineTransform(translationX: x, y: y)))
    }
}

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

/// The deck's sideways drag, so a drag up or down still scrolls the thread: it begins only for a
/// mostly sideways move that started clear of the left edge, where the threads panel's swipe is.
struct StackPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    let began: () -> Void
    let ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void
    let changed: (_ translation: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = context.converter.localTranslation?.x ?? 0
        switch recognizer.state {
        case .began:
            began()
            changed(translation)
        case .changed:
            changed(translation)
        case .ended:
            ended(translation, context.converter.localVelocity?.x ?? 0)
        case .cancelled, .failed:
            ended(0, 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touch.location(in: nil).x >= ReplyPan.edge
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }
    }
}

/// Two fingers on the deck: a pinch that holds the thread still while it runs, so the
/// fingers move the cards rather than the thread.
struct StackPinch: UIGestureRecognizerRepresentable {
    var enabled: Bool
    /// Where the fingers came down, from the top of the view.
    let began: (_ focus: CGFloat) -> Void
    let changed: (_ scale: CGFloat) -> Void
    let ended: (_ scale: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let pinch = UIPinchGestureRecognizer()
        pinch.delegate = context.coordinator
        pinch.isEnabled = enabled
        return pinch
    }

    func updateUIGestureRecognizer(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            context.coordinator.holdThread(true)
            began(context.converter.localLocation.y)
            changed(recognizer.scale)
        case .changed:
            changed(recognizer.scale)
        case .ended:
            context.coordinator.holdThread(false)
            ended(recognizer.scale, recognizer.velocity)
        case .cancelled, .failed:
            context.coordinator.holdThread(false)
            ended(1, 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// The thread's scroll view, found as UIKit pairs it with this pinch.
        weak var thread: UIScrollView?

        func holdThread(_ holding: Bool) {
            thread?.isScrollEnabled = !holding
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            if let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer { thread = scroll }
            return false
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            if let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer { thread = scroll }
            return false
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer { thread = scroll }
            return false
        }
    }
}
