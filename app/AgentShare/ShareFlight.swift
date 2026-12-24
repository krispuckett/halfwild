import SwiftUI

/// The send as a flight into the Dynamic Island: on Send the shared card rises into the
/// Dynamic Island. A share extension can't draw in the real island, but its window covers the
/// whole screen (in the simulator, a view added to that window showed beside the island, over
/// Safari's dimmed page), so the island is drawn there in the app's grown shape
/// (ThinkingIsland's Grown), down past the top of the sheet, with the world in it: the still the
/// app renders for the thinking island's Live Activity (WorldStill), or a plain sky for the hour
/// when there is none. The card lifts off the sheet and arcs up, growing smaller,
/// into the island; once the server has it the island folds and the sheet goes. The server's
/// Live Activity carries the turn on in the real island (PushStartedActivities).
@MainActor @Observable
final class ShareFlight {
    /// The real island, in the window's space (IslandGeometry). Nil on a phone without one, and
    /// then a send has no flight.
    var island: CGRect?
    /// The top of the safe area: the island grows to where the app's header title sits
    /// under it.
    var safeTop: CGFloat = 62
    /// When Send was pressed; nil while composing.
    private(set) var launched: Date?
    /// Where the card was then, in the window's space, and the card itself.
    private(set) var from: CGRect = .zero
    private(set) var card: AnyView?
    /// When the island folds.
    private(set) var folds: Date?

    var flying: Bool { launched != nil }

    /// Send was pressed: the card at `frame` lifts off and the island grows. `frame` is in
    /// the share view's `.global` space, which is the window's even inside the extension's
    /// sheet (converting again put the island 62 pt low).
    func launch(card: AnyView, frame: CGRect) {
        from = frame
        self.card = card
        folds = nil
        launched = .now
    }

    /// The server took the card or didn't. Taken, the island folds a beat after the card has
    /// gone in, and `then` runs as it finishes folding, so the sheet drops with it (after the
    /// whole fold, the empty sheet sat a beat). Not taken, the island folds, the flight ends,
    /// and `then` runs.
    func finish(sent: Bool, then: @escaping @MainActor () -> Void) {
        guard let launched else { then(); return }
        let fold = max(.now, launched.addingTimeInterval(Script.land + (sent ? Script.hold : 0.1)))
        folds = fold
        let end = fold.addingTimeInterval(sent ? Script.release : Script.foldTime)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
            // Sent, it stays over: the sheet is already down.
            if !sent { self.reset() }
            then()
        }
    }

    /// Back to composing, after a card the server didn't take.
    func reset() {
        launched = nil
        folds = nil
        card = nil
    }

    /// When things happen, in seconds from Send.
    enum Script {
        /// The island grows to meet the card: the app's own grow (ThinkingIsland).
        static let grow = Spring(response: 0.5, dampingRatio: 0.74)
        static let growDelay = 0.04
        /// The card's flight, into the island exactly at `land`.
        static let flight = Spring(response: 1.0, dampingRatio: 0.9)
        static let land = 0.82
        /// The island holds the world this long after the card has gone in, before it folds.
        static let hold = 0.72
        /// The fold: the app's (ThinkingIsland), settled by `foldTime`.
        static let fold = Spring(response: 0.42, dampingRatio: 0.9)
        static let foldTime = 0.45
        /// Into the fold when the sheet is let go.
        static let release = 0.25
    }
}

/// Everything the flight draws, over the whole window: the island growing with the world in
/// it, and the card in the air. Touches pass through.
struct ShareFlightView: View {
    let flight: ShareFlight

    var body: some View {
        if let launched = flight.launched, let island = flight.island {
            TimelineView(.animation) { context in
                // Folded away, nothing is left drawn over the real island.
                if flight.folds.map({ context.date.timeIntervalSince($0) < Script.foldTime }) ?? true {
                    scene(t: context.date.timeIntervalSince(launched), at: context.date, island: island)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private typealias Script = ShareFlight.Script

    /// The app's grown island (ThinkingIsland: 204 wide, to 18 pt past the title's center
    /// line), riding under the real island, in the window's space.
    private func open(_ island: CGRect) -> CGRect {
        CGRect(x: island.midX - 102, y: island.minY, width: 204,
                      height: flight.safeTop + 26 + 18 - island.minY)
    }

    private func scene(t: Double, at date: Date, island: CGRect) -> some View {
        let open = open(island)
        let grow = growth(t: t, at: date)
        let shape = GrownIsland(island: island, open: open, radius: 30, grow: grow)
        return ZStack(alignment: .topLeading) {
            shape.fill(.black)
            WorldStillImage()
                .frame(width: open.width, height: open.height)
                .clipped()
                .offset(x: open.minX, y: open.minY)
                // The world comes up as the island reaches its size, and folding, the inside goes
                // first, as the app's island does.
                .opacity(min(1, max(0, (grow - 0.6) / 0.25)))
                .mask { shape.fill(.black) }
            if t < Script.land, let card = flight.card {
                // Into the middle of the island under the real one.
                let target = CGPoint(x: open.midX, y: (island.maxY + open.maxY) / 2)
                rising(card, t: t, to: target)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 0 the island at rest, 1 grown; folding back to 0 once `folds`.
    private func growth(t: Double, at date: Date) -> CGFloat {
        let open = CGFloat(Script.grow.value(target: 1.0, time: max(0, t - Script.growDelay)))
        guard let folds = flight.folds, date > folds else { return open }
        return open * CGFloat(1 - Script.fold.value(target: 1.0, time: date.timeIntervalSince(folds)))
    }

    // MARK: The card

    /// The shared card off the sheet, arcing up and right then back into the island, growing
    /// smaller as it goes and gone as it gets there.
    private func rising(_ card: AnyView, t: Double, to target: CGPoint) -> some View {
        let q = min(1, Script.flight.value(target: 1.0, time: t) / Script.flight.value(target: 1.0, time: Script.land))
        let start = CGPoint(x: flight.from.midX, y: flight.from.midY)
        let control = CGPoint(x: start.x + 170, y: start.y - (start.y - target.y) * 0.55)
        let a = 1 - q
        let center = CGPoint(x: a * a * start.x + 2 * a * q * control.x + q * q * target.x,
                             y: a * a * start.y + 2 * a * q * control.y + q * q * target.y)
        let m = Self.smooth((q - 0.3) / 0.6)
        return card
            .frame(width: flight.from.width, height: flight.from.height)
            .scaleEffect(1 - 0.92 * m)
            .opacity(1 - Self.smooth((q - 0.7) / 0.3))
            .position(center)
    }

    private static func smooth(_ x: Double) -> Double {
        let u = min(1, max(0, x))
        return u * u * (3 - 2 * u)
    }
}

/// The island's own black, grown: at 0 exactly the island, at 1 the open shape, its corners
/// easing from the island's round ends to the open shape's. The app's (ThinkingIsland's
/// Grown), as a shape.
private struct GrownIsland: Shape {
    let island: CGRect
    let open: CGRect
    let radius: CGFloat
    var grow: CGFloat

    func path(in bounds: CGRect) -> Path {
        let t = grow
        let rect = CGRect(x: island.minX + (open.minX - island.minX) * t,
                          y: island.minY,
                          width: max(0, island.width + (open.width - island.width) * t),
                          height: max(0, island.height + (open.height - island.height) * t))
        let corner = island.height / 2 + (radius - island.height / 2) * min(max(t, 0), 1)
        return Path(roundedRect: rect, cornerRadius: min(corner, rect.height / 2, rect.width / 2), style: .continuous)
    }
}
