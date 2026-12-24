import Foundation
import simd

/// The turn as an animal sees it, in seconds.
struct IslandLife: Equatable, Sendable {
    /// Since the island opened.
    var open: Float = 1000
    /// Since the agent's latest step; 1000 with none.
    var step: Float = 1000
    /// Since the answer landed; -1 while the agent works.
    var landed: Float = -1
    /// The steps so far.
    var steps: Float = 0

    /// The turn as it stood `d` seconds before: every age less by `d`, and a step that had not
    /// shown yet taken back out.
    func before(_ d: Float) -> IslandLife {
        guard d > 0 else { return self }
        var then = self
        if open < 1000 { then.open = max(open - d, 0) }
        if landed >= 0 { then.landed = landed - d < 0 ? -1 : landed - d }
        if step < 1000 {
            then.step = step - d
            if then.step < 0 {
                then.step = 1000
                then.steps = max(steps - 1, 0)
            }
        }
        return then
    }
}

/// An animal's small simulation. A shader keeps nothing from one frame to the next, so whatever
/// moves lives here, and the shader draws the `field` it hands over. No SwiftUI, so one also builds
/// in a command line harness on the Mac.
protocol IslandSimulation: AnyObject, SendableMetatype {
    /// Steps a second.
    static var rate: Double { get }
    /// At the start of a turn, for a frame this size in points.
    init(size: SIMD2<Float>)
    /// One step of `dt` seconds. `life` is the turn as it stood at this step's own moment, so a new
    /// step of the turn shows on the step it came in.
    func step(dt: Float, life: IslandLife)
    /// What the shader reads. Each animal lays out its own.
    var field: [Float] { get }
    /// The field for Reduce Motion: one still picture.
    static func settled(size: SIMD2<Float>) -> [Float]
}

/// What the welcome asks of its animal.
struct WelcomeCues: Equatable, Sendable {
    /// Off its perch and on its way; back to the perch when it goes false.
    var flying = false
    /// Words are coming: it sings them.
    var singing = false
    /// Something is wrong: it looks at you.
    var watching = false
    /// The scene is on its way into the island.
    var riding = false
}

/// The welcome's still pictures, with Reduce Motion.
enum WelcomeStill: Hashable, Sendable {
    case resting, looking, singing
}

/// An animal the welcome can be about (WelcomeSim): the island's, and what the welcome needs on top.
/// Its shader reads `welcome` too, for a scene with no island over it.
protocol WelcomeSimulation: IslandSimulation {
    /// One art pixel, points.
    static var art: Float { get }
    /// At rest on its perch from the start, with `cues` set.
    init(perchedIn size: SIMD2<Float>)
    /// Nil in the island, where the turn alone drives it.
    var cues: WelcomeCues? { get set }
    /// Off its perch, so it needs a moment to land before the words start.
    var isUp: Bool { get }
    /// The frame in art pixels, and the column its perch is at, which the welcome lays over the
    /// island's own. The perch is 9 rows up from the bottom.
    var cells: (columns: Int, rows: Int, perch: Int) { get }
    static func cells(for size: SIMD2<Float>) -> (columns: Int, rows: Int, perch: Int)
    /// The field for one still picture on its perch.
    static func perched(_ still: WelcomeStill, size: SIMD2<Float>) -> [Float]
}

/// What the message bar asks of its animal while you talk (Talk/TalkBar.swift).
struct TalkCues: Equatable, Sendable {
    /// How loud you are right now, 0 to 1.
    var voice: Float = 0
    /// The talking is over: it goes off ahead, out of the bar.
    var leaving = false
}

/// An animal the message bar can turn into while you talk: the island's, on its way through its
/// world, with your voice as something of that world it leaves behind it. Its frame is as tall as
/// the island's and as wide as the bar, and holds more numbers than a SwiftUI shader takes.
protocol TalkSimulation: IslandSimulation {
    /// Coming in from the left, with `talk` set.
    init(talkingIn size: SIMD2<Float>)
    /// Nil in the island, where the turn alone drives it.
    var talk: TalkCues? { get set }
    /// How many rows the bar holds its frame up. An animal whose ground is at the frame's foot asks
    /// for a few, so the bar's edge never cuts it.
    static var lift: Int { get }
    /// The still picture for Reduce Motion, with your voice at `voice`.
    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float]
}

