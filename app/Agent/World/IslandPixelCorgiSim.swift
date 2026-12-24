import Foundation
import simd

/// Pixel corgi's simulation: a corgi with somewhere to be, bounding through a dark meadow of dandelions
/// while the agent works. Every clock he brushes lets its seeds go, and they are the light here: they
/// lift behind him in the hour's colors, slow and turning. Each step is one act: he goes through a tall
/// one and is gone in it for a moment, he stops and tilts his head at a seed that hangs there, he
/// pounces on one and it slips away, he gets over a log that is too tall for him, he shakes the seeds
/// out of his coat. The answer brings him skidding to a stop. He hops round, flops flat on his belly
/// with his hind legs out behind him, every clock round him lets go at once, and one seed comes down on
/// his nose. He looks at it. Everything here is in art pixels (four of a 3x screen's), the frame's top
/// left at 0, so what the shader draws stays on one grid.
///
/// He is drawn in two layers, body and head (IslandPixelCorgi.metal, cg_frames), so his ears and eyes
/// have their own time. What he does is a queue of drawings, each with how long it is held and how much
/// ground goes by. The ground moves as a drawing comes in, by as much as its planted paws go back
/// (`advance`), so no paw slides. When no paw is down it goes by evenly. Whole acts are queued at once,
/// so a log or a tall clock can be set down out of sight just as far off as he will have run.
///
/// The field:
///   0      1 once made
///   1, 2   the drawings of the body and the head
///   3, 12  1 when the body, and the head, face back the way he came
///   4, 5   the ground under his middle, art pixels, whole
///   6, 7   the grid's columns and rows
///   8      the art pixel, points
///   9      how lit he is, 0 to 1: up as he comes in
///   10, 11 the middle of his skull
///   16...  the grid, row by row from the top: depth (1 behind him, 2 in front, 3 behind and touching) times 64, and a color
///          (1 to 7 seeds and clocks, 9 to 14 grass, 17 to 21 bark, dimmest first)
final class IslandPixelCorgiSim: TalkSimulation {
    static let rate: Double = 120
    static let art: Float = 4 / 3

    // BEGIN POINTS
    /// The first drawing of each run, and the heads by name (they count from their own start).
    enum Body {
        static let run = 0, stop = 16, go = 28, turn = 34, flop = 40, pounce = 49, bow = 59, rise = 63, log = 67, shake = 84, stand = 98, rest = 100
    }
    enum Head {
        static let aheadUp = 0, aheadPert = 1, aheadEase = 2, aheadLean = 3, aheadBack = 4, aheadLow = 5, aheadFly = 6
        static let aheadFlick = 7, aheadSlapa = 8, aheadSlapb = 9, halfUp = 10, shutUp = 11, shutEase = 12, shutLean = 13
        static let shutSlapa = 14, shutSlapb = 15, pantUp = 16, pantFlick = 17, pantEase = 18, pantbUp = 19, panthalfUp = 20
        static let pantshutUp = 21, downUp = 22, downPert = 23, downEase = 24, t = 25, tshut = 26, tr1 = 27
        static let tr2 = 28, tl1 = 29, tl2 = 30, f = 31
    }
    /// Where the heads start in the shader's list.
    static let heads = 103
    /// Ground that goes by under him as each body comes in: move the world by this and no paw slides.
    static let advance: [Int8] = [
        4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,6,5,5,4,3,2,1,0,0,0,
        0,0,0,0,1,4,4,4,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,4,5,5,
        4,4,3,2,1,0,0,0,0,0,0,0,0,0,0,4,5,6,2,1,0,0,1,1,3,4,
        4,4,4,4,4,4,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    ]
    /// The middle of the skull, two numbers a body, from the ground under his middle (y down; the paws' last row is -1).
    static let neck: [Int8] = [
        15,-19,15,-20,15,-21,16,-21,16,-21,17,-21,17,-21,17,-20,17,-19,16,-18,16,-18,15,-18,15,-18,
        15,-18,14,-19,14,-19,17,-19,16,-19,15,-19,14,-20,14,-20,14,-20,14,-20,15,-19,16,-18,15,-18,
        15,-19,15,-18,14,-18,13,-19,14,-21,15,-21,16,-21,16,-21,14,-17,13,-17,8,-17,-6,-17,-12,-18,
        -14,-17,15,-17,15,-15,16,-13,15,-12,15,-12,14,-13,14,-14,14,-14,14,-14,16,-22,17,-22,17,-22,
        17,-20,17,-17,16,-15,16,-13,16,-12,16,-12,16,-13,16,-13,16,-13,16,-13,16,-13,15,-16,15,-18,
        15,-18,15,-18,16,-22,16,-22,16,-22,16,-21,16,-22,16,-21,16,-22,17,-21,17,-22,17,-22,17,-21,
        18,-20,17,-18,17,-17,16,-18,15,-18,15,-18,15,-18,14,-17,16,-17,14,-18,16,-18,15,-18,15,-18,
        15,-18,15,-18,15,-18,15,-18,15,-18,15,-18,15,-18,15,-18,15,-18,14,-14,14,-14,14,-14,
    ]
    /// What stands on his nose stands here, two numbers a head, from the middle of the skull.
    static let nose: [Int8] = [
        13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,
        13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,13,-1,8,2,
        8,2,9,3,9,5,7,1,7,0,1,2,
    ]
    /// Which paws are on the ground: near fore, far fore, near hind, far hind, bits 0 to 3.
    static let down: [UInt8] = [
        12,12,12,12,0,0,0,0,3,3,3,3,0,0,0,0,3,3,15,15,15,15,15,10,1,5,
        15,15,15,15,12,12,0,0,15,0,0,0,0,15,15,15,3,3,3,7,7,7,7,0,0,0,
        0,0,3,3,15,15,15,15,15,15,15,14,13,15,15,0,0,0,0,0,0,0,0,0,0,0,
        0,0,3,3,3,3,15,15,15,15,15,15,15,15,15,15,15,15,15,15,15,15,7,7,7,
    ]
    /// Out of the long flight to a stand, skidding (0.53 s): body, head, how long, whether the head faces back.
    static let stopRun: [Int16] = [
        16,6,4,0,17,3,4,0,18,0,4,0,19,1,4,0,20,1,5,0,21,1,6,0,22,0,6,0,23,2,6,0,24,3,6,0,25,0,6,0,
        26,1,6,0,27,0,6,0,
    ]
    /// From a stand into the long flight (0.24 s): body, head, how long, whether the head faces back.
    static let goRun: [Int16] = [
        28,2,5,0,29,0,7,0,30,2,5,0,31,3,4,0,32,4,4,0,33,5,4,0,
    ]
    /// The hop that turns him round (0.28 s): body, head, how long, whether the head faces back.
    static let turnRun: [Int16] = [
        34,2,7,0,35,25,5,0,36,31,4,0,37,25,6,1,38,3,5,1,39,4,6,1,
    ]
    /// Down flat, hind legs out behind him (0.42 s): body, head, how long, whether the head faces back.
    static let flopRun: [Int16] = [
        40,0,5,0,41,2,5,0,42,3,4,0,43,4,4,0,44,4,5,0,45,2,8,0,46,1,7,0,47,1,6,0,48,0,6,0,
    ]
    /// Up, and front paws first onto a seed (0.50 s): body, head, how long, whether the head faces back.
    static let pounceRun: [Int16] = [
        49,4,4,0,50,5,5,0,51,5,6,0,52,4,6,0,53,3,5,0,54,2,5,0,55,1,5,0,56,1,8,0,57,0,9,0,58,0,7,0,
    ]
    /// His rump goes from side to side (0.60 s): body, head, how long, whether the head faces back.
    static let bowRun: [Int16] = [
        60,0,6,0,61,2,6,0,62,2,6,0,59,0,6,0,60,0,6,0,61,2,6,0,62,2,6,0,59,0,6,0,60,0,6,0,61,2,6,0,
        62,2,6,0,59,0,6,0,
    ]
    /// Out of the bow (0.23 s): body, head, how long, whether the head faces back.
    static let riseRun: [Int16] = [
        63,2,6,0,64,3,6,0,65,0,6,0,66,0,10,0,
    ]
    /// Over a log too tall for him (0.76 s): body, head, how long, whether the head faces back.
    static let logRun: [Int16] = [
        67,4,4,0,68,5,4,0,69,4,5,0,70,1,7,0,71,0,6,0,72,1,7,0,73,2,6,0,74,1,7,0,75,0,7,0,76,3,6,0,
        77,2,6,0,78,0,5,0,79,3,5,0,80,4,4,0,81,1,4,0,82,1,4,0,83,0,4,0,
    ]
    /// From his nose to his rump (0.86 s): body, head, how long, whether the head faces back.
    static let shakeRun: [Int16] = [
        84,2,5,0,85,14,5,0,86,26,5,0,87,15,5,0,88,26,5,0,89,14,5,0,90,15,5,0,91,12,5,0,92,1,5,0,93,2,5,0,
        94,0,5,0,95,2,5,0,96,0,5,0,97,0,5,0,98,0,8,0,98,11,9,0,98,0,16,0,
    ]
    /// One way, then the other (1.22 s): body, head, how long, whether the head faces back.
    static let tiltRun: [Int16] = [
        98,0,14,0,98,25,5,0,98,27,5,0,99,28,42,0,98,27,4,0,98,25,5,0,98,29,5,0,99,30,42,0,98,29,4,0,98,26,7,0,
        98,25,5,0,98,0,8,0,
    ]
    /// The bound, both hind paws first (0.53 s): body, head, how long, whether the head faces back.
    static let runRun: [Int16] = [
        0,2,4,0,1,3,4,0,2,4,4,0,3,5,4,0,4,5,4,0,5,5,4,0,6,6,4,0,7,5,4,0,8,4,4,0,9,3,4,0,
        10,0,4,0,11,1,4,0,12,1,4,0,13,0,4,0,14,0,4,0,15,0,4,0,
    ]
    // END POINTS

