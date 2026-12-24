import SwiftUI

/// The message bar's rows, one under the other, and the room under the words that opens while you
/// talk. A take starting or ending changes several rows at once: the room, the words' lines, the row
/// of buttons. The bar goes from the height it had to the height it will have in one move, and
/// the room gives and takes what's between.
///
/// Its own height is what moves, so the glass, the scene in it and the thread above all go together.
struct TalkRows: Layout {
    /// 1 while you talk. The animation runs this, and everything is worked out from it.
    private var across: Double
    private let goal: Double

    init(talking: Bool) {
        goal = talking ? 1 : 0
        across = goal
    }

    nonisolated var animatableData: Double {
        get { across }
        set { across = newValue }
    }

    /// What it remembers between one layout and the next.
    struct Move {
        fileprivate(set) var goal: Double
        /// The height it had when this began, and how far across it was. Nil at rest.
        fileprivate(set) var from: (height: Double, across: Double)?
        /// The height it was last given.
        fileprivate(set) var height = 0.0

        init(goal: Double) { self.goal = goal }

        /// `rest`: the height it will have, as things are now.
        mutating func height(across: Double, goal: Double, rest: Double) -> Double {
            if goal != self.goal {
                self.goal = goal
                from = height > 0 ? (height, across) : nil
            }
            guard let from, across != goal, from.across != goal else {
                self.from = nil
                return rest
            }
            return from.height + (rest - from.height) * (across - from.across) / (goal - from.across)
        }

        mutating func placed(at height: Double) { self.height = height }
    }

    func makeCache(subviews: Subviews) -> Move { Move(goal: goal) }
    /// Kept: a new row is no new bar.
    func updateCache(_ move: inout Move, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache move: inout Move) -> CGSize {
        let row = ProposedViewSize(width: proposal.width, height: nil)
        var wide: CGFloat = 0, rest: CGFloat = 0
        for view in subviews {
            if let room = view[TalkRoom.self] {
                rest += room
            } else {
                let size = view.sizeThatFits(row)
                wide = max(wide, size.width)
                rest += size.height
            }
        }
        return CGSize(width: max(proposal.replacingUnspecifiedDimensions().width, proposal.width == nil ? wide : 0),
                      height: move.height(across: across, goal: goal, rest: rest))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache move: inout Move) {
        move.placed(at: bounds.height)
        let row = ProposedViewSize(width: bounds.width, height: nil)
        let heights = subviews.map { $0[TalkRoom.self] == nil ? $0.sizeThatFits(row).height : 0 }
        let room = max(bounds.height - heights.reduce(0, +), 0)
        var y = bounds.minY
        for (view, height) in zip(subviews, heights) {
            let isRoom = view[TalkRoom.self] != nil
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: isRoom ? room : height))
            y += isRoom ? room : height
        }
    }
}

/// How tall the room under the words is meant to be. The row that has this takes what the others leave.
struct TalkRoom: LayoutValueKey {
    static let defaultValue: CGFloat? = nil
    /// How far above the bar's foot the voice starts to show through words, and has them covered.
    static let voice: ClosedRange<CGFloat> = 14...44
}

/// The bar's edge between night and day as the animal brings the night and takes it away: where the
/// scene's own is (TalkCrossing), for what's on the scene. What belongs to the take is cut away as it passes, and
/// what comes after shows behind it, so the two are never on top of each other.
struct NightEdge: Shape {
    enum Side { case night, day }
    let side: Side
    /// The whole bar's width, and where in it this starts.
    let bar: CGFloat
    var inset: CGFloat = 0
    /// How much of the way the night has gone.
    var gone: Double

    nonisolated var animatableData: Double {
        get { gone }
        set { gone = newValue }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        // Whole at both ends, whatever hangs over the bar's sides.
        let far: CGFloat = 4000
        let edge = gone <= 0 ? -far : gone >= 1 ? far : TalkCrossing.edge(gone: gone, across: bar) - inset
        return Path(side == .night ? CGRect(x: edge, y: -far, width: 2 * far, height: 2 * far)
                                   : CGRect(x: -far, y: -far, width: edge + far, height: 2 * far))
    }
}

private struct NightCut: ViewModifier {
    let edge: NightEdge
    func body(content: Content) -> some View { content.clipShape(edge) }
}

extension View {
    /// Words from a take fade as the bar closes and its foot comes up to them, where the voice is.
    /// While you talk the room holds them well clear of it.
    func clearOfTheFoot() -> some View {
        visualEffect { words, place in
            let own = place.size.height, foot = place.bounds(of: TalkBar.bar)?.maxY ?? .infinity
            return words.opacity(min(max((foot - own - TalkRoom.voice.lowerBound)
                                         / (TalkRoom.voice.upperBound - TalkRoom.voice.lowerBound), 0), 1))
        }
    }
}

extension AnyTransition {
    /// What's on the scene while you talk: it goes with the night.
    static func goesWithNight(bar: CGFloat, inset: CGFloat = 0, comes: AnyTransition = .opacity) -> AnyTransition {
        .asymmetric(insertion: comes, removal: .modifier(
            active: NightCut(edge: NightEdge(side: .night, bar: bar, inset: inset, gone: 1)),
            identity: NightCut(edge: NightEdge(side: .night, bar: bar, inset: inset, gone: 0)))
            .animation(TalkCrossing.leaves))
    }

    /// What's on the scene from the start: it's there as the night comes over it.
    static func comesWithNight(bar: CGFloat) -> AnyTransition {
        .modifier(active: NightCut(edge: NightEdge(side: .day, bar: bar, gone: 0)),
                  identity: NightCut(edge: NightEdge(side: .day, bar: bar, gone: 1)))
            .animation(TalkCrossing.comes)
    }

    /// What the bar has once the take is over: it's there as the night goes by.
    static func comesWithDay(bar: CGFloat, inset: CGFloat = 0) -> AnyTransition {
        .asymmetric(insertion: .modifier(
            active: NightCut(edge: NightEdge(side: .day, bar: bar, inset: inset, gone: 0)),
            identity: NightCut(edge: NightEdge(side: .day, bar: bar, inset: inset, gone: 1)))
            .animation(TalkCrossing.leaves), removal: .opacity)
    }
}