/// The message bar's simulation, whichever animal it is.
protocol TalkRunning: AnyObject {
    var field: [Float] { get }
    /// `open`: seconds since the bar opened.
    func advance(to time: Double, open: Float, talk: TalkCues)
}

final class TalkSimRunner<Simulation: TalkSimulation>: TalkRunning {
    private let runner: IslandSimRunner<Simulation>
    init(size: SIMD2<Float>) { runner = IslandSimRunner(size: size, make: Simulation.init(talkingIn:)) }
    var field: [Float] { runner.field }

    func advance(to time: Double, open: Float, talk: TalkCues) {
        runner.sim.talk = talk
        // The runner takes this for a turn that never has a step or an answer.
        runner.advance(to: time, life: IslandLife(open: min(open, 1000)))
    }
}

extension TalkSimulation {
    static var lift: Int { 0 }
    static func talkRunner(size: SIMD2<Float>) -> any TalkRunning { TalkSimRunner<Self>(size: size) }
}

/// A turn's simulation, whichever animal it is.
protocol IslandRunning: AnyObject {
    var field: [Float] { get }
    func advance(to time: Double, life: IslandLife)
    func resize(to new: SIMD2<Float>)
}

/// Steps one animal's simulation from the screen's clock, at a fixed step whatever the frame rate,
/// so it all moves the same at 60 and 120 Hz. It starts again for a new turn (the turn's opening
/// moment goes back to near 0) and, after a long gap (the app was away), jumps rather than running
/// every step it missed.
final class IslandSimRunner<Simulation: IslandSimulation>: IslandRunning {
    /// The frame the simulation was made for, points.
    private(set) var size: SIMD2<Float>
    /// A new size asked for mid-turn, taken at the next turn (see resize).
    private var wanted: SIMD2<Float>
    private(set) var sim: Simulation
    private let make: (SIMD2<Float>) -> Simulation
    /// The clock last advanced to; nil until the first advance.
    private var last: Double?
    /// Time owed to the simulation, less than one step.
    private var owed: Double = 0
    /// The turn's opening moment last seen, to see a new turn begin.
    private var opened: Float = 1000

    /// The most time it runs to catch up in one advance; anything more is skipped.
    private static var catchUp: Double { 0.25 }

    /// `make`: what each turn starts from.
    init(size: SIMD2<Float>, sim: Simulation? = nil,
         make: @escaping (SIMD2<Float>) -> Simulation = { Simulation(size: $0) }) {
        self.size = size
        wanted = size
        self.make = make
        self.sim = sim ?? make(size)
    }

    var field: [Float] { sim.field }

    /// Runs the simulation on to `time`, seconds on any steady clock.
    func advance(to time: Double, life: IslandLife) {
        // A new turn: its opening moment went back to near 0.
        if life.open + 0.5 < opened { restart() }
        opened = life.open
        guard let last else {
            self.last = time
            return
        }
        self.last = time
        let dt = 1 / Simulation.rate
        owed += min(max(time - last, 0), Self.catchUp)
        var steps = Int(owed / dt)
        owed -= Double(steps) * dt
        while steps > 0 {
            steps -= 1
            // This step's moment, behind the frame's by the steps still to run and what is owed.
            sim.step(dt: Float(dt), life: life.before(Float(Double(steps) * dt + owed)))
        }
    }

    /// The frame changed size. A few points, as when the header's title moves a line while the
    /// agent works, waits for the next turn so the flight isn't cut short; anything bigger (a
    /// quarter or more either way) starts it again now.
    func resize(to new: SIMD2<Float>) {
        guard new != size else { wanted = new; return }
        wanted = new
        let ratio = new / simd_max(size, SIMD2(1, 1))
        if last == nil || ratio.min() < 0.75 || ratio.max() > 1.25 { restart() }
    }

    /// The simulation from its start again, on the same clock, at the latest size.
    private func restart() {
        size = wanted
        sim = make(size)
        owed = 0
    }
}

extension IslandSimRunner where Simulation: WelcomeSimulation {
    /// The welcome's: the animal begins on its perch and follows `cues`.
    convenience init(perchedIn size: SIMD2<Float>) {
        self.init(size: size, sim: Simulation(perchedIn: size))
    }
}

extension IslandSimulation {
    static func runner(size: SIMD2<Float>) -> any IslandRunning { IslandSimRunner<Self>(size: size) }
}