    // MARK: Where things sit

    /// Where he runs, and where he lies, from the left; and how far into the frame he starts.
    private static let homeX = 86, seatX = 77, startX = -14
    /// The row under his paws, from the bottom.
    private static let under = 1
    private static let gridAt = 16

    private let columns: Int
    private let rows: Int
    private var storage: [Float]
    private var dirty = true
    var field: [Float] {
        if dirty { paint(); dirty = false }
        return storage
    }

    // MARK: The performance

    enum Act { case burst, tilt, pounce, log, shake }
    private static let deck: [Act] = [.burst, .tilt, .log, .pounce, .shake]
    private var dealt = 0, waiting = 0
    private var steps: Float = 0

    /// Where the answer may break in after a drawing: into the skid, into the hop round, or up out of the bow.
    private enum Exit { case none, skid, stand, low }
    private enum Event { case none, slip, dart, bob, seat }
    private struct Cue {
        var body: Int, head: Int, hold: Int, ground = 0, lift = 0
        /// The ground goes by evenly through it.
        var even = false
        var back = false, headBack = false
        var exit = Exit.none, event = Event.none
    }
    private var queue = [Cue](), at = 0, left = 0, gone = 0
    /// The ground under him, and what it will be when the queue has played.
    private var ground = 0, planned = 0
    private var shownX = startX, shownFrom = 0, shift = 0
    /// The column of the world at the frame's left edge.
    private var view: Int { ground - shownX }
    /// How long a drawing of the bound is held, never under two frames of a 60 Hz screen; how long he has been at it, 0 to 1.
    private var beat: Float = 4.6, warm: Float = 0, owed: Float = 0
    private var time: Float = 0, lastAct: Float = 0
    private var speed: Float = 0

    // The ending.
    private var answered = false, since = 0, resting = -1, seatFrom = 0, seatStart = 0, seatGround = 0
    private var landing = Int.max

    // The meadow.
    private struct Seed {
        var x: Float, y: Float, vx: Float, vy: Float
        var age: Float = 0, life: Float, phase: Float
        var size: Int, front: Bool, bright = 7
        /// Hangs where it is; and how long since it last gave a start, seconds.
        var held = false, bob: Float = 9
        /// Slipping out from under his paws: where from, and how far it has to go.
        var from = SIMD2<Float>(), go = SIMD2<Float>()
    }
    /// A piece of the tall clock as he goes through it: where it is in the cloud, how long it lasts, and what it leaves.
    private struct Tuft { var x: Float, y: Float, life: Float, leaves: Bool, lean: Int, bright: Int, edge: Bool }
    private var seeds = [Seed](), tufts = [Tuft]()
    private var cloudX: Float = 0, cloudY: Float = 0, dragged: Float = 0, cloudAge: Float = -1
    private static let most = 90
    /// The clocks by number, sixty four at a time: which one each slot holds, and when it let go (-1 while whole).
    private var plants = [(key: Int, since: Float)](repeating: (Int.min, -1), count: 64)
    private var tall: (x: Int, since: Float)?
    private var log: Int?
    /// Where he is going to stand or lie. Nothing grows there, and a clock already standing lets go as his
    /// nose gets to it: one against his rump would look like a tail.
    private var bare: ClosedRange<Int>?
    /// How still the view is, 0 to 1: what stands far off behind him goes dark then.
    private var still: Float = 0
    private var letGo: Float = -1
    /// The one that comes down on his nose: 0 to 1 on its way, 1 there.
    private var nose: Float = -1, fall: Float = 94
    private var count = 0

