import SwiftUI

/// The thinking island's scene, drawn in the island's open frame and kept inside the island's
/// shape by ThinkingIsland: the person's animal (IslandAnimal), pixel art in the light of the hour's
/// sky (WorldSky). Its top is the island's own black, which eases into the scene below, so the real
/// island melts into it. With Reduce Motion the animal is still.
struct IslandScene: View {
    let open: CGRect
    /// The real island, in the same screen points as `open`.
    let island: CGRect
    /// The island is open. Closed, nothing here runs.
    var running = true
    /// The turn's moments, which the animal follows.
    var moments = IslandMoments()
    /// The welcome's wren, handed over to sit here until the island folds.
    var arrival: IslandArrival?

    /// The most it's drawn, frames a second, as the talk scene is (TalkStage). A 120 Hz screen drew it
    /// twice as often, for as long as the agent worked, and its art moves by whole pixels.
    private static let rate = 60.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The turn's own simulation, kept across frames.
    @State private var turn = Turn()
    /// The person's pick (IslandAnimal.key).
    @AppStorage(IslandAnimal.key) private var picked = IslandAnimal.own.id

    private final class Turn {
        var animal: String?
        var runner: (any IslandRunning)?
    }

    /// The welcome keeps its own, whatever was picked.
    private var animal: IslandAnimal { arrival == nil ? .named(picked) : .welcome }

    var body: some View {
        Group {
            // Still, it redraws once a minute, for the sky.
            if reduceMotion {
                TimelineView(.everyMinute) { frame(at: $0.date) }
            } else {
                TimelineView(.animation(minimumInterval: 1 / Self.rate, paused: !running)) { frame(at: $0.date) }
            }
        }
        .frame(width: open.width, height: open.height)
        .offset(x: open.minX, y: open.minY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func frame(at date: Date) -> some View {
        let sky = WorldSky.at(date)
        let solid = max(island.maxY - open.minY + IslandAnimal.hold, 0)
        let (field, origin) = drawn(at: date)
        return Rectangle()
            .fill(.black)
            .colorEffect(animal.drawing(field: field, sky: sky, solid: solid, origin: origin))
    }

    /// The simulation run on to `date`, and where its frame goes.
    private func drawn(at date: Date) -> ([Float], CGPoint) {
        let size = SIMD2(Float(open.width), Float(open.height))
        let clock = date.timeIntervalSinceReferenceDate
        if reduceMotion { return (animal.simulation.settled(size: size), .zero) }
        if let arrival {
            arrival.runner.advance(to: clock, life: IslandLife())
            return (arrival.runner.field, arrival.offset(in: open))
        }
        let animal = animal
        if turn.animal != animal.id {
            turn.animal = animal.id
            turn.runner = nil
        }
        let runner = turn.runner ?? animal.simulation.runner(size: size)
        turn.runner = runner
        guard running else { return (runner.field, .zero) }
        runner.resize(to: size)
        runner.advance(to: clock, life: moments.life(at: date))
        return (runner.field, .zero)
    }
}

/// The welcome's scene on its way into the island: the same bird, handed over mid breath, so the
/// welcome's last frame and the island's first are one picture.
@MainActor
@Observable
final class IslandArrival {
    @ObservationIgnored let runner: IslandSimRunner<WelcomeSim>
    /// The island's open frame on the screen, which the island reports once it's laid out.
    var open: CGRect?
    /// The stored message that holds the agent's first words, and where the thread has set them on
    /// the screen, so the welcome's own can come to rest exactly there.
    var replyID: String?
    var words: CGRect?
    /// The scene has come down to the island's size: from here the island shows it.
    private(set) var landed = false
    /// The island has folded over it.
    @ObservationIgnored var folded: () -> Void = {}

    init(runner: IslandSimRunner<WelcomeSim>) { self.runner = runner }

    func land() { landed = true }

    /// The thread under the welcome is laid out: the island, where there is one, and the words.
    var isReady: Bool { (open != nil || !hasIsland) && (words != nil || replyID == nil) }
    /// This phone has an island to come up into.
    @ObservationIgnored var hasIsland = true

    /// Where the welcome's frame goes inside the island's, so its twig is where the island's own
    /// would be: the welcome's is wider on a wide phone. Whole art pixels.
    func offset(in open: CGRect) -> CGPoint {
        let own = WelcomeSim.cells(for: SIMD2(Float(open.width), Float(open.height)))
        let here = runner.sim.cells
        return CGPoint(x: CGFloat(own.perch - here.perch) * IslandAnimal.art, y: CGFloat(own.rows - here.rows) * IslandAnimal.art)
    }
}

/// The turn's moments as the animal sees them: when the island opened, the agent's steps, and when
/// the answer landed. It comes in on the first, answers each step and settles on the last.
struct IslandMoments: Equatable, Sendable {
    var opened: Date?
    /// When each step shows. One that comes before the animal is done with the last waits instead.
    var stepTimes: [Date] = []
    var landed: Date?

    /// The least time between two steps.
    static let stepGap: TimeInterval = 1.8

    /// A new step of the turn. One that comes too soon shows once the last has had its gap;
    /// while one is already waiting, more join it, so a burst of quick steps reads as one.
    mutating func addStep(at now: Date) {
        if let last = stepTimes.last {
            if last > now { return }
            stepTimes.append(max(now, last.addingTimeInterval(Self.stepGap)))
        } else {
            stepTimes.append(now)
        }
    }

    /// The turn at `now`, for the simulation.
    func life(at now: Date) -> IslandLife {
        func since(_ date: Date?, otherwise: Float) -> Float {
            date.map { Float(min(max(now.timeIntervalSince($0), 0), 1000)) } ?? otherwise
        }
        let shown = stepTimes.filter { $0 <= now }
        return IslandLife(open: since(opened, otherwise: 1000), step: since(shown.last, otherwise: 1000),
                          landed: since(landed, otherwise: -1), steps: Float(shown.count))
    }
}