    // The message bar (TalkSimulation): your voice is the seeds of the clocks he has run through.
    var talk: TalkCues?
    /// The bar's foot would cut off his paws and the grass.
    static let lift = 4
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Since it was told to leave.
    private var going: Float = 0
    private var voice = TalkTrail()
    /// How far the voice reaches over and under its middle at its loudest, art pixels, and the middle's row from the foot.
    private static let voiceReach: Float = 14, voiceMiddle = 19
    /// How far everything stands from where it is in the island's 153 columns.
    private let aside: Int
    /// Whether this is the message bar's scene, talking or still.
    private let spoken: Bool

    convenience init(size: SIMD2<Float>) { self.init(size: size, columns: 300, floats: 16384) }

    /// In the message bar, running in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: size, columns: 640, floats: 65536, talking: TalkCues(), at: Self.homeX)
    }

    /// `at` is what stands at its place in the message bar: where he runs, or where he lies.
    private init(size: SIMD2<Float>, columns most: Int, floats: Int, talking: TalkCues? = nil, at place: Int? = nil) {
        columns = min(max(Int((size.x / Self.art).rounded(.up)), 8), most)
        // The island's field is at most 16384 floats, so a bigger frame than its own gives up rows.
        rows = min(max(Int((size.y / Self.art).rounded(.up)), 8), (floats - Self.gridAt) / columns)
        spoken = place != nil
        aside = place.map { [columns] in Int((Float(columns) * Self.talkingAt).rounded()) - $0 } ?? (columns - 153) / 2
        talk = talking
        storage = [Float](repeating: 0, count: Self.gridAt + columns * rows)
        storage[0] = 1; storage[6] = Float(columns); storage[7] = Float(rows); storage[8] = Self.art
        queue.reserveCapacity(128); seeds.reserveCapacity(Self.most); tufts.reserveCapacity(120)
        shownX = talking == nil ? middle(Self.startX) : Self.outside
        // He is in the air as the island opens, about to land.
        run(from: 6, to: 15)
        enter()
        for k in inView { _ = slot(k) }
        show()
    }

    /// `x` of the island's 153 columns, in a frame of another width.
    private func middle(_ x: Int) -> Int { x + aside }

    /// Out of sight past the message bar's left edge.
    private static let outside = -30
    /// On his way in or out of the message bar: his legs go twice as quick, and the view goes on as ever.
    private var crossing: Bool { talk.map { time < 0.95 || $0.leaving } ?? false }

    /// In the message bar: in from the left as the bar opens, and off to the right when the talking is over.
    private func crossBar(_ dt: Float, leaving: Bool) {
        var to = shownX
        if leaving {
            going += dt
            surge += (90 + 1500 * going) * dt
            to += Int(surge); surge -= Float(Int(surge))
        } else if time < 0.95 {
            let u = min(time / 0.95, 1), home = Float(middle(Self.homeX))
            to = Int((Float(Self.outside) + (home - Float(Self.outside)) * (1 - pow(1 - u, 3))).rounded())
        }
        // He goes over the ground, and the view stays with the meadow.
        ground += to - shownX; shownFrom += to - shownX; planned += to - shownX
        shownX = to
    }
    private var surge: Float = 0

    func step(dt: Float, life: IslandLife) {
        time += dt
        let open = min(life.open, 1000), before = ground
        warm = 1 - exp(-open / 5)
        beat = 4 + 0.6 * exp(-open / 3)
        if talk != nil {
            // Always the same, so a word is as long whenever you say it.
            warm = 0; beat = 5.6
        }
        if life.steps > steps {
            waiting = min(waiting + Int(life.steps - steps), 2)
            steps = life.steps
        }
        if life.landed >= 0 && !answered { answer() }
        if answered { since += 1 }

        if resting >= 0 {
            resting += 1
            rest()
        } else {
            for _ in 0..<(crossing ? 2 : 1) {
                left -= 1
                if left <= 0 { next() } else { flow() }
            }
        }
        if let talk {
            crossBar(dt, leaving: talk.leaving)
            voice.lay(talk.voice, row: Float(rows - Self.voiceMiddle), to: ground - 16)
        }
        speed += (Float(ground - before) / dt - speed) * (1 - exp(-dt * 8))
        still = min(max(still + (stopping ? dt * 9 : -dt * 7), 0), 1)
        drift(dt)
        show()
        storage[9] = open < 0.03 ? 0 : open < 0.07 ? 0.5 : open < 0.11 ? 0.8 : 1
        dirty = true
    }

    /// Braking, or standing somewhere.
    private var stopping: Bool {
        let b = queue[at].body
        return b >= Body.stop + 2 && b < Body.go || b >= Body.turn && b < Body.pounce || b >= Body.pounce + 5 && b < Body.log || b >= Body.shake
    }

    /// With no paw down the ground goes by evenly.
    private func flow() {
        let c = queue[at]
        guard c.even else { return }
        // All of it before the next drawing, which has ground of its own.
        travel((c.ground - gone + max(left, 1) - 1) / max(left, 1))
    }

    /// The ground goes by, and he goes over it: the view keeps what is left.
    private func travel(_ g: Int) {
        let c = queue[at]
        ground += g; gone += g
        if answered {
            shownX = seatFrom + (seatGround == 0 ? ground - seatStart : (middle(Self.seatX) - seatFrom) * (ground - seatStart) / seatGround)
        } else if crossing {
            shownX += g / 2; shownFrom += g / 2
        } else if c.ground != 0 {
            shownX = shownFrom + shift * gone / c.ground
        }
    }

    private func next() {
        let c = queue[at]
        if c.even { travel(c.ground - gone) }
        at += 1
        if at == queue.count {
            if answered { resting = 0; rest(); return }
            plan()
        }
        enter()
    }

    private func enter() {
        let c = queue[at]
        left = c.hold; gone = 0
        // He comes in over still ground; then the view goes with him.
        let far = Float(middle(Self.homeX) - shownX) + 3 * sin(time * 0.45)
        shownFrom = shownX; shift = crossing ? 0 : min(Int(max(far * 0.16, -1).rounded()), c.ground)
        if !c.even { travel(c.ground) }
        switch c.event {
        case .slip: slip()
        case .dart: dart()
        case .bob: for i in seeds.indices where seeds[i].held { seeds[i].bob = 0 }
        case .seat: letGo = 0
        case .none: break
        }
    }

    // MARK: What to do next

    private func add(_ c: Cue) { queue.append(c); planned += c.ground }

    /// Drawings `from` to `to` of the bound. Once he is warm his flights lose a drawing each: the legs go quicker.
    private func run(from: Int, to: Int, quick: Bool = false) {
        guard from <= to else { return }
        let b = quick ? 4 : beat
        for f in from...to {
            if (quick || warm > 0.6), f == 12 || (f == 4 && to > 4) { continue }
            let hang: Float = quick ? 1 : f == 5 || f == 6 ? 1.35 : 1
            owed += b * hang
            let hold = max(Int(owed + 0.001), 4)
            owed -= Float(hold)
            let up = Self.down[Body.run + f] == 0
            // As fast through the air as over the ground, and a little faster the longer he has run.
            let far = up ? Int((Float(hold) * 4 / b * (quick ? 1.2 : 1.1 + 0.3 * warm) + 0.5)) : 4
            add(Cue(body: Self.runRun[f * 4].int, head: Self.runRun[f * 4 + 1].int, hold: hold, ground: far,
                    lift: f == 5 || f == 6 ? 1 : 0, even: up, exit: f == 7 ? .skid : .none))
        }
    }

    /// One of the other runs, from its drawing `from`. A skid slides evenly, paws and all; on the log the paws hold.
    private func play(_ list: [Int16], from: Int = 0, to: Int = 1000, back: Bool = false, most: Int = 1000, exit: (Int) -> Exit = { _ in .none }) {
        for i in from..<min(list.count / 4, to) {
            let b = list[i * 4].int
            add(Cue(body: b, head: list[i * 4 + 1].int, hold: min(list[i * 4 + 2].int, most), ground: Self.advance[b].int,
                    even: b >= Body.stop && b < Body.stop + 7 || Self.down[b] == 0 && !(b >= Body.log + 1 && b <= Body.log + 10),
                    back: back, headBack: back != (list[i * 4 + 3] == 1), exit: exit(i)))
        }
    }

    private func plan() {
        queue.removeAll(keepingCapacity: true); at = 0; planned = ground
        // With no step for a while he finds something himself.
        if talk == nil && waiting == 0 && time - lastAct > 4.5 && time > 4.5 { waiting = 1 }
        guard waiting > 0 else { run(from: 0, to: 15); return }
        waiting -= 1
        let act = Self.deck[dealt % Self.deck.count]
        dealt += 1
        switch act {
        case .burst:
            run(from: 0, to: 15); run(from: 0, to: 4)
            tall = (planned + 34, -1)
            run(from: 5, to: 15)
        case .log:
            run(from: 0, to: 15); run(from: 0, to: 4)
            log = planned + 30
            // No way out of it until he is over.
            play(Self.logRun)
            run(from: 12, to: 15)
        case .pounce:
            run(from: 0, to: 15); run(from: 0, to: 4)
            // He comes down 28 further on, with it just past his toes.
            bare = planned - 6...planned + 76
            seeds.append(Seed(x: Float(planned + 54), y: Float(rows - 10), vx: 0, vy: 0, life: 1000, phase: 1, size: 3, front: true, held: true))
            let up = queue.count
            play(Self.pounceRun, exit: { $0 >= 7 ? .low : .none })
            queue[up + 4].event = .dart
            play(Self.bowRun, exit: { _ in .low })
            play(Self.riseRun, exit: { $0 == 3 ? .stand : .none })
            queue[queue.count - 1].event = .slip
            leave()
        case .tilt:
            run(from: 0, to: 7); play(Self.stopRun, exit: { $0 >= 8 ? .stand : .none })
            bare = planned - 34...planned + 54
            seeds.append(Seed(x: Float(planned + 31), y: Float(rows - 22), vx: 0, vy: 0, life: 1000, phase: 0, size: 3, front: true, held: true))
            let tilt = queue.count
            play(Self.tiltRun, exit: { _ in .stand })
            // It gives a start, and he tilts his head at it; and again.
            queue[tilt].event = .bob; queue[tilt + 4].event = .bob
            let off = queue.count
            leave()
            queue[off + 1].event = .slip
        case .shake:
            run(from: 0, to: 7); play(Self.stopRun, exit: { $0 >= 8 ? .stand : .none })
            bare = planned - 34...planned + 36
            play(Self.shakeRun, exit: { _ in .stand })
            leave()
        }
        var t = 0
        for c in queue { t += c.hold }
        lastAct = time + Float(t) / 120
    }

    /// From a stand back into the bound.
    private func leave() {
        play(Self.goRun, exit: { $0 < 2 ? .stand : .none })
        run(from: 5, to: 15)
    }

    // MARK: The answer

    private func answer() {
        answered = true
        waiting = 0
        // What he is in the middle of ends at the first place it can.
        var i = at
        while i < queue.count && queue[i].exit == .none { i += 1 }
        var exit = Exit.none
        if i < queue.count { exit = queue[i].exit; queue.removeSubrange((i + 1)...) }
        // One kick at the log is enough now: the view stands still through those two, so nothing jumps.
        if let k = queue[(at + 1)...].firstIndex(where: { $0.body == Body.log + 5 }) { queue.removeSubrange(k...(k + 1)) }
        for j in at..<queue.count {
            if j == at { left = min(left, 4) } else if queue[j].hold > 4 {
                // Quicker, over as much ground.
                queue[j].hold = 4
            }
        }
        for i in seeds.indices where seeds[i].held || seeds[i].go.x > 0 { seeds[i].held = false; seeds[i].go = .zero; seeds[i].age = 0; seeds[i].life = 2.6; seeds[i].vx = 16; seeds[i].vy = -16 }
        planned = ground
        for j in (at + 1)..<max(queue.count, at + 1) { planned += queue[j].ground }
        if queue[at].even { planned += queue[at].ground - gone }
        if exit == .none { run(from: 0, to: 7, quick: true); exit = .skid }
        let need = middle(Self.seatX) - shownX
        if exit == .skid {
            // Too near the edge he came in by: he runs on until there is room to stop.
            while planned - ground + 26 < need { run(from: 8, to: 15, quick: true); run(from: 0, to: 7, quick: true) }
            play(Self.stopRun, to: 9)
        } else if exit == .low {
            play(Self.riseRun, most: 6)
        }
        // Looking half round already, his head goes on from there.
        let half = queue[queue.count - 1].head >= Head.t
        if half && queue[queue.count - 1].head > Head.tshut { add(Cue(body: Body.stand, head: Head.t, hold: 5)) }
        let turn = queue.count - (half ? 1 : 0)
        play(Self.turnRun, from: half ? 1 : 0)
        let hops = planned - ground < 14
        if hops {
            // From a stand, or nearly, the view stays and the hop itself takes him to where he lies.
            let need = need - (planned - ground)
            var to = 0
            for j in 1...4 {
                let g = need * j / 4 - to
                queue[turn + j].ground = g; queue[turn + j].even = true; to += g
            }
            planned += need
        }
        let f = queue.count
        play(Self.flopRun, back: true)
        queue[f + 4].event = .seat
        bare = planned - 36...planned + 34
        seatFrom = shownX; seatStart = ground; seatGround = hops ? 0 : planned - ground
        landing = 0
        for j in (at + 1)..<queue.count { landing += queue[j].hold }
        landing += left
        nose = 0
        // The seed takes its time, less of it if he was long in getting here: it is on his nose before the island folds.
        fall = Float(min(max(352 - landing, 62), 94))
    }

    /// How he lies: his breath on one clock, his face on another.
    private static let breath = [Body.rest, Body.rest + 1, Body.rest + 2, Body.rest + 1]
    private static let faces: [(Int, Int)] = [
        (Head.downUp, 150), (Head.shutUp, 14), (Head.downUp, 90), (Head.aheadUp, 60), (Head.panthalfUp, 6), (Head.pantUp, 18), (Head.pantbUp, 14),
        (Head.pantUp, 18), (Head.pantbUp, 14), (Head.pantFlick, 7), (Head.pantUp, 14), (Head.pantbUp, 14), (Head.pantUp, 18), (Head.panthalfUp, 7),
        (Head.aheadUp, 80), (Head.halfUp, 5), (Head.shutUp, 12), (Head.halfUp, 5), (Head.aheadUp, 70), (Head.aheadFlick, 7), (Head.aheadUp, 8), (Head.aheadFlick, 7), (Head.aheadUp, 60),
        (Head.downPert, 10), (Head.downUp, 170),
    ]
    private static let round = faces.reduce(0) { $0 + $1.1 }

    private func rest() {
        let b = Self.breath[(resting / 34) % 4]
        var head = Head.aheadUp
        // He sees it come, and then it is on his nose.
        let from = resting - 48
        if from < 0 {
            head = [Head.panthalfUp, Head.pantUp, Head.pantUp, Head.pantbUp, Head.pantbUp, Head.pantUp, Head.panthalfUp, Head.aheadUp][resting / 6]
        } else {
            var t = from % Self.round
            for f in Self.faces { if t < f.1 { head = f.0; break }; t -= f.1 }
        }
        queue.removeAll(keepingCapacity: true); at = 0
        queue.append(Cue(body: b, head: head, hold: 1, back: true, headBack: true))
        if resting == 0 { shownX = middle(Self.seatX) }
    }

    private var bodyY: Int { rows - Self.under - queue[at].lift }
    private var skull: SIMD2<Int> {
        let c = queue[at], n = Self.neck[c.body * 2].int
        return SIMD2(shownX + (c.back ? -1 - n : n), bodyY + Self.neck[c.body * 2 + 1].int)
    }
    /// Where a seed stands on his nose.
    private var perch: SIMD2<Float> {
        let c = queue[at], s = skull, n = Self.nose[c.head * 2].int
        return SIMD2(Float(s.x + (c.headBack ? -n : n)), Float(s.y + Self.nose[c.head * 2 + 1].int))
    }

    private func show() {
        let c = queue[at], s = skull
        storage[1] = Float(c.body); storage[2] = Float(c.head)
        storage[3] = c.back ? 1 : 0; storage[12] = c.headBack ? 1 : 0
        storage[4] = Float(shownX); storage[5] = Float(bodyY)
        storage[10] = Float(s.x); storage[11] = Float(s.y)
    }

    // MARK: The meadow

    /// The same number for the same place, always.
    private static func chance(_ a: Int, _ b: Int = 0) -> Int {
        var h = UInt32(truncatingIfNeeded: a) &* 0x9E3779B1 ^ (UInt32(truncatingIfNeeded: b) &* 0x85EBCA77 &+ 0x1234567)
        h ^= h >> 15; h = h &* 0x2C1B3C6D; h ^= h >> 12; h = h &* 0x297A2D39; h ^= h >> 15
        return Int(h >> 1)
    }
    /// The next of a run of numbers, 0 to 1.
    private func roll() -> Float { count += 1; return Float(Self.chance(count, 7) % 1000) / 999 }

    private static let gap = 23
    private struct Plant { var x: Int, high: Int, near: Bool, r: Int }
    /// Clock `k` of the meadow. The near ones stand in his way; the others stand back and he runs by.
    private func plant(_ k: Int) -> Plant {
        // In the message bar they all stand back: what he leaves behind him there is your voice.
        let h = Self.chance(k, 3), near = !spoken && (k % 5 + 5) % 5 == 0 || (k % 5 + 5) % 5 == 2
        return Plant(x: k * Self.gap + h % 15, high: near ? 7 + h / 16 % 8 : 12 + h / 16 % 11, near: near, r: near || h / 256 % 3 == 0 ? 3 : 2)
    }
    /// The slot for clock `k`, made as it first comes in from the right. None where a log or a tall one is.
    private func slot(_ k: Int) -> Int {
        let i = k & 63
        if plants[i].key != k {
            let x = plant(k).x
            var open = true
            if let log, abs(log - x) < 22 { open = false }
            if let tall, abs(tall.x - x) < 12 { open = false }
            if let bare, bare.contains(x) { open = false }
            // Your voice has the air to itself in the message bar: a clock here and there is enough.
            if spoken && k % 4 != 0 { open = false }
            plants[i] = (k, open ? -1 : -2)
        }
        return i
    }
    /// Clock `k` of the ones far off: where it stands, on ground that goes by more slowly, and how high.
    private func farOff(_ k: Int) -> (x: Int, high: Int) { let h = Self.chance(k, 11); return (k * 31 + h % 19, 13 + h / 32 % 7) }
    private var inView: ClosedRange<Int> {
        let a = Int((Float(view - 24) / Float(Self.gap)).rounded(.down)), b = Int((Float(view + columns + 6) / Float(Self.gap)).rounded(.down))
        return a...max(a, b)
    }

    private func let_(_ s: Seed) { if seeds.count < Self.most { seeds.append(s) } }

    /// A clock at (x, y) lets go, `many` seeds from round its edge. `calm` when nothing brushed it.
    private func burst(x: Float, y: Float, r: Float, many: Int, calm: Bool, lift: Float = 0) {
        for i in 0..<many {
            let a = (Float(i) + roll() * 0.6) / Float(many) * 2 * .pi, px = cos(a), py = sin(a)
            if calm {
                let_(Seed(x: x + px * r * (0.3 + 0.7 * roll()), y: y + py * r * 0.8, vx: px * 12 + (roll() - 0.5) * 44, vy: -2 - roll() * 34 - lift, life: 3.4 + roll() * 3,
                          phase: roll() * 6.28, size: i % 3 == 0 ? 2 : i % 3 == 1 ? 1 : 0, front: false))
            } else {
                let_(Seed(x: x + px * r, y: y + py * r, vx: speed * (0.45 + 0.55 * roll()) + px * 14, vy: -6 - roll() * 44 + py * 10, life: 1.9 + roll() * 1.5,
                          phase: roll() * 6.28, size: i % 4 == 0 ? 2 : i % 4 == 2 ? 1 : 0, front: false))
            }
        }
    }

    /// The one he had his eye on lets go of the air it hung in.
    private func slip() {
        for i in seeds.indices where seeds[i].held || seeds[i].go.x > 0 {
            seeds[i].held = false; seeds[i].go = .zero; seeds[i].age = 0; seeds[i].life = 3
            seeds[i].vx = 74; seeds[i].vy = -46; seeds[i].front = false
        }
    }

    /// The one he pounces on gets out from under his paws, low and ahead of them, and hangs in front of his nose.
    private func dart() {
        for i in seeds.indices where seeds[i].held {
            seeds[i].held = false; seeds[i].age = 0
            seeds[i].from = SIMD2(seeds[i].x, seeds[i].y); seeds[i].go = SIMD2(13, -15)
        }
    }

    /// He is through the tall clock's edge: it comes apart from there, and back along him.
    private func scatter(_ t: Int) {
        cloudX = Float(t); cloudY = Float(rows - 2 - 25); dragged = 0; cloudAge = 0; tufts.removeAll(keepingCapacity: true)
        // Rows of tufts, each set between two of the row under it: a ball at first, a cloud when they have opened out.
        for j in -5...5 { for i in -5...4 {
            let x = Float(i) * 4.6 + (j & 1 == 0 ? 0 : 2.3), y = Float(j) * 3.1, low = min(max((y + 5) / 14, 0), 1), d = (x > 0 ? x * x / (130 + 130 * low) : x * x / 400) + y * y / 200
            guard d < 0.86 + 0.3 * roll() else { continue }
            let h = Self.chance(i * 7 + j, 21) % 10
            // The top of it goes first, so his ears are the first of him out.
            tufts.append(Tuft(x: x + 2.6 * roll() - 1.3, y: y + 2.6 * roll() - 1.3, life: 0.25 + 0.15 * low + 0.12 * roll(), leaves: Self.chance(i, j + 40) % 4 == 0, lean: Self.chance(j, i) % 3 - 1,
                              bright: (h < 3 ? 7 : h < 7 ? 6 : 5) - (y > 4 ? 1 : 0), edge: d > 0.62))
        } }
    }
    /// Where a piece of the cloud is now: opening out from where he touched it; the low ones go along with him a way.
    private func spot(_ t: Tuft) -> SIMD2<Float> {
        let open = 0.34 + 0.66 * (1 - exp(-cloudAge * 15)) + max(cloudAge - 0.18, 0) * 0.8, low = min(max((t.y + 5) / 14, 0), 1)
        let fall = 6 * (1 - exp(-cloudAge * 14))
        return SIMD2(cloudX + t.x * open + dragged * (0.16 + 0.74 * low), cloudY + fall + t.y * open - max(cloudAge - 0.16, 0) * (34 - 14 * low))
    }

    private func drift(_ dt: Float) {
        let g = Float(ground), floor = Float(rows)
        // What he runs into lets go.
        for k in inView {
            let i = slot(k)
            guard plants[i].since == -1 else { if plants[i].since >= 0 { plants[i].since += dt }; continue }
            let p = plant(k), y = floor - 2 - Float(p.high)
            if (p.near || bare?.contains(p.x) == true) && Float(p.x) < g + 21 && Float(p.x) > g - 30 {
                plants[i].since = 0
                burst(x: Float(p.x), y: y, r: Float(p.r), many: p.near ? 7 : 4, calm: false)
            } else if letGo >= 0 && letGo > abs(Float(p.x) - g) / 130 {
                plants[i].since = 0
                burst(x: Float(p.x), y: y, r: Float(p.r), many: 7, calm: true)
            }
        }
        if letGo >= 0 {
            letGo += dt
            // And the ones far off behind him, out from the middle.
            let v = view, far = v * 2 / 5
            for k in (far - 8) / 31 - 1...(far + columns + 8) / 31 + 1 {
                let f = farOff(k), x = f.x - far, d = abs(Float(x - shownX))
                if d <= 58, letGo >= d / 130, letGo - dt < d / 130, abs(Float(x) - perch.x) > 11 {
                    // The ones that went dark behind him rise from behind him.
                    burst(x: Float(x + v), y: d < 40 ? floor - 7 : floor - 3 - Float(f.high), r: 3, many: 6, calm: true, lift: d < 40 ? 26 : 0)
                }
            }
        }
        if let t = tall {
            if t.since < 0 && Float(t.x) < g + 29 { tall!.since = 0; scatter(t.x) } else if t.since >= 0 { tall!.since += dt }
            if t.x < view - 12 { tall = nil }
        }
        if cloudAge >= 0 {
            cloudAge += dt; dragged += speed * dt * exp(-cloudAge * 2.2)
            for t in tufts where t.leaves && cloudAge >= t.life {
                // One in a few floats off as a seed, up and back; the rest is only fluff.
                let p = spot(t)
                let_(Seed(x: p.x, y: p.y, vx: speed * (0.05 + 0.3 * roll()), vy: -8 - roll() * 34, life: 1.7 + roll() * 1.7, phase: roll() * 6.28, size: 1 + Int(roll() * 1.99), front: false, bright: roll() > 0.6 ? 7 : 5))
            }
            tufts.removeAll { cloudAge >= $0.life }
            if tufts.isEmpty { cloudAge = -1 }
        }
        if let l = log, l < view - 16 { log = nil }
        if let b = bare, b.upperBound < view - 6 { bare = nil }

        // Off his coat as he shakes, and off his paws as he skids.
        let c = queue[at]
        if left == c.hold && resting < 0 {
            let s = c.body - Body.shake
            if s >= 1 && s <= 12 {
                let a = Float(s - 1) / 11, side: Float = s % 2 == 0 ? 1 : -1
                for j in 0..<(s % 3 == 0 ? 1 : 2) {
                    let_(Seed(x: g + 17 - a * 34 + side * 2, y: floor - 21 + a * 4, vx: side * (26 + roll() * 40), vy: -24 - roll() * 40,
                              life: 1.4 + roll() * 1.4, phase: roll() * 6.28, size: (s + j) % 3, front: false, bright: roll() > 0.5 ? 7 : 5))
                }
            }
            let k = c.body - Body.stop
            if k >= 0 && k <= 5 && k & 1 == 0 && !seeds.contains(where: { $0.held }) {
                let_(Seed(x: g + 15 + roll() * 5, y: floor - 3, vx: 50 + roll() * 50, vy: -18 - roll() * 22, life: 1.2 + roll(), phase: roll() * 6.28, size: k % 2, front: true))
            }
        }
        // And now and then one more, when all is quiet.
        if resting > 240 && resting % 170 == 0 {
            let k = resting / 170, x = Float(view + 14 + Self.chance(k, 5) % max(columns - 28, 1))
            let_(Seed(x: x, y: floor - 8 - Float(Self.chance(k, 6) % 8), vx: 2, vy: -8, life: 5.5, phase: Float(k), size: k % 2 + 1, front: false))
        }

        for i in seeds.indices {
            seeds[i].age += dt
            seeds[i].bob += dt
            if seeds[i].held { continue }
            if seeds[i].go.x > 0 {
                // Out first and low, then up.
                let a = seeds[i].age, out = 1 - exp(-a * 9), u = min(max((a - 0.10) / 0.55, 0), 1), rise = u * u * (3 - 2 * u)
                seeds[i].x = seeds[i].from.x + seeds[i].go.x * out; seeds[i].y = seeds[i].from.y + seeds[i].go.y * rise + 2 * sin(min(a * 14, .pi))
                continue
            }
            let k = exp(-dt * 2.3)
            seeds[i].vx = -5 + (seeds[i].vx + 5) * k
            let rise = 7 + seeds[i].phase * 1.2
            seeds[i].vy = -rise + (seeds[i].vy + rise) * k
            seeds[i].x += (seeds[i].vx + 7 * cos(seeds[i].age * (1.5 + seeds[i].phase * 0.2) + seeds[i].phase)) * dt
            seeds[i].y += seeds[i].vy * dt
        }
        seeds.removeAll { $0.age > $0.life || $0.y < 24 || $0.x < Float(view) - 30 }
        // The one for his nose sets out as he goes down, and is there before the island folds.
        if nose >= 0 { nose = min(max(Float(since - landing + 14) / fall, 0), 1) }
    }

    // MARK: Painting

    /// A clock, whole: 1 the tips of its fluff, 2 the light through it, 3 its heart, 4 a tip further back.
    private static let clocks: [Int: [[UInt8]]] = [
        2: ["01410", "12221", "42324", "12221", "01410"].map { $0.utf8.map { $0 - 48 } },
        3: ["0010100", "0124210", "1222221", "0423240", "1222221", "0124210", "0010100"].map { $0.utf8.map { $0 - 48 } },
        5: ["00010101000", "00142424100", "01422222410", "14222422241", "02224342220", "14243334241", "02224342220", "14222422241", "01422222410", "00142424100", "00010101000"].map { $0.utf8.map { $0 - 48 } },
    ]
    /// The log, its cut end toward him.
    private static let bark: [[UInt8]] = [
        "004444455444454444400", "043344433344433343340", "432234332333323333223", "423324332223222232222", "424332432222222222222", "423324322112222211222",
        "432234222222212222222", "433342222211222222212", "243321221122221112221", "024422222222222222110", "002211111111111111100",
    ].map { $0.utf8.map { $0 - 48 } }

    private func paint() {
        let cols = columns, rows = rows, view = view
        // Nothing here makes a list: in a Debug build that is most of what a frame costs.
        storage.withUnsafeMutableBufferPointer { all in
            let b = all.baseAddress! + Self.gridAt
            b.update(repeating: 0, count: cols * rows)
            /// `step` of `kind` (0 seeds, 1 grass, 2 bark) at (x, y): dimmer toward the frame's sides, and out.
            func put(_ x: Int, _ y: Int, _ depth: Int, _ kind: Int, _ step: Int) {
                guard x >= 0, y >= 0, x < cols, y < rows else { return }
                let edge = min(x, cols - 1 - x), s = step - (edge < 3 ? 3 : edge < 7 ? 2 : edge < 13 ? 1 : 0)
                if s > 0 { b[y * cols + x] = Float(depth * 64 + kind * 8 + min(s, 7)) }
            }
            func clock(_ x: Int, _ y: Int, _ r: Int, _ bright: Int) {
                guard let shape = Self.clocks[r] else { return }
                for (j, row) in shape.enumerated() { for (i, v) in row.enumerated() where v > 0 {
                    // Lit from above.
                    let up = j <= r - 1 ? 1 : 0
                    if v == 3 { put(x + i - r, y + j - r, 1, 1, max(bright - 1, 1)); continue }
                    put(x + i - r, y + j - r, 1, 0, max(v == 1 ? bright + up : v == 4 ? bright - 1 : bright - 2 + up + (bright > 3 && (i + j) & 1 == 0 ? 1 : 0), 1))
                } }
            }
            func seed(_ x: Float, _ y: Float, _ size: Int, _ lean: Float, _ depth: Int, _ step: Int) {
                let x = Int(x.rounded(.down)), y = Int(y.rounded(.down))
                let l = lean > 0.45 ? 1 : lean < -0.45 ? -1 : 0
                if size == 0 { put(x, y, depth, 0, step); put(x - l, y + 1, depth, 0, max(step - 3, 1)); return }
                if size == 1 {
                    put(x - 1, y + (l < 0 ? 1 : 0), depth, 0, step); put(x + 1, y + (l > 0 ? 1 : 0), depth, 0, step)
                    put(x, y + 1, depth, 0, max(step - 2, 1)); put(x - l, y + 2, depth, 0, max(step - 4, 1)); return
                }
                if size == 3 {
                    for i in -2...2 where i != 0 { put(x + i, y - (abs(i) == 2 ? 1 : 0), depth, 0, step) }
                    put(x, y, depth, 0, step - 1); put(x, y + 1, depth, 0, step - 2); put(x - (l == 0 ? 0 : l), y + 2, depth, 0, step - 3)
                    put(x - l, y + 3, depth, 0, step - 3); put(x - l, y + 4, depth, 2, 5); return
                }
                // The tuft, open to the sky; the stem; the seed.
                if l == 0 { put(x - 1, y - 1, depth, 0, step); put(x + 1, y - 1, depth, 0, step) } else { put(x, y - 1, depth, 0, step); put(x + l, y - 1, depth, 0, step - 1); put(x + l * 2, y, depth, 0, step) }
                put(x, y, depth, 0, step - 1); put(x - l, y + 1, depth, 0, max(step - 3, 1)); put(x - l, y + 2, depth, 2, min(step, 4))
            }

            // Far off, going by more slowly.
            let far = view * 2 / 5, base = rows - 1
            for k in (far - 8) / 31 - 1...(far + cols + 8) / 31 + 1 {
                if spoken && k & 1 == 0 { continue }
                let f = farOff(k), x = f.x - far, high = f.high
                // Nothing far off stands behind the one on his nose.
                let quiet = nose > 0.1 && abs(Float(x) - perch.x) < 10
                if quiet && nose > 0.3 && letGo < 0 { continue }
                for y in (base - high)..<base { put(x, y, 1, 1, 1) }
                // Nor behind him anywhere, once he has stopped: it goes dark while he does.
                let d = abs(Float(x - shownX)), off = still * min(max((42 - d) / 6, 0), 1)
                if off < 0.75, letGo < 0 || d > 58 || letGo < d / 130 { clock(x, base - high - 2, 2, quiet || off > 0.3 ? 1 : 2) }
            }
            for i in 0..<6 {
                let h = Self.chance(i, 13), w = cols + 24, t = time * (3 + Float(h % 5))
                let x = ((h % w - far + Int(t)) % w + w) % w - 12, y = 40 + (h / 512 % 18) - Int(3 * sin(time * 0.5 + Float(i)))
                put(x, y, 1, 0, 3); put(x, y + 1, 1, 0, 1)
            }
            // The grass at his feet.
            for x in 0..<cols {
                let w = x + view, h = Self.chance(w, 1)
                put(x, base, 1, 1, h % 3 == 0 ? 3 : 2)
                let high = h / 8 % 9 == 0 ? 4 + h / 128 % 4 : h / 8 % 3
                for j in 0..<high { put(x + (j > 3 ? (h / 2048 % 2 == 0 ? 1 : -1) : 0), base - 1 - j, 1, 1, j == high - 1 && high > 3 ? 3 : high > 3 ? 2 : 1) }
            }
            // The clocks, on their stems.
            for k in inView {
                let s = plants[k & 63]
                guard s.key == k, s.since != -2 else { continue }
                let p = plant(k), x = p.x - view, top = base - 1 - p.high
                let sway = s.since >= 0 && s.since < 0.5 ? 1 : Int((0.8 * sin(time * 1.1 + Float(k))).rounded())
                for y in top..<base { put(x + (y < top + p.high / 2 ? sway : 0), y, 1, 1, s.since > 0.5 ? 1 : s.since >= 0 ? 2 : p.near ? 4 : 3) }
                if s.since == -1 { clock(x + sway, top, p.r, p.near ? 5 : 4) } else { put(x + sway, top, 1, 1, 4) }
            }
            if let t = tall {
                let x = t.x - view, top = base - 25
                for y in (t.since < 0 ? top : top + 8)..<base { put(x + (y > base - 9 ? -1 : 0), y, 1, 1, 4) }
                if t.since < 0 { clock(x, top, 5, 6) }
            }
            if let l = log {
                for (j, row) in Self.bark.enumerated() { for (i, v) in row.enumerated() where v > 0 { put(l - view + i - 10, base - 11 + j, 3, 2, Int(v)) } }
            }
            if spoken { paintVoice(seed) }
            for s in seeds {
                // Bright as it lets go, and the light goes out of it slowly.
                let a = s.age / s.life, step = s.held || s.go.x > 0 ? 7 : a < 0.45 ? 7 : max(Int((7.6 - (a - 0.45) / 0.55 * 7).rounded()), 1)
                let lean = sin(s.age * (1.5 + s.phase * 0.2) + s.phase) * (s.held ? 0.6 : 1), y = s.held ? s.y + 1.4 * sin(s.age * 2.2) - (s.bob < 0.3 ? 3 * sin(s.bob / 0.3 * .pi) : 0) : s.y
                seed(s.x - Float(view), y, s.size, lean, s.front ? 2 : 1, min(step, s.size == 0 ? 5 : s.bright))
            }
            if cloudAge >= 0 {
                // The dark of it first, then the tufts on that. A piece that has thinned is behind him, and he shows.
                for t in tufts {
                    let p = spot(t), k = cloudAge / t.life, x = Int(p.x.rounded()) - view, y = Int(p.y.rounded()), r = k < 0.5 ? (t.edge ? 2 : 3) : k < 0.6 ? 2 : k < 0.66 ? 1 : 0
                    if r > 0 { for j in -r...r { for i in -r...r where i * i + j * j <= r * r + 1 { put(x + i, y + j, 2, 0, (t.y > 5 ? 2 : t.y > -3 ? 3 : 4) - (k > 0.5 ? 1 : 0)) } } }
                }
                for t in tufts {
                    let p = spot(t), k = cloudAge / t.life, x = Int(p.x.rounded()) - view, y = Int(p.y.rounded()), over = k < 0.66 ? 2 : 1
                    let step = max(t.bright - (k > 0.9 ? 3 : k > 0.72 ? 1 : 0), 1), l = t.lean
                    // The same small parachutes that float off: two tips, the light under them, the stem.
                    if l == 0 { put(x - 1, y - 1, over, 0, step); put(x + 1, y - 1, over, 0, step) } else { put(x, y - 1, over, 0, step); put(x + l * 2, y, over, 0, step) }
                    put(x, y, over, 0, max(step - 1, 1)); put(x - l, y + 1, over, 0, max(step - 3, 1)); put(x - l, y + 2, over, 0, max(step - 4, 1))
                }
            }
            if nose > 0 {
                let e = 1 - (1 - nose) * (1 - nose), p = perch, off = 1 - e
                let x = p.x - 17 * off + 5 * off * sin(e * 7), y = p.y - 2 - 20 * off
                seed(x, y - 2, 3, nose < 1 ? cos(e * 7) * off * 1.4 : 0, 2, 7)
            }
        }
    }

    /// Your voice as seeds in the air: open parachutes from as high as you were loud down to as low,
    /// each with room round it, and in a silence small ones, low over the grass. Each place keeps its
    /// own; they turn a little, lift as they go back, and the light goes out of them.
    private func paintVoice(_ seed: (Float, Float, Int, Float, Int, Int) -> Void) {
        let front = Float(max(shownX - 16, 1)), apart = 6, under: Float = 7
        for k in (view / apart - 2)...((view + columns) / apart + 1) {
            let h = Self.chance(k, 31), column = k * apart + h % 2, x = Float(column - view)
            guard let laid = voice.soft(column) else { continue }
            let away = front - x, old = min(max(away / front, 0), 1), far = laid.said * min(max(away / 9, 0), 1) * Self.voiceReach
            let middle = laid.row - 5 * old * old, light = 7 - Int(old * old * 4.4)
            if far < 2.5 {
                if k & 1 == 0 { seed(x, middle + sin(time * 1.6 + Float(h % 63) * 0.1), k & 2 == 0 ? 1 : 0, 0, 1, max(light - 2, 1)) }
                continue
            }
            // From the top down: the highest is the brightest.
            var y = -far, i = 0
            while y <= far - 1 {
                let own = Float(h / 64 % 63) * 0.1 + Float(i) * 1.7, lean = sin(time * 1.5 + own)
                // As they get old they thin out, the ones inside first.
                if i == 0 || old < 0.45 || (h >> (i + 4)) % 8 > Int(old * 8) - 3 {
                    seed(x, middle + y + (i == 0 ? 0 : lean * 0.8), 2, lean * 0.8, 1, max(light - min(i, 3), 1))
                }
                y += under; i += 1
            }
        }
    }

    // MARK: The still

    /// With Reduce Motion, in the message bar: he lies there looking back at your voice.
    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let sim = IslandPixelCorgiSim(size: size, columns: 640, floats: 65536, at: seatX)
        sim.lieDown()
        sim.seeds.removeAll()
        let view = sim.view
        sim.voice = .level(voice, row: Float(sim.rows - voiceMiddle), from: view + 12, to: view + Int(sim.perch.x) - 8)
        sim.dirty = true
        return sim.field
    }

    /// He lies there with a seed on his nose, and the meadow's seeds are up.
    static func settled(size: SIMD2<Float>) -> [Float] {
        let sim = IslandPixelCorgiSim(size: size)
        sim.lieDown()
        return sim.field
    }

    private func lieDown() {
        var life = IslandLife()
        for i in 1...480 {
            let t = Float(i) / 120
            life.open = t
            life.landed = t >= 2.1 ? t - 2.1 : -1
            step(dt: 1 / 120, life: life)
        }
    }
}

private extension Int16 { var int: Int { Int(self) } }
private extension Int8 { var int: Int { Int(self) } }
