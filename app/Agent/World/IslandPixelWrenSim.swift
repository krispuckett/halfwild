import Foundation
import simd

/// Pixel wren's simulation: a wren in pixel art flying through a dark wood while the agent
/// works, pouring ribbons of the hour's sky off its wings, and landing on a twig to sing when
/// the answer comes. Everything here is in art pixels (four of a 3x screen's), the frame's top
/// left at 0, so what the shader draws stays on one crisp grid.
///
/// The world moves, the bird mostly holds its place: the world slides left past it, faster the
/// longer the agent thinks, and the ribbons are left behind in it. Each ribbon is a run of
/// points dropped behind a wing every step, aged here and painted into a grid the size of the
/// frame, so the shader reads one cell a pixel. The world moves in whole art pixels, so a ribbon
/// slides as one piece and never crawls.
///
/// The bird plays one act at a time (`Act`), each with a start and a length. Flying is the act
/// between the others: beats, then wings shut and a short arc. Small acts come on their own, a
/// glance at us, a look down, a dip under a branch, a flutter up. Every step brings a big one:
/// a burst, a barrel roll, a swoop, a weave between two plants. The answer brings the landing,
/// three seconds end to end, since the island folds then: it spots the twig, backbeats, touches
/// at one second, finds its balance, folds, cocks its tail, sings, and looks over at us. It beats
/// its wings through nearly all of this: they shut only for a bound, a roll and the moment it
/// ducks past something, and a hard stroke (`heave`) carries it up out of every low place.
///
/// The welcome (Welcome.swift) drives the same bird by `cues` in place of a turn: it begins on
/// its twig, takes off when it's told to, and once it's back on the twig sings for as long as the
/// words come. With no cues, as in the island, none of that runs.
///
/// The field:
///   0      1 once made
///   1      the bird's frame (IslandPixelWren.metal, pw_frames)
///   2, 3   the bird's body center, art pixels, whole
///   4      the far motes' layer offset, whole art pixels
///   5      the world's speed, art pixels a second
///   6, 7   the twig's hold point, art pixels, whole (x below -500: no twig)
///   8      calm, 0 flying to 1 perched
///   9      a flash, 0 to 1: a step's burst, or a phrase of the song beginning
///   10, 11 the grid's columns and rows
///   12     how strongly the ribbons light the bird, 0 to 1
///   13     the art pixel, points
///   14, 15 the middle and near motes' layer offsets
///   16     how far the twig's tip gives under the landing, whole art pixels (down is positive)
///   17     the light on the wood the flight leaves behind, 1 to 0 once it lands
///   18, 19 the twig it took off from, while it slips away behind, as 6 and 7
///   20-97  the wood: its light and eighteen pieces (PixelWrenWood)
///   98...  the grid, row by row from the top: ribbon kind times 16 (0 the near wing's, 1 the far
///          wing's, 2 and 3 a step's fan, 4 the wash and the song, 5 the same in front of the
///          bird), plus its light across the ribbon times 4 (0 inner, 1 the lit top edge, 2 the
///          deep lowest row), plus its heat (0 to 3.9), 0 where there is none
final class IslandPixelWrenSim: WelcomeSimulation, TalkSimulation {
    /// Steps a second.
    static let rate: Double = 120

    /// One art pixel, points: four pixels of a 3x screen, which every phone with an island has.
    static let art: Float = 4.0 / 3.0
    static let woodAt = 20
    static let header = woodAt + PixelWrenWood.size
    /// Ribbons: the near wing, the far wing, and two that fan out on a step.
    static let ribbons = 4
    /// The order they are painted in, back to front: the near wing's goes over the rest.
    static let paintOrder = [1, 2, 3, 0]
    /// Points a ribbon holds: a little over three seconds at the step rate.
    static let capacity = 420
    /// What each point keeps: x, y, drift, age, life, starting heat, 1 where a ribbon starts, how
    /// deep it may get (thin at the opening, full after), and its place in a roll's twist (1 the
    /// side toward us, -1 the far side).
    static let stride = 9
    /// How deep each ribbon is where it leaves the bird, in art pixels; it tapers to a thread.
    static let depth: [Float] = [5, 3, 1.8, 1.8]

    // BEGIN TIPS
    /// Frames by name (IslandPixelWren.metal, pw_frames). The first ninety fly, in three rolls
    /// (the belly turned toward us, level, the back turned toward us), each in three pitches
    /// (nose down, level, nose up), ten frames each: eight of the wingbeat and two smears. The
    /// ones here named for a head fly the same ten, level; `neck` in all three pitches.
    enum Pose {
        static let smearDown = 8, smearUp = 9
        static let us = 98, usBlink = 108, down = 118, open = 128, neck = 138
        static let glide = 90, tuck = 91
        static let shutUp = 168, shutDown = 169, shutTurn = 170, shutUs = 171, shutUsBlink = 172
        static let shutNeck = 174
        static let roll = 175
        static let spot = 185, swing = 186, back = 188, backSmear = 190
        static let touchdown = 195, teeter = 196, fold = 199, cock = 201
        static let perch = 94, blink = 95, look = 96, flick = 97
        static let turn = 204, facing = 205, facingBlink = 206, tilt = 207, tiltBlink = 208
        static let shake = 209, sing = 212
        static let ready = 218, crouch = 219, spring = 220, leapSmear = 222, leap = 223
    }
    /// The perched frames' feet stand this far below the body's center, art pixels.
    static let feet: Float = 8
    /// The open mouth, singing, from the body's center.
    static let mouth = SIMD2<Float>(11, -11)
    // END TIPS

    /// A frame and how long it is held, in sixtieths of a second.
    typealias Cue = (frame: Int, ticks: Int)

    /// A bound: wings shut, up and over in a short arc.
    static let boundCues: [Cue] = [(Pose.shutUp, 5), (Pose.tuck, 5), (Pose.shutDown, 6)]
    static let quickBoundCues: [Cue] = [(Pose.shutUp, 3), (Pose.shutNeck, 7), (Pose.shutDown, 3)]
    /// A barrel roll: it gathers itself, then goes right over.
    static let gather = 7
    static let rollCues: [Cue] = [(Pose.shutUp, 4), (Pose.tuck, 3)] + (0..<10).map { (Pose.roll + $0, 3) }

    /// The landing, sixtieths of a second after the answer. It touches at one second, the song
    /// starts at `songTick`, the look at us is over by 2.77 s, and it ends on the perch.
    static let touchTick = 60, songTick = 91
    static let landCues: [Cue] = [
        // It sees the twig: head up, a held beat.
        (Pose.spot, 15),
        // Swings upright and beats back twice, tail fanned, feet reaching.
        (Pose.swing, 4), (Pose.swing + 1, 4),
        (Pose.back, 3), (Pose.back + 1, 2), (Pose.backSmear, 1), (Pose.back + 3, 2), (Pose.back + 4, 3), (Pose.back + 5, 2), (Pose.back + 6, 3),
        (Pose.back, 3), (Pose.back + 1, 2), (Pose.backSmear, 1), (Pose.back + 3, 2), (Pose.back + 4, 3), (Pose.back + 5, 2), (Pose.back + 6, 3),
        (Pose.back, 5),
        // Down, and it finds its balance.
        (Pose.touchdown, 5), (Pose.teeter, 5), (Pose.teeter + 1, 5), (Pose.teeter + 2, 4),
        (Pose.fold, 2), (Pose.fold + 1, 2), (Pose.cock, 2), (Pose.cock + 1, 2), (Pose.cock + 2, 4),
        // Three phrases, the last the longest, its throat trembling.
        (Pose.sing, 3), (Pose.sing + 1, 2), (Pose.sing + 2, 3), (Pose.sing + 3, 5), (Pose.sing + 4, 2), (Pose.sing + 5, 2),
        (Pose.sing, 2), (Pose.sing + 1, 2), (Pose.sing + 2, 2), (Pose.sing + 3, 4), (Pose.sing + 4, 2), (Pose.sing + 5, 2),
        (Pose.sing, 3), (Pose.sing + 1, 2), (Pose.sing + 2, 3), (Pose.sing + 3, 4), (Pose.sing + 4, 2), (Pose.sing + 3, 3),
        (Pose.sing + 4, 2), (Pose.sing + 2, 2), (Pose.sing + 5, 2),
        // The beak shuts, the head tips toward us, a blink, and back to its perch.
        (Pose.turn, 2), (Pose.tilt, 9), (Pose.tiltBlink, 5), (Pose.tilt, 3), (Pose.turn, 2), (Pose.perch, 14),
    ]
    /// Held longer, a quiet loop that begins and ends on the landing's last pose. One
    /// soft phrase of the song in it, `softTick` after it starts.
    static let perchCues: [Cue] = [
        (Pose.perch, 90), (Pose.blink, 6), (Pose.perch, 80), (Pose.flick, 7), (Pose.perch, 26),
        (Pose.look, 84), (Pose.perch, 60), (Pose.turn, 3), (Pose.facing, 44), (Pose.facingBlink, 6), (Pose.facing, 30), (Pose.turn, 3),
        (Pose.perch, 50), (Pose.shake, 2), (Pose.shake + 1, 3), (Pose.shake + 2, 3), (Pose.shake + 1, 3), (Pose.perch, 70),
        (Pose.sing, 4), (Pose.sing + 1, 2), (Pose.sing + 2, 3), (Pose.sing + 3, 9), (Pose.sing + 4, 4), (Pose.sing + 3, 5), (Pose.sing + 5, 3), (Pose.sing, 3),
        (Pose.perch, 90), (Pose.turn, 3), (Pose.tilt, 50), (Pose.tiltBlink, 6), (Pose.tilt, 24), (Pose.turn, 3), (Pose.perch, 40),
    ]
    static let softTick: Int = perchCues.prefix { $0.frame != Pose.sing }.reduce(0) { $0 + $1.ticks } + 6
    static let perchTicks: Int = perchCues.reduce(0) { $0 + $1.ticks }
    /// When each phrase pours, from the first open beak to the last, seconds after the answer.
    static let phrases: [(from: Float, to: Float)] = [
        (Float(songTick + 4) / 60, Float(songTick + 16) / 60),
        (Float(songTick + 20) / 60, Float(songTick + 30) / 60),
        (Float(songTick + 35) / 60, Float(songTick + 53) / 60),
    ]

    // The welcome's own cues, each a run that begins and ends on the perch unless it says not.

    /// The takeoff: it gathers, crouches, springs with its wings up, and the first stroke takes
    /// it off the twig at `leapTick`.
    static let takeoffCues: [Cue] = [
        (Pose.ready, 7), (Pose.crouch, 9), (Pose.spring, 3), (Pose.spring + 1, 4), (Pose.leapSmear, 1), (Pose.leap, 5),
    ]
    static let leapTick = 23
    /// Waiting on its twig, one after another. The third sings.
    static let waitCues: [[Cue]] = [
        [(Pose.perch, 46), (Pose.blink, 6), (Pose.perch, 34), (Pose.turn, 3), (Pose.facing, 58), (Pose.facingBlink, 6), (Pose.facing, 46), (Pose.turn, 3)],
        [(Pose.perch, 40), (Pose.flick, 7), (Pose.perch, 14), (Pose.flick, 6), (Pose.perch, 52)],
        [(Pose.sing, 4), (Pose.sing + 1, 2), (Pose.sing + 2, 3), (Pose.sing + 3, 9), (Pose.sing + 4, 4), (Pose.sing + 3, 5), (Pose.sing + 5, 3), (Pose.sing, 3)],
        [(Pose.perch, 62), (Pose.look, 76), (Pose.perch, 30), (Pose.blink, 6), (Pose.perch, 40)],
        [(Pose.turn, 3), (Pose.tilt, 54), (Pose.tiltBlink, 6), (Pose.tilt, 40), (Pose.turn, 3), (Pose.perch, 50)],
        [(Pose.shake, 2), (Pose.shake + 1, 3), (Pose.shake + 2, 3), (Pose.shake + 1, 3), (Pose.perch, 64), (Pose.blink, 6), (Pose.perch, 40)],
    ]
    /// Something is wrong: it looks at you, and keeps looking.
    static let watchCues: [[Cue]] = [
        [(Pose.turn, 3), (Pose.facing, 66), (Pose.facingBlink, 6), (Pose.facing, 50)],
        [(Pose.tilt, 70), (Pose.tiltBlink, 6), (Pose.tilt, 56)],
        [(Pose.facing, 48), (Pose.facingBlink, 5), (Pose.facing, 8), (Pose.facingBlink, 5), (Pose.facing, 70)],
    ]
    /// The song, phrase by phrase, then a breath. Each phrase: when it pours, its line, and how it runs.
    static let songCues: [[Cue]] = [
        [(Pose.sing, 3), (Pose.sing + 1, 2), (Pose.sing + 2, 3), (Pose.sing + 3, 5), (Pose.sing + 4, 2), (Pose.sing + 5, 2)],
        [(Pose.sing, 2), (Pose.sing + 1, 2), (Pose.sing + 2, 2), (Pose.sing + 3, 4), (Pose.sing + 4, 2), (Pose.sing + 5, 2)],
        [(Pose.sing, 3), (Pose.sing + 1, 2), (Pose.sing + 2, 3), (Pose.sing + 3, 4), (Pose.sing + 4, 2), (Pose.sing + 3, 3),
         (Pose.sing + 4, 2), (Pose.sing + 2, 2), (Pose.sing + 5, 2)],
        [(Pose.perch, 9), (Pose.blink, 5), (Pose.perch, 12)],
    ]
    /// The last note sung: its head tips toward you.
    static let sungCues: [Cue] = [(Pose.turn, 2), (Pose.tilt, 26), (Pose.tiltBlink, 6), (Pose.tilt, 30), (Pose.turn, 3), (Pose.perch, 20)]
    /// The ride up into the island: it leans into it, finds its balance, and once there shakes
    /// itself out and looks at you.
    static let rideCues: [Cue] = [
        (Pose.cock + 1, 3), (Pose.fold + 1, 4), (Pose.teeter + 1, 10), (Pose.teeter + 2, 8), (Pose.teeter, 8), (Pose.teeter + 2, 6),
        (Pose.fold, 4), (Pose.cock, 4), (Pose.cock + 2, 8),
    ]
    static let arriveCues: [Cue] = [
        (Pose.perch, 6), (Pose.shake, 2), (Pose.shake + 1, 3), (Pose.shake + 2, 3), (Pose.shake + 1, 3), (Pose.shake + 2, 3), (Pose.perch, 12),
        (Pose.turn, 3), (Pose.facing, 34), (Pose.facingBlink, 6), (Pose.facing, 40), (Pose.turn, 3),
    ]

    /// What the welcome asks of the bird. Nil in the island, where the turn alone drives it.
    var cues: WelcomeCues?
    /// Flying: the world is moving past it.
    var isUp: Bool { field[5] > 0 }

    private let columns: Int
    private let rows: Int
    /// What the shader reads (see the layout above). The ribbons are painted into it when it is
    /// read, once a frame however many steps ran.
    var field: [Float] {
        if dirty {
            paint()
            dirty = false
        }
        return storage
    }
    private var storage: [Float]
    private var dirty = true
    /// The curl of the air at each column, padded either side for ribbons just off the frame.
    private var curls: [Float]
    private let curlPad = 40
    private let curlColumns: Int

    /// Every ribbon point, `stride` floats each, ribbon after ribbon.
    private let points: UnsafeMutablePointer<Float>
    private var head = [Int](repeating: 0, count: ribbons)
    private var live = [Int](repeating: 0, count: ribbons)
    /// Where each ribbon is fed from, smoothed a little.
    private var source = [SIMD2<Float>](repeating: .zero, count: ribbons)
    private var feeding = [Bool](repeating: false, count: ribbons)
    /// One ribbon at a time, column by column: its center, age, heat, depth and twist summed over
    /// the points that fall in each column, then smoothed. `pad` columns spare either side.
    private let pad = 6
    private let lane: Int
    private let sumY: UnsafeMutablePointer<Float>
    private let sumA: UnsafeMutablePointer<Float>
    private let sumH: UnsafeMutablePointer<Float>
    private let sumW: UnsafeMutablePointer<Float>
    private let sumZ: UnsafeMutablePointer<Float>
    /// Each column's heat, for leaning the color steps across the ribbon.
    private let heatAt: UnsafeMutablePointer<Float>
    private let hits: UnsafeMutablePointer<Float>
    private let soft: UnsafeMutablePointer<Float>
    /// The cells painted last time, so only they need clearing.
    private let touched: UnsafeMutablePointer<Int32>
    private var touchedCount = 0
    private let painted: UnsafeMutablePointer<UInt8>
    /// The cells of the one line being drawn (`stroke`), and each cell's heat in it, 0 for none.
    private let inked: UnsafeMutablePointer<Int32>
    private let ink: UnsafeMutablePointer<Float>

    // The performance: one act at a time.
    enum Act {
        case fly, bound, glance, peek, flutter, dip
        case burst, roll, swoop, thread
        case land
        /// The welcome's: on the twig, and off it.
        case perch, takeoff
        /// A step's act, the big ones.
        var isBeat: Bool { self == .burst || self == .roll || self == .swoop || self == .thread }
    }
    private var act = Act.fly
    /// When the act began, and how long it runs.
    private var actAt: Float = 0
    private var actLength: Float = .infinity
    private var lastSmall = Act.fly
    private var smallCount = 0
    private var nextSmall: Float = 1.45
    private var beatCount = 0
    private var lastBeat = Act.fly
    /// A swoop put off because it was already low, for the next step.
    private var owed = false
    private var dips = 0, weaves = 0
    /// Where the plants an act goes under and over stand: their middles, in the world.
    private var gates = SIMD2<Double>(0, 0)
    private var waiting = false
    /// Whether the step's hard downstroke has come yet in this act.
    private var released = false
    /// Fast enough, as the act began, to keep it short.
    private var brisk = false
    /// One hard wingbeat: when its raised wings opened (below 0: none), whether
    /// they have come down yet, whether the act has had its beat, and the frame it shows now.
    private var heaveAt: Float = -1
    private var struck = false
    private var heaved = false
    private var heaving: Int?
    /// When the last hard beat was asked for, and when its wings came down.
    private var heaveFrom: Float = 0
    private var struckAt: Float = 0
    /// How far into the act its hard downstroke came.
    private var releasedAt: Float = 0
    /// What the act asks of the flight this step: how far down and ahead of its place, how
    /// quickly it goes there, how much quicker the wings beat, and a frame with its wings shut.
    private var lift: Float = 0
    private var reach: Float = 0
    private var follow: Float = 4
    private var hurry: Float = 1
    private var shut: Int?
    private var shutFrame = Pose.tuck
    private var shutSince: Float = -1
    enum Gaze { case plain, us, usBlink, down, open, neck }
    private var gaze = Gaze.plain
    private var drawnGaze = Gaze.plain
    private var stretched = false

    // The flight.
    private var clock: Float = 0
    private var speed: Float = 0
    private var warm: Float = 0
    private var scroll: Double = 0
    private var whole: Int = 0
    private var phase: Float = 0.3
    private var beats = 0
    private var lastBound = 0
    private var burst: Float = 0
    private var fanLeft: Float = 0
    /// Whether this step's fan has its lower ribbon: only with room for it over the bottom edge.
    private var fanLow = false
    private var flash: Float = 0
    private var steps: Float = 0
    private var pos = SIMD2<Float>(-14, 0)
    private var shown = SIMD2<Float>(-14, 0)
    private var climb: Float = 0
    private var rising: Float = 0
    /// The weave up and down it means to fly, before the frame's limits.
    private var wander: Float = 0
    private var drift: Float = 0
    /// The pitch and roll wanted (0, 1, 2; 1 is level), and the ones drawn. The drawn ones
    /// change only as the wingbeat moves to its next frame, so a turn never pops on its own.
    private var pitch = 1, roll = 1
    private var drawnPitch = 1, drawnRoll = 1
    private var beatPose = -1
    private var cadence = 1
    private var frame = 40
    private var frameAt: Float = -1
    private var bob: Float = 0
    private var thin: Float = 0
    /// How far the wings are shut, eased: the ribbons draw together behind it.
    private var gathered: Float = 0
    private var twisted: Float = -100

    // The landing.
    private var landFrom = SIMD2<Float>.zero
    private var landScroll: Double = 0
    private var landSpeed: Float = 0
    /// Frames still to play of a roll the answer came in the middle of.
    private var leaving = 0
    private var leavingBack = false
    private var leavingLeft: Float = 0
    private var give: Float = 0
    private var shaken = false
    private var sung = 0
    /// The wash: the air the bird was dragging catches it up as it brakes and carries the ribbons
    /// on past it. How far the air has gone on its own, and how far round the bird it has got.
    private var air: Double = 0
    private var washing = false
    private var washed: Float = 0
    private var washAt: Float = 0
    /// How far it had got when the last of each wing's ribbon went by, and at what height.
    private var washEnd = SIMD2<Float>(0, 0)
    private var washJoin = SIMD2<Float>(0, 0)
    /// How far ahead of the twig the bird still is: the wash goes round the bird, not the twig.
    private var washShift = 0
    /// Lines the ribbons follow, a point every art pixel: the wash round the bird, the wash on
    /// past it, and the song's three phrases.
    private let around: [SIMD2<Float>]
    private let past: [SIMD2<Float>]
    private let songs: [[SIMD2<Float>]]

    private var wood = PixelWrenWood()

    // The welcome.
    /// When the landing began: `actAt`, kept once the act has moved on to the perch.
    private var landAt: Float = 0
    /// When it last left its twig.
    private var aloftAt: Float = 0
    /// The run of cues it plays on the perch, when it began, and how many of each kind have played.
    private var script: [Cue] = []
    private var scriptAt: Float = 0
    private var waited = 0, sangPhrases = 0, watched = 0
    private var mood = Mood.waiting
    private enum Mood { case waiting, singing, sung, watching, riding, arriving }
    /// Phrases still in the air: the line, when it pours from and to on the clock, and how it runs.
    private struct Voice { var line: Int, from: Float, to: Float, fast: Float, wide: Float, cool: Float, haste: Float }
    private var voices: [Voice] = []
    /// How much its song lights the wood, eased.
    private var songLight: Float = 0
    /// The light on the wood while it sits: none before the first flight.
    private var lamp: Float = 0
    /// Where the twig it took off from stood in the world.
    private var leftScroll: Double = 0
    private var leavingTwig = false

    // The message bar (TalkSimulation): the near wing's ribbon is your voice.
    var talk: TalkCues?
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Art pixels a second, always the same, so a word is as long whenever you say it.
    private static let talkingSpeed: Float = 84
    /// How far the voice reaches over and under its middle at its loudest, art pixels.
    private static let voiceReach: Float = 15
    /// The clear rows it leaves at the bar's foot.
    private static let voiceFoot = 4
    /// The voice eased up and down, for the light it throws on the wood.
    private var warmth: Float = 0
    /// Since it was told to leave, and how fast it goes.
    private var going: Float = 0

    /// On its twig from the start, for the welcome.
    convenience init(perchedIn size: SIMD2<Float>) {
        self.init(size: size)
        cues = WelcomeCues()
        act = .perch
        frame = Pose.perch
        pos = perchBody
        shown = pos
        landScroll = scroll - Double(twigFrom)
        wood.closed = scroll
        plantByTwig()
        write(calm: 1, twig: SIMD2(twigX, perchAt.y))
    }

    /// The fiddleheads beside the twig, out of the light until something lights them.
    private func plantByTwig() {
        wood.perchPlant = SIMD3(Double(PixelWrenWood.Plants.fiddleheads + 1), scroll + Double(twigX + 58), Double(rows) - 28)
    }

    /// In the message bar, flying in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: size, columns: 640, floats: 65536)
        talk = TalkCues()
        wood.reaches(70, tail: 130)
    }

    convenience init(size: SIMD2<Float>) { self.init(size: size, columns: 304, floats: 16384) }

    /// `most` columns, and as many rows as `floats` numbers have room for.
    private init(size: SIMD2<Float>, columns most: Int, floats: Int) {
        columns = min(max(Int((size.x / Self.art).rounded(.up)), 8), most)
        // The field is at most 16384 floats, so a bigger frame than the island's gives up rows.
        rows = min(max(Int((size.y / Self.art).rounded(.up)), 8), (floats - Self.header) / columns)
        let n = Self.ribbons * Self.capacity * Self.stride
        points = .allocate(capacity: n)
        points.initialize(repeating: 0, count: n)
        lane = columns + 2 * pad
        sumY = .allocate(capacity: lane)
        sumA = .allocate(capacity: lane)
        sumH = .allocate(capacity: lane)
        sumW = .allocate(capacity: lane)
        sumZ = .allocate(capacity: lane)
        heatAt = .allocate(capacity: lane)
        hits = .allocate(capacity: lane)
        soft = .allocate(capacity: lane)
        for p in [sumY, sumA, sumH, sumW, sumZ, heatAt, hits, soft] { p.initialize(repeating: 0, count: lane) }
        touched = .allocate(capacity: columns * rows)
        painted = .allocate(capacity: columns * rows)
        painted.initialize(repeating: 0, count: columns * rows)
        inked = .allocate(capacity: columns * rows)
        ink = .allocate(capacity: columns * rows)
        ink.initialize(repeating: 0, count: columns * rows)
        storage = [Float](repeating: 0, count: Self.header + columns * rows)
        curlColumns = columns + 80
        curls = [Float](repeating: 0, count: columns + 80)
        let body = SIMD2((Float(columns) * 0.45).rounded(), Float(rows) - 9 - Self.feet)
        (around, past, songs) = Self.lines(body: body)
        pos = SIMD2(-14, home.y)
        shown = pos
        write(calm: 0, twig: SIMD2(-1000, 0))
    }

    deinit {
        points.deallocate()
        for p in [sumY, sumA, sumH, sumW, sumZ, heatAt, hits, soft] { p.deallocate() }
        touched.deallocate()
        painted.deallocate()
        inked.deallocate()
        ink.deallocate()
    }

    // MARK: Where things sit

    /// Where the bird holds while flying, before the weave.
    private var home: SIMD2<Float> { SIMD2(Float(columns) * (talk == nil ? 0.46 : Self.talkingAt), Float(rows) - 19.5) }
    /// The twig's hold point, where the bird lands: low, a little left of the middle, so the song
    /// has the open side.
    private var perchAt: SIMD2<Float> { SIMD2((Float(columns) * 0.45).rounded(), Float(rows) - 9) }
    /// The frame in art pixels, and the column the twig is held at: what the welcome needs to lay
    /// its scene over the island's own.
    var cells: (columns: Int, rows: Int, perch: Int) { (columns, rows, Int(perchAt.x)) }
    static func cells(for size: SIMD2<Float>) -> (columns: Int, rows: Int, perch: Int) {
        let columns = Int((size.x / art).rounded(.up))
        return (columns, Int((size.y / art).rounded(.up)), Int((Float(columns) * 0.45).rounded()))
    }
    /// The bird's body center over the twig's hold point.
    private var perchBody: SIMD2<Float> { perchAt - SIMD2(0, Self.feet) }

    /// A line drawn from `start`, a point every art pixel, heading `angle` degrees (0 right, 90
    /// down) and turning by `turn` degrees a pixel.
    private static func line(_ start: SIMD2<Float>, _ angle: Float, _ count: Int, _ turn: (Float) -> Float) -> [SIMD2<Float>] {
        var p = start, a = angle
        var out = [p]
        out.reserveCapacity(count)
        for i in 1..<count {
            a += turn(Float(i))
            let r = a * Float.pi / 180
            p += SIMD2(cos(r), sin(r))
            out.append(p)
        }
        return out
    }

    private static func lines(body b: SIMD2<Float>) -> ([SIMD2<Float>], [SIMD2<Float>], [[SIMD2<Float>]]) {
        // Under the breast, up in front, back over the head, and in on itself behind the tail.
        var around: [SIMD2<Float>] = []
        var a: Float = 152
        while a > -235 {
            let u = (152 - a) / 387
            let r = SIMD2<Float>(23 - 8 * u, 12.5 - 4 * u)
            let q = a * Float.pi / 180
            around.append(SIMD2(b.x + 1, b.y - 4) + SIMD2(cos(q), sin(q)) * r)
            // A pixel further round.
            a -= 180 / Float.pi / simd_length(SIMD2(sin(q), cos(q)) * r)
        }
        // Behind the back and on ahead, over the twig, then up and round on itself.
        let past = line(b + SIMD2(-9, -7), 16, 100) { s in
            s < 26 ? -0.1 : s < 44 ? 0.3 : s < 54 ? -1.0 : -min(2.6 + (s - 54) * 0.26, 11)
        }
        let m = b + mouth
        // Up and over, curling down; out low, curling up; and the long one, right across.
        let songs = [
            line(m, -26, 78) { s in s < 38 ? 0.9 : min(3.6 + (s - 38) * 0.36, 17) },
            line(m, -6, 78) { s in s < 12 ? 2.6 : s < 32 ? -0.5 : -min(3.2 + (s - 32) * 0.34, 17) },
            line(m, -24, 104) { s in s < 20 ? 2.5 : s < 42 ? -2.2 : s < 50 ? 0.8 : min(3.0 + (s - 50) * 0.24, 17) },
        ]
        return (around, past, songs)
    }

    // MARK: Stepping

    /// One step of `dt` seconds. `life` is the turn as it stood at this step's own moment, so a new
    /// step of the turn shows on the step it came in.
    func step(dt: Float, life: IslandLife) {
        clock += dt
        let staged = cues != nil
        let grounded = act == .perch || act == .takeoff
        let open = staged ? (grounded ? 0 : min(clock - aloftAt, 1000)) : min(life.open, 1000)
        let answered = cues.map { !$0.flying && open > 0.8 } ?? (life.landed >= 0)
        burst = max(burst - dt * 1.6, 0)
        flash = max(flash - dt * 2.4, 0)
        fanLeft = max(fanLeft - dt, 0)

        // A new step asks for a big act; the answer for the landing.
        if life.steps > steps {
            steps = life.steps
            waiting = true
        }
        if grounded {
            sit()
        } else {
            if answered && act != .land { beginLanding() }
            if act != .land { choose(open: open) }
        }

        // How fast the world goes: up with the time spent thinking, near its top by ten seconds
        // and no higher after, with a step's burst on top.
        warm = 1 - exp(-open / 4.5)
        let sitting = act == .perch || act == .takeoff
        let landing = act == .land || sitting
        if sitting {
            speed = 0
        } else if landing {
            carryToTwig(dt: dt)
        } else {
            let later = 1 + 0.08 * min(steps, 5)
            var cruise = 46 + 78 * warm
            cruise += 40 * min(burst, 1) * later
            cruise = min(cruise, 200)
            // The opening: the world starts from still as the bird bursts in.
            cruise *= staged ? smooth(-0.3, 0.5, open) : smooth(0, 0.9, open)
            if talk != nil { cruise = Self.talkingSpeed }
            speed += (cruise - speed) * (1 - exp(-dt * (talk == nil ? 5 : 12)))
            scroll += Double(speed * dt)
        }
        shiftWorld()

        lift = 0; reach = 0; follow = 4; hurry = 1; shut = nil; gaze = .plain
        if !landing { perform() }

        // The wingbeat: quicker with the speed, never past a hard cap.
        var rate = 3.4 + 3.4 * warm
        rate += 3.0 * min(burst, 1)
        rate = min(rate * hurry, 9.5)
        if open < 1.2 { rate = max(rate, 7.5 * (1 - 0.4 * open / 1.2)) }
        if shut == nil && heaving == nil && !landing { beat(dt: dt, rate: rate) }

        let before = pos
        if !landing { fly(dt: dt, open: open) }
        lean(dt: dt, open: open, before: before)

        if sitting { chooseSittingFrame() } else if landing { chooseLandingFrame() } else { chooseFrame() }
        place()
        feed(dt: dt, open: open)
        move(dt: dt)

        let since = clock - landAt
        var lit = smooth(0.05, 0.7, open)
        var light = shown
        if staged { sing(dt: dt) }
        if sitting {
            lit = lamp + 0.3 * songLight + (lamp > 0 ? 0 : 0.35 * songLight)
            light += SIMD2(34, -2) * songLight
        } else if landing {
            lit = 1 - 0.3 * smooth(0.4, 1.0, since)
            // The song lights what it reaches.
            let singing = songGlow(since)
            lit += 0.3 * singing
            light += SIMD2(34, -2) * singing
        }
        // The voice lights the trees it goes by.
        if talk != nil { lit *= 0.75 + 0.6 * warmth }
        wood.low = max(shown.y - home.y - 1, 0.8 * lift, 0)
        wood.step(dt: dt, bird: shown, light: light, speed: landing ? max(speed, 0) : speed, lit: lit, scroll: scroll, columns: columns, rows: rows)
        storage[17] = sitting ? 0 : landing ? 1 - smooth(0.55, 1.05, since) : staged ? smooth(0, 0.6, open) : 1

        write(calm: sitting ? 1 : landing ? smooth(0.6, 1, since) : 0, twig: landing ? SIMD2(twigX, perchAt.y) : SIMD2(-1000, 0))
    }

    /// The ribbons move with the world, a whole art pixel at a time, and with the air as it
    /// catches the bird up.
    private func shiftWorld() {
        let next = Int((scroll - air).rounded(.down))
        let moved = next - whole
        whole = next
        guard moved != 0 else { return }
        let m = Float(moved)
        for r in 0..<Self.ribbons where live[r] > 0 {
            let base = r * Self.capacity * Self.stride
            for j in 0..<Self.capacity { points[base + j * Self.stride] -= m }
        }
    }

    // MARK: On the twig, in the welcome

    /// Picks what it does on its twig: a run of cues plays out, except that a held perch gives way
    /// at once to whatever is asked for.
    private func sit() {
        guard let cues else { return }
        let t = clock - scriptAt
        if act == .takeoff {
            if t >= Float(Self.leapTick) / 60 { leave() }
            return
        }
        let want: Mood = cues.riding ? .riding : cues.flying ? .waiting : cues.watching ? .watching : cues.singing ? .singing : .waiting
        let over = t >= Self.length(script)
        // Mid note or mid shake it finishes first. Sitting still, or looking at you, it answers at once.
        let toward = (Pose.facing...Pose.tiltBlink).contains(frame)
        let still = toward || frame == Pose.perch || frame == Pose.blink || frame == Pose.look
        let asked = cues.flying || (want != mood && want != .waiting && mood != .arriving && !(want == .riding && mood == .riding))
        guard over || (still && asked) else { return }
        // Its head comes round before it does anything else.
        scriptAt = clock + (toward && want != .watching ? 0.05 : 0)
        if cues.flying {
            play(.takeoff, for: .infinity)
            script = Self.takeoffCues
            return
        }
        switch want {
        case .riding:
            script = mood == .riding || mood == .arriving ? (mood == .riding ? Self.arriveCues : Self.waitCues[1]) : Self.rideCues
            mood = mood == .riding || mood == .arriving ? .arriving : .riding
        case .watching:
            script = Self.watchCues[mood == .watching ? 1 + watched % 2 : 0]
            if mood == .watching { watched += 1 }
            mood = .watching
        case .singing:
            script = Self.songCues[sangPhrases % Self.songCues.count]
            pourPhrase(sangPhrases % Self.songCues.count)
            sangPhrases += 1
            mood = .singing
        default:
            if mood == .singing {
                script = Self.sungCues
                mood = .sung
                return
            }
            script = mood == .watching ? [(Pose.turn, 3), (Pose.perch, 20)] : Self.waitCues[waited % Self.waitCues.count]
            if mood != .watching {
                if waited % Self.waitCues.count == 2 {
                    let from = scriptAt + 6 / 60
                    voices.append(Voice(line: 0, from: from, to: from + 0.36, fast: 105, wide: 0.8, cool: 1.35, haste: 1.2))
                }
                waited += 1
            }
            mood = .waiting
        }
    }

    /// Phrase `n` of the song, as the landing sings it.
    private func pourPhrase(_ n: Int) {
        guard n < 3 else { return }
        let (after, length): (Float, Float) = n == 0 ? (4, 12) : n == 1 ? (3, 10) : (4, 18)
        let from = scriptAt + after / 60
        voices.append(Voice(line: n, from: from, to: from + length / 60, fast: n == 0 ? 150 : n == 1 ? 180 : 190,
                            wide: 1.1, cool: n == 2 ? 1.35 : 1.1, haste: n == 0 ? 0.9 : n == 1 ? 2 : 1.2))
    }

    /// The song's light and flash, and the phrases that have run out let go.
    private func sing(dt: Float) {
        voices.removeAll { clock - $0.to > 1.6 }
        var sounding = false
        for v in voices {
            if clock >= v.from && clock - dt < v.from { flash = 0.7 }
            if clock >= v.from && clock < v.to + 0.25 { sounding = true }
        }
        songLight += ((sounding ? 1 : 0) - songLight) * (1 - exp(-dt * 7))
        if act == .land || act == .perch { lamp += ((aloftAt > 0 ? 0.7 : 0) - lamp) * (1 - exp(-dt * 6)) }
    }

    /// Off the twig: the world starts to move, and all the last landing left behind is put away.
    private func leave() {
        aloftAt = clock
        leavingTwig = true
        leftScroll = landScroll
        washing = false
        washed = 0
        washAt = 0
        washEnd = .zero
        washJoin = .zero
        air = 0
        whole = Int(scroll.rounded(.down))
        for r in 0..<Self.ribbons {
            live[r] = 0
            feeding[r] = false
        }
        shaken = false
        sung = 0
        give = 0
        steps = 0
        waiting = false
        nextSmall = clock + 2.4
        lastBound = beats
        wood.reopen(scroll: scroll, columns: columns)
        // The first stroke of the way up is already down.
        phase = 0.5
        beatPose = -1
        climb = 0
        rising = 0
        burst = 0.8
        pos += SIMD2(2, -6)
        play(.flutter, for: 0.55)
        frame = Pose.leap
        frameAt = clock
    }

    private func chooseSittingFrame() {
        let t = clock - scriptAt
        // Its head on the way round.
        if t < 0 { return show(Pose.turn) }
        show(Self.cue(script, at: t))
        if act == .takeoff {
            // The twig dips under the crouch and springs back as it goes.
            let n = Int(t * 60)
            give = n < 7 ? 0 : n < 16 ? 1 : n < 19 ? 2 : n < 22 ? 0 : -1
            // The feet are on the twig in these frames, wherever it is.
            bob = n < 19 ? give : 0
        } else {
            if mood == .riding {
                let n = Int(t * 60)
                give = n < 7 ? 0 : n < 14 ? 1 : n < 22 ? 0 : n < 29 ? -1 : n < 34 ? 0 : n < 40 ? 1 : 0
            } else {
                give = voices.contains { clock >= $0.from && clock < $0.from + 0.05 } ? 1 : 0
            }
            bob = give
        }
    }

    // MARK: The performance

    private func play(_ next: Act, for length: Float) {
        act = next
        actAt = clock
        actLength = length
        released = false
        heaved = false
        brisk = quick
    }

    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }

    private static func length(_ cues: [Cue]) -> Float {
        var n = 0
        for c in cues { n += c.ticks }
        return Float(n) / 60
    }

    /// The frame a run of cues shows `t` seconds in; its last one after the end.
    private static func cue(_ cues: [Cue], at t: Float) -> Int {
        var left = Int(t * 60 + 0.01)
        for c in cues {
            if left < c.ticks { return c.frame }
            left -= c.ticks
        }
        return cues[cues.count - 1].frame
    }

    /// Ends an act that has run its length and picks the next: a step's big one as soon as it is
    /// asked for, a small one now and then, flying in between.
    private func choose(open: Float) {
        if act != .fly && clock - actAt >= actLength {
            // Small acts come a little apart, never on a clock the eye can find.
            if act != .bound { nextSmall = clock + 0.7 + 0.007 * Float(Self.hash(smallCount, 3) % 100) }
            // Out of anything with its wings shut it beats a good while before it shuts them again.
            if act != .glance && act != .peek && act != .flutter { lastBound = beats }
            play(.fly, for: .infinity)
        }
        // A look over at us, or down, has time to read before a step cuts in.
        let looking = (act == .glance || act == .peek) && clock - actAt < 0.3
        if waiting && !act.isBeat && !looking && open > 0.9 {
            waiting = false
            beginBeat()
            return
        }
        guard act == .fly, open > 1.4, !waiting else { return }
        if clock >= nextSmall {
            beginSmall(open: open)
        } else if open > 3 && beats - lastBound >= (warm < 0.6 ? 6 : 10) && nextSmall - clock > 0.45 && burst < 0.3 {
            play(.bound, for: Self.length(quick ? Self.quickBoundCues : Self.boundCues))
        }
    }

    /// Fast enough that it means it: shorter bounds, the neck out.
    private var quick: Bool { warm > 0.62 }

    private static let order: [Act] = [.roll, .swoop, .thread, .burst]
    private static let rounds = [1, 0, 3, 2, 0, 2, 1, 3, 2, 1, 0, 3]
    private static let early: [Act] = [.glance, .flutter, .dip, .peek]
    private static let later: [Act] = [.peek, .dip, .glance, .flutter]
    /// What it weaves over, and under, and what it dips under.
    private static let overs = [PixelWrenWood.Plants.bluebells, PixelWrenWood.Plants.fern, PixelWrenWood.Plants.bramble]
    private static let unders = [PixelWrenWood.Plants.branch, PixelWrenWood.Plants.oak, PixelWrenWood.Plants.catkins]
    private static let ducks = [PixelWrenWood.Plants.oak, PixelWrenWood.Plants.catkins, PixelWrenWood.Plants.branch]

    /// A step's act. The first four go in a set order; after that any but the last one.
    private func beginBeat() {
        var next = Act.swoop
        if owed {
            owed = false
        } else {
            let n = beatCount
            beatCount += 1
            // After the first round, each round of four goes in its own order.
            let turn = Self.hash(n / 4, 11) % 3
            next = Self.order[n < 4 ? n : Self.rounds[turn * 4 + n % 4]]
            // Already down in a dip it has no height to swoop from: it bursts up, and swoops next time.
            if next == .swoop && act == .dip && pos.y > home.y + 3 {
                owed = true
                next = .burst
            }
        }
        if next == lastBeat { next = next == .roll ? .burst : .roll }
        // A weave needs the speed to reach the plants while the step is still news.
        if next == .thread && (speed < 80 || !setWeave()) { next = lastBeat == .burst ? .roll : .burst }
        lastBeat = next
        switch next {
        case .roll: play(.roll, for: Self.length(Self.rollCues))
        case .swoop: play(.swoop, for: 1.0)
        case .thread: play(.thread, for: 2.4)
        default: play(.burst, for: 0.5)
        }
    }

    /// Where a plant asked for may come up: its left side this far ahead of the bird, past the
    /// reach of its light, so it is never seen to appear.
    private let ahead: Float = 68

    /// Stands a plant to go over and hangs one to go under, out ahead in the dark.
    private func setWeave() -> Bool {
        let over = wood.fresh(Self.overs, weaves)
        guard let first = wood.ask(over, at: scroll + Double(shown.x + ahead), top: 43, scroll: scroll) else { return false }
        let under = wood.fresh(Self.unders, weaves)
        let gap = Double(max(speed * 0.5, 56)) - Double(PixelWrenWood.wide(under)) / 2
        guard let second = wood.ask(under, at: first + gap, top: 27, scroll: scroll) else { return false }
        gates = SIMD2(first, second)
        weaves += 1
        return true
    }

    private func beginSmall(open: Float) {
        let list = open < 7 ? Self.early : Self.later
        var next = list[smallCount % list.count]
        if next == lastSmall { next = list[(smallCount + 1) % list.count] }
        smallCount += 1
        if next == .dip {
            let plant = wood.fresh(Self.ducks, dips)
            if speed >= 55, let at = wood.ask(plant, at: scroll + Double(shown.x + ahead), top: 26, scroll: scroll) {
                gates.x = at
                dips += 1
            } else {
                next = lastSmall == .flutter ? .glance : .flutter
            }
        }
        lastSmall = next
        switch next {
        case .glance:
            play(.glance, for: 0.55)
        case .peek:
            // A leaf comes up out of the dark; it looks down as the leaf goes under.
            wood.drop(at: shown + SIMD2(66, 6))
            play(.peek, for: 72 / max(speed, 50))
        case .flutter:
            play(.flutter, for: 0.55)
        default:
            play(.dip, for: 2.4)
        }
    }

    /// The hard downstroke a step lands on: a burst of speed, a flash, the fan. The leaves it
    /// shakes loose come out from behind the bird, into its wake.
    private func release(fan: Bool = true, leaves: Bool = true) {
        released = true
        burst = min(burst + 1, 1.4)
        flash = 1
        if fan {
            fanLeft = 0.38
            fanLow = shown.y < Float(rows) - 18
        }
        if leaves {
            wood.drop(at: shown + SIMD2(-3, -4))
            wood.drop(at: shown + SIMD2(1, 1))
        }
    }

    /// How far the middle of a plant asked for is from the bird, art pixels.
    private func gate(_ at: Double) -> Float { Float(at - scroll) - shown.x }

    /// Asks for one hard wingbeat: wings up, then down when there is room for them over the
    /// bottom edge. `perform` plays it.
    private func heave() {
        guard !heaved else { return }
        heaved = true
        struck = false
        heaveAt = clock
        heaveFrom = clock
    }

    /// How low a duck keeps it: `depth` until the hard beat, then quickly up and a little over.
    private func thrown(_ depth: Float) -> Float {
        guard heaved else { return depth }
        guard struck else { return depth * (1 - smooth(0, 0.14, clock - heaveFrom)) }
        return -3.5 * smooth(0, 0.12, clock - struckAt) * (1 - smooth(0.12, 0.4, clock - struckAt))
    }

    /// The hard beat's frame now. The wings wait raised until they have room to come down;
    /// `strike` is called as they do.
    private func stroke(_ strike: () -> Void) {
        heaving = nil
        guard heaveAt >= 0 else { return }
        if !struck {
            heaving = 0
            phase = 0.02
            if clock - heaveAt > 0.045 && pos.y <= Float(rows) - 13.6 {
                struck = true
                heaveAt = clock
                struckAt = clock
                strike()
            }
        }
        if struck {
            let n = Int((clock - heaveAt) * 60 + 0.01)
            switch n {
            case 0: heaving = Pose.smearDown
            case 1...3: heaving = 3
            case 4...7: heaving = 4
            case 8...9: heaving = 5
            default:
                heaveAt = -1
                beatPose = -1
            }
            phase = min(0.14 + 0.05 * Float(n), 0.64)
        }
        // Nose up while it climbs.
        if let k = heaving { heaving = (stretched ? Pose.neck + 20 : 50) + k }
    }

    /// Asks this step's flight for what the act wants.
    private func perform() {
        let t = clock - actAt
        let u = min(t / max(actLength, 0.01), 1)
        let bell = { (d: Float, w: Float) -> Float in exp(-(d / w) * (d / w)) }
        reach = 11 * min(burst, 1)
        // The neck goes out with the speed.
        if stretched { if speed < 98 && burst < 0.1 { stretched = false } }
        else if speed > 108 || (burst > 0.35 && clock > 1.5) { stretched = true }
        if stretched { gaze = .neck }
        heaving = nil
        switch act {
        case .fly, .land, .perch, .takeoff:
            break
        case .bound:
            follow = 20
            lift = -3 * sin(Float.pi * u)
            shut = Self.cue(brisk ? Self.quickBoundCues : Self.boundCues, at: t)
        case .glance:
            // It looks over without breaking its beat, and blinks.
            gaze = t > 0.24 && t < 0.35 ? .usBlink : .us
        case .peek:
            if t > actLength - 0.5 {
                gaze = .down
                lift = 2 * sin(Float.pi * (t - actLength + 0.5) * 2)
            }
        case .flutter:
            follow = 9
            hurry = 1.75
            lift = -5 * sin(Float.pi * min(u * 1.2, 1))
            gaze = t > 0.1 && t < 0.42 ? .open : .plain
        case .dip:
            // It beats on until the branch is nearly here, ducks, and one hard beat brings it up.
            follow = 22
            let g = gate(gates.x), w = max(speed * 0.16, 14)
            if g < -0.45 * w { heave() }
            lift = thrown(9.5 * bell(g, w))
            stroke { burst = max(burst, 0.3) }
            if !struck || !heaved { glideThrough() }
            if g < -2.4 * w && heaving == nil { actLength = t }
        case .burst:
            follow = 12
            if t < 0.12 {
                shut = t < 0.05 ? Pose.shutUp : Pose.tuck
                reach -= 5
                lift = 1.5
            } else if !released {
                release()
                phase = 0.02
                beatPose = -1
            }
        case .roll:
            follow = 16
            shut = Self.cue(Self.rollCues, at: t)
            let start = Float(Self.gather) / 60
            if t < start { lift = 2; reach -= 4 } else {
                if !released { release(fan: false) }
                lift = -2.5 * sin(Float.pi * (t - start) / (actLength - start))
                twisted = clock
            }
        case .swoop:
            follow = 24
            // Down, along the bottom, and one hard beat throws it up over the top.
            if !released {
                if t > 0.38 { heave() }
                lift = thrown(8.5 * smooth(0, 0.34, t))
            } else {
                let v = t - releasedAt
                lift = 3 - 12.5 * smooth(0, 0.2, v)
                if v > 0.24 { lift = -9.5 * (1 - smooth(0.24, 0.46, v)) }
                actLength = releasedAt + 0.46
            }
            reach += 7 * smooth(0.2, 0.45, t) * (1 - smooth(0.7, 1, t))
            stroke { release(); releasedAt = t }
            glideThrough()
        case .thread:
            // The step's burst at once, then over the first and under the second.
            follow = 24
            let a = gate(gates.x), b = gate(gates.y), w = max(speed * 0.13, 13)
            if t < 0.1 {
                shut = t < 0.05 ? Pose.shutUp : Pose.tuck
                reach -= 5
                lift = 1.5
            } else if !released {
                release()
                phase = 0.02
                beatPose = -1
            } else {
                if b < -0.45 * w { heave() }
                lift = thrown(-9.5 * bell(a, w) + 9.5 * bell(b, w))
                stroke {
                    flash = max(flash, 0.7)
                    burst = max(burst, 0.5)
                    wood.drop(at: shown + SIMD2(-3, -4))
                }
                if !struck || !heaved { glideThrough() }
                if b < -2.4 * w && heaving == nil { actLength = t }
            }
        }
        // It eases out of whatever it was doing when a step cut in.
        follow = 4 + (follow - 4) * smooth(-0.02, 0.16, t)
    }

    /// Wings shut wherever the act takes it out of a wingbeat's room, nose along the path.
    private func glideThrough() {
        guard heaving == nil, abs(lift) > 3 || abs(rising) > 34 else { return }
        let nose = rising > 24 ? Pose.shutDown : rising < -24 ? Pose.shutUp : (quick || burst > 0.2) ? Pose.shutNeck : Pose.tuck
        if nose != shutFrame && clock - shutSince > 0.045 {
            shutFrame = nose
            shutSince = clock
        }
        shut = shutFrame
    }

    // MARK: Flying

    private func beat(dt: Float, rate: Float) {
        phase += dt * rate
        if phase >= 1 {
            phase -= 1
            beats += 1
        }
        // How finely the beat is drawn changes only between beats.
        if phase < dt * rate * 1.01 || beatPose < 0 { cadence = rate > 7.4 ? 3 : rate > 5.4 ? 2 : rate > 3.7 ? 1 : 0 }
    }

    /// Where the bird is.
    private func fly(dt: Float, open: Float) {
        let wandered = wander
        var target = home
        target.x += (9 * sin(0.37 * clock + 0.4) + 5 * sin(0.83 * clock + 2.1))
        wander = 0.8 * (3.0 * sin(0.53 * clock + 1.0) + 1.8 * sin(1.31 * clock) + 0.6 * sin(2.7 * clock + 0.5))
        // The opening: in from the left, fast, easing into place.
        target.x += reach
        if let talk {
            flyThroughBar(dt: dt, open: open, across: target.x - home.x, leaving: talk.leaving)
            target.x = pos.x
        }
        let entering = open < 1.3 && cues == nil && talk == nil
        if entering {
            let u = smooth(0, 1.3, open)
            target.x = -14 + (target.x + 14) * (1 - pow(1 - u, 3))
        }
        // Kept between the island's shadow and the bottom edge, with room for the wings, eased in
        // toward the limits so it never sticks flat against one. A bank's wings reach furthest;
        // level it may ride a little higher and lower.
        let floor = Float(rows)
        let banked = roll != 1
        let lo = floor - (banked ? 21 : 22.5), hi = floor - (banked ? 18 : 16.5)
        let mid = (lo + hi) / 2, half = max((hi - lo) / 2, 1)
        target.y = mid + half * tanh((target.y + wander - mid) / half)
        // An act may take it further, wings shut.
        target.y = clamp(target.y + lift, floor - 29, floor - 8)
        if talk == nil { target.x = clamp(target.x, -24, Float(columns) - 18) }
        let k = entering ? 14 : follow
        let was = pos.y
        pos.x += (target.x - pos.x) * (1 - exp(-dt * (entering ? 14 : 4 + 0.15 * follow)))
        pos.y += (target.y - pos.y) * (1 - exp(-dt * k))
        if dt > 0 {
            rising += ((pos.y - was) / dt - rising) * (1 - exp(-dt * 30))
            climb += ((wander - wandered) / dt - climb) * (1 - exp(-dt * 6))
        }
        if open < 1.4 { climb = 0 }
    }

    /// In the message bar: in from the left as the bar opens, a place to hold, and off to the right
    /// when the talking is over.
    private func flyThroughBar(dt: Float, open: Float, across: Float, leaving: Bool) {
        if leaving {
            going += dt
            pos.x += (90 + 1500 * going) * dt
            return
        }
        let u = min(open / 0.85, 1)
        let into = 1 - pow(1 - u, 3)
        let to = home.x + across * 0.6 * smooth(0.6, 2, open)
        pos.x = u < 1 ? -14 + (to + 14) * into : pos.x + (to - pos.x) * (1 - exp(-dt * 4))
    }

    /// Climbing or sinking tips the body, and it banks as it weaves. The frame is low, so it
    /// follows the climb it means to make, before the limits flatten it. Each has a little hold
    /// so it never flickers between two.
    private func lean(dt: Float, open: Float, before: SIMD2<Float>) {
        if dt > 0 { drift += ((pos.x - before.x) / dt - drift) * (1 - exp(-dt * 6)) }
        if pitch == 1 {
            if climb < -2.6 { pitch = 2 } else if climb > 2.6 { pitch = 0 }
        } else if abs(climb) < 1.4 {
            pitch = 1
        }
        // The back turned toward us one way, the belly the other. The turn is mostly its own slow
        // swing through the air, a little of it the sideways drift.
        var lean = 0.62 * sin(0.29 * clock + 1.7) + 0.38 * sin(0.71 * clock + 0.3) + 0.035 * drift
        // Only out of an act, and with room for the wings.
        if open < 1.4 || act == .land || (act != .fly && act != .burst) { lean = 0 }
        if roll == 1 {
            if abs(pos.y - (Float(rows) - 19.5)) < 1.6 {
                if lean > 0.55 { roll = 2 } else if lean < -0.55 { roll = 0 }
            }
        } else if abs(lean) < 0.22 {
            roll = 1
        }
    }

    // MARK: Drawing choices

    /// Wings shut in this frame, so it may go high and low.
    private var isShut: Bool { frame == Pose.tuck || (frame >= Pose.shutUp && frame < Pose.roll) }

    /// Shows a frame. Every pose holds two frames of the screen's sixty or more; only a smear
    /// passes in one.
    private func show(_ next: Int) {
        guard next != frame else { return }
        let k = frame < Pose.glide ? frame % 10 : frame >= Pose.us && frame < Pose.shutUp ? (frame - Pose.us) % 10 : 0
        let smear = k >= Pose.smearDown || frame == Pose.backSmear || frame == Pose.leapSmear
        guard smear || clock - frameAt > 0.0315 else { return }
        frame = next
        frameAt = clock
    }

    private func chooseFrame() {
        if let heaving {
            show(heaving)
        } else if let shut {
            show(shut)
        } else if isShut, pos.y > Float(rows) - 15.6 || pos.y < Float(rows) - 23.6 {
            // Not yet: no room to open its wings here.
            show(rising < 0 ? Pose.shutUp : Pose.tuck)
        } else {
            if isShut {
                // The wings open into the top of a downstroke.
                phase = 0.02
                beatPose = -1
            }
            show(flapFrame())
        }
        // The body lifts on the downstroke.
        bob = 0
        if frame < Pose.glide || (frame >= Pose.us && frame < Pose.shutUp) {
            let k = frame < Pose.glide ? frame % 10 : (frame - Pose.us) % 10
            if k == 3 || k == 4 || k == Pose.smearDown { bob = -1 }
        }
    }

    /// The beat's poses, each with its share of the beat in sixtieths: every pose holds two
    /// frames or more however fast it goes, and only a smear passes in one.
    private static let cadences: [[Cue]] = [
        [(0, 2), (1, 2), (2, 2), (3, 2), (4, 2), (5, 2), (6, 2), (7, 2)],
        [(0, 2), (Pose.smearDown, 1), (3, 2), (4, 2), (5, 2), (7, 2)],
        [(0, 2), (Pose.smearDown, 1), (3, 2), (4, 2), (Pose.smearUp, 1)],
        [(0, 2), (Pose.smearDown, 1), (4, 2), (Pose.smearUp, 1)],
    ]
    private static let cadenceTicks: [Float] = [16, 11, 8, 6]

    private func flapFrame() -> Int {
        let list = Self.cadences[cadence]
        var left = phase * Self.cadenceTicks[cadence]
        var k = list[0].frame
        for c in list {
            k = c.frame
            left -= Float(c.ticks)
            if left < 0 { break }
        }
        // A new pitch, roll or turn of the head waits for the wing's next pose.
        if k != beatPose {
            beatPose = k
            drawnPitch = pitch
            drawnRoll = roll
            drawnGaze = gaze
        }
        switch drawnGaze {
        case .us: return Pose.us + k
        case .usBlink: return Pose.usBlink + k
        case .down: return Pose.down + k
        case .open: return Pose.open + k
        case .neck where drawnRoll == 1: return Pose.neck + drawnPitch * 10 + k
        default: return (drawnRoll * 3 + drawnPitch) * 10 + k
        }
    }

    /// The bird on whole art pixels. It moves a pixel only once it is most of a pixel away, so
    /// slow drift never flickers between two.
    private func place() {
        let d = pos - shown
        if abs(d.x) > 0.7 { shown.x = pos.x.rounded() }
        if abs(d.y) > 0.7 { shown.y = pos.y.rounded() }
        guard act != .land, act != .perch, act != .takeoff else { return }
        // Beating, no frame reaches more than 16 below the body's center, or 13 when level: this
        // keeps a clear row under the lowest downstroke.
        // Wings raised for a hard beat reach only 6 below.
        if !isShut && heaving == nil { shown.y = min(shown.y, Float(rows) - (drawnRoll == 1 ? 15 : 18)) }
    }

    // MARK: The landing

    private func beginLanding() {
        // A roll finishes, or if it has only begun goes back the way it came.
        leavingLeft = 0
        if act == .roll, frame >= Pose.roll, frame < Pose.roll + 10 {
            let k = frame - Pose.roll
            leavingBack = k < 3
            leaving = leavingBack ? k : 9 - k
            leavingLeft = Float(leaving * 2) / 60
        }
        play(.land, for: .infinity)
        landAt = clock
        heaveAt = -1
        heaving = nil
        waiting = false
        landFrom = pos
        landScroll = scroll
        landSpeed = speed
        wood.closed = scroll
        plantByTwig()
    }

    /// How far the world travels while it lands: the twig starts with its tip just off the right
    /// edge and stops under the bird.
    private var twigFrom: Float { Float(columns) + 12 - perchAt.x }
    /// The twig's hold point now: it rides in with the world as the world brakes to a stop.
    private var twigX: Float { (perchAt.x + twigFrom - Float(scroll - landScroll)).rounded() }

    /// Brings the world to a stop with the twig under the bird, from whatever speed it had, and
    /// the bird down onto it.
    private func carryToTwig(dt: Float) {
        let t = clock - landAt
        let length = Float(Self.touchTick) / 60
        let u = min(t / length, 1)
        let before = scroll
        let run = min(landSpeed * length, 2.6 * twigFrom)
        scroll = landScroll + Double(twigFrom * u * u * (3 - 2 * u) + run * u * (1 - u) * (1 - u))
        speed = dt > 0 ? Float(scroll - before) / dt : 0

        // Up a little as it swings upright, hanging on its backbeats, then the last drop.
        let hang = perchBody.y - 4
        var p = perchBody
        p.x += (landFrom.x - perchBody.x) * (1 - smooth(0.05, 0.85, t))
        let level = perchBody.y - 3
        p.y = level + (hang - level) * smooth(0.22, 0.34, t)
        p.y += (landFrom.y - p.y) * (1 - smooth(0, 0.32, t))
        // Each backbeat holds it up; between them it sinks.
        if t > 0.42 && t < 0.92 { p.y += 1.3 * sin((t - 0.42) * 2 * Float.pi / 0.27) }
        p.y += (perchBody.y - p.y) * smooth(0.88, length - 0.01, t)
        pos = t >= length ? perchBody : p

        // The twig gives under it, springs back past level, and sways while it teeters.
        let s = Int((t - length) * 60)
        give = t < length ? 0 : s < 3 ? 1 : s < 8 ? 2 : s < 11 ? 1 : s < 14 ? 0 : s < 19 ? -1 : s < 22 ? 0 : s < 26 ? 1 : 0
        // It dips with the bird as each phrase of the song begins.
        for p in Self.phrases where t >= p.from && t < p.from + 0.05 { give = 1 }
        // Two leaves ride in on it, and the landing shakes them off.
        if !shaken { wood.carry(at: SIMD2(twigX, perchAt.y)) }
        if t >= length && !shaken {
            shaken = true
            wood.shake()
        }

        // Each phrase lights the bird's edge as it begins.
        if sung < Self.phrases.count && t >= Self.phrases[sung].from {
            sung += 1
            flash = 0.7
        }

        washShift = Int((shown.x - perchBody.x).rounded())
        // The air it was dragging catches it up.
        let start: Float = 0.26
        if t > start {
            let push = 185 * smooth(start, 0.46, t) * (1 - 0.6 * smooth(0.85, 1.3, t))
            let on = (speed + push) * smooth(start, 0.46, t)
            air += Double(on * dt)
            if on > speed {
                if !washing {
                    washing = true
                    washAt = t
                }
                washed += (on - speed) * dt
            }
        }
    }

    private func chooseLandingFrame() {
        let t = clock - landAt
        bob = give
        if t < leavingLeft {
            let k = Int(t * 30)
            let next = Pose.roll + (leavingBack ? leaving - 1 - k : 9 - leaving + 1 + k)
            show(min(max(next, Pose.roll), Pose.roll + 9))
            return
        }
        // In the welcome it has found its feet, and what it does next is up to the words.
        if cues != nil && t >= Float(Self.songTick) / 60 {
            act = .perch
            mood = .waiting
            script = [(Pose.cock + 2, 2)]
            scriptAt = clock
            return
        }
        if t < 3 {
            show(Self.cue(Self.landCues, at: t))
            return
        }
        // Held on: the quiet loop.
        let loop = Float(Self.perchTicks) / 60
        show(Self.cue(Self.perchCues, at: (t - 3).truncatingRemainder(dividingBy: loop)))
    }

    // MARK: The ribbons

    private func feed(dt: Float, open: Float) {
        let at = shown + SIMD2(0, bob)
        let landing = act == .land || act == .perch || act == .takeoff
        let since = clock - actAt
        let on = !washing && at.x > -30 && act != .perch && act != .takeoff
        // Longer as it speeds up.
        let life = (1.1 + 0.9 * min(warm, 1)) * (1 + 0.3 * min(burst, 1))
        // The opening ignites the ribbons, a step flares them.
        let ignite: Float = open < 1.0 ? 0.35 * (1 - open) : 0
        let h0 = 0.98 + ignite + 0.17 * min(burst, 1)
        // The opening starts them thin, so they grow out of the bird.
        thin = smooth(0.05, 0.45, open)

        // Each wing's ribbon leaves from a steady point behind the wing (so it never folds back
        // on itself) and rises and falls with the beat, a smooth wave a wingbeat long. At speed the
        // waves calm a little, never flat. Wings shut, the two draw in behind the tail.
        let closed: Float = (shut != nil && heaving == nil && act != .burst) || landing ? 1 : 0
        gathered += (closed - gathered) * (1 - exp(-dt * 11))
        let wave = -cos(2 * Float.pi * (phase - floor(phase))) * (1 - gathered)
        let swell = 3.1 * (1 - 0.22 * min(warm, 1))
        var near = at + mix(SIMD2(-5, 2 + swell * wave), SIMD2(-7, 1.5), gathered)
        var far = at + mix(SIMD2(-4, -7 + 0.77 * swell * wave), SIMD2(-8, -4.5), gathered)
        var side: Float = 0
        var turning: Float = 0
        if act == .roll && since > Float(Self.gather) / 60 {
            // A roll twists them round each other, wide in the middle, drawn out at the end.
            let u = (since - Float(Self.gather) / 60) / (actLength - Float(Self.gather) / 60)
            let a = 3 * Float.pi * (1.25 * u - 0.25 * u * u)
            turning = min(min(u * 6, (1 - u) * 6), 1)
            let middle = at + SIMD2(-8, -1)
            let round = (5 + 5 * sin(Float.pi * u)) * cos(a)
            near = mix(near, middle + SIMD2(0, round), turning)
            far = mix(far, middle - SIMD2(0, round), turning)
            side = sin(a) * turning
        }
        if let talk {
            pourVoice(talk, dt: dt, at: at, wave: swell * wave, far: far, on: on)
            return
        }
        // Out of a dive they keep some of its fall, and whip past.
        let whip = landing ? 0 : clamp(rising * 0.32, -20, 26)
        emit(0, target: near, life: life, heat: h0 * (1 - 0.12 * max(-side, 0)), drift: whip, side: side, on: on)
        emit(1, target: far, life: life * (0.8 + 0.2 * turning), heat: h0 * (0.82 + 0.16 * side), drift: whip, side: -side, on: on)
        // On a step, two more off the near wing that fan apart.
        let fan = fanLeft > 0 && !landing
        let spread = 14 + 14 * min(fanLeft * 3, 1)
        emit(2, target: near + SIMD2(0, -4), life: life * 0.5, heat: 1.0, drift: whip - spread, side: 0, on: fan)
        emit(3, target: near + SIMD2(0, 4), life: life * 0.5, heat: 1.0, drift: whip + spread, side: 0, on: fan && fanLow)
    }

    /// The voice as it's said: it leaves the bird as deep as you are loud, and keeps that shape all
    /// the way back. The far wing's ribbon goes with it, a thread.
    private func pourVoice(_ talk: TalkCues, dt: Float, at: SIMD2<Float>, wave: Float, far: SIMD2<Float>, on: Bool) {
        let life = Float(columns) / Self.talkingSpeed * 1.1
        let said = clamp(talk.voice, 0, 1)
        thin = said
        warmth += (said - warmth) * (1 - exp(-dt * (said > warmth ? 9 : 2.5)))
        emit(0, target: SIMD2(at.x - 5, home.y + (at.y - home.y) * 0.5 + 0.4 * wave), life: life, heat: 1.1, drift: 0, side: 0, on: on)
        feeding[1] = false
    }

    private func emit(_ r: Int, target: SIMD2<Float>, life: Float, heat h: Float, drift: Float, side: Float, on: Bool) {
        guard on else {
            feeding[r] = false
            return
        }
        if !feeding[r] { source[r] = target }
        source[r] += (target - source[r]) * 0.5
        let p = points + (r * Self.capacity + head[r]) * Self.stride
        p[0] = source[r].x.rounded()
        p[1] = source[r].y
        p[2] = drift
        p[3] = 0
        p[4] = max(life, 0.1)
        p[5] = h
        p[6] = feeding[r] ? 0 : 1
        p[7] = thin
        p[8] = side
        feeding[r] = true
        head[r] = (head[r] + 1) % Self.capacity
        live[r] = min(live[r] + 1, Self.capacity)
    }

    /// Ages and moves every ribbon point one step; the points past their life at the old end
    /// are let go. Painting waits until the field is read (`field`), once a frame.
    private func move(dt: Float) {
        let landing = act == .land || act == .perch || act == .takeoff
        // The air curls them, looser as they age; at speed they run straighter.
        let curl = 4.5 * (1 - 0.2 * min(warm, 1))
        // As it lands they go sooner, the old end first.
        let ageRate = landing ? dt * (1 + 2 * smooth(0.35, 0.9, clock - landAt)) : dt
        let calm = exp(-dt * 2.2)
        let roof = Float(rows) - 32
        let wx0 = Float(whole % 4096)
        for x in 0..<curlColumns {
            let wx = Float(x - curlPad) + wx0
            curls[x] = sin(0.11 * wx + 1.3 * clock) + 0.6 * sin(0.047 * wx - 0.7 * clock)
        }
        for r in 0..<Self.ribbons where live[r] > 0 {
            let base = r * Self.capacity
            let turn: Float = r % 2 == 0 ? 1 : -0.8
            var j = (head[r] - live[r] + Self.capacity) % Self.capacity
            var gone = 0
            var counting = true
            for _ in 0..<live[r] {
                let p = points + (base + j) * Self.stride
                p[3] += ageRate
                p[2] *= calm
                let col = min(max(Int(p[0]) + curlPad, 0), curlColumns - 1)
                let aged = min(p[3] / p[4], 1)
                // Nothing carries one up into the island's shadow.
                if p[2] < 0 { p[2] *= clamp((p[1] - roof) * 0.25 + 0.75, 0.75, 1) }
                p[1] += (p[2] + curls[col] * turn * curl * min(p[3] * 1.6, 1) * (0.8 + 0.9 * aged)) * dt
                if p[3] >= p[4] {
                    if counting { gone += 1 }
                } else {
                    counting = false
                }
                j += 1
                if j == Self.capacity { j = 0 }
            }
            live[r] -= gone
        }
        dirty = true
    }

    /// Paints the ribbons into the grid. Each is laid down column by column along its smoothed
    /// center: deep where it leaves the bird, with a lit top edge over a deeper inner band, and
    /// tapering to a thread. Steps between columns are joined, so it never breaks into stairs.
    private func paint() {
        let cols = columns, rws = rows
        // Only the cells painted last time need clearing.
        let used = touched
        let before = touchedCount
        storage.withUnsafeMutableBufferPointer { f in
            let out = f.baseAddress! + Self.header
            for n in 0..<before {
                let i = Int(used[n])
                out[i] = 0
                painted[i] = 0
            }
            wood.write(f.baseAddress! + Self.woodAt, scroll: scroll, speed: speed, columns: columns)
        }
        touchedCount = 0
        for r in Self.paintOrder where live[r] > 1 {
            lay(r)
            if talk != nil {
                drawVoice(cols: cols, rows: rws)
                continue
            }
            if washing && r < 2 { join(r) }
            draw(r, cols: cols, rows: rws)
        }
        // Where a roll has twisted the far wing's ribbon round to our side, it goes over.
        if clock - twisted < 3 && live[1] > 1 {
            lay(1)
            draw(1, cols: cols, rows: rws, over: true)
        }
        if washing { paintWash() }
        if act == .land { paintSong() }
        for v in voices {
            pour(songs[v.line], from: v.from, to: v.to, now: clock, fast: v.fast, wide: v.wide, cool: v.cool, haste: v.haste)
        }
    }

    /// Gathers ribbon `r`'s points into columns, then smooths the center line.
    private func lay(_ r: Int) {
        for i in 0..<lane { sumY[i] = 0; sumA[i] = 0; sumH[i] = 0; sumW[i] = 0; sumZ[i] = 0; hits[i] = 0 }
        let base = r * Self.capacity
        var j = (head[r] - live[r] + Self.capacity) % Self.capacity
        var have = false
        var px: Float = 0, py: Float = 0, pa: Float = 0, ph: Float = 0, pw: Float = 0
        for _ in 0..<live[r] {
            let p = points + (base + j) * Self.stride
            j += 1
            if j == Self.capacity { j = 0 }
            let a = p[3] / p[4]
            if a >= 1 { have = false; continue }
            let x = p[0], y = p[1], h = p[5], w = p[7], z = p[8]
            if have && p[6] < 0.5 {
                // Every column between this point and the last, so a fast ribbon has no gaps.
                let n = Int(abs(x - px))
                if n <= 14 {
                    let s: Float = x >= px ? 1 : -1
                    for k in 1...max(n, 1) {
                        let t = n == 0 ? 1 : Float(k) / Float(n)
                        let c = Int(px + s * Float(k) * (n == 0 ? 0 : 1)) + pad
                        guard c >= 0, c < lane else { continue }
                        sumY[c] += py + (y - py) * t
                        sumA[c] += pa + (a - pa) * t
                        sumH[c] += ph + (h - ph) * t
                        sumW[c] += pw + (w - pw) * t
                        sumZ[c] += z
                        hits[c] += 1
                    }
                }
            } else {
                let c = Int(x) + pad
                if c >= 0, c < lane {
                    sumY[c] += y; sumA[c] += a; sumH[c] += h; sumW[c] += w; sumZ[c] += z; hits[c] += 1
                }
            }
            px = x; py = y; pa = a; ph = h; pw = w
            have = true
        }
        for c in 0..<lane where hits[c] > 0 {
            sumY[c] /= hits[c]; sumA[c] /= hits[c]; sumH[c] /= hits[c]; sumW[c] /= hits[c]; sumZ[c] /= hits[c]
        }
        // Three passes of a soft blur along the line take out the kinks; the ends keep their place.
        for _ in 0..<3 {
            for c in 0..<lane {
                guard hits[c] > 0 else { soft[c] = 0; continue }
                var s = 2 * sumY[c], w: Float = 2
                if c > 0, hits[c - 1] > 0 { s += sumY[c - 1]; w += 1 }
                if c < lane - 1, hits[c + 1] > 0 { s += sumY[c + 1]; w += 1 }
                soft[c] = s / w
            }
            for c in 0..<lane where hits[c] > 0 { sumY[c] = soft[c] }
        }
    }

    /// The voice in the message bar: the ribbon runs on as a thread, and upright lines stand on it
    /// one art pixel wide and two apart, each as long as you were loud, with the wood seen between
    /// them. Hot in the middle, cooler toward the tips and with the time since it was said.
    private func drawVoice(cols: Int, rows: Int) {
        storage.withUnsafeMutableBufferPointer { f in
            let out = f.baseAddress! + Self.header
            for c in 0..<lane where hits[c] > 0 {
                let x = c - pad
                guard x >= 0, x < cols else { continue }
                let old = min(max(sumA[c], 0), 1), said = sumW[c]
                let middle = Int(sumY[c].rounded())
                // The lines belong to the world, so they go by with it and never crawl.
                let line = (whole + x) % 3 == 0
                // They come out from behind the tail, never under the bird.
                let out01 = clamp((shown.x - 5 - Float(x)) / 9, 0, 1)
                let n = line ? Int((said * out01 * Self.voiceReach).rounded()) : 0
                // Where the ribbon dips there's less room under it: a loud word ends above the bar's foot.
                let under = max(min(n, rows - Self.voiceFoot - 2 - middle), 0)
                for dy in -n...(under + 1) {
                    let y = middle + dy
                    guard y >= 0, y < rows else { continue }
                    let along = n == 0 ? 0 : abs(Float(dy) - 0.5) / (Float(dy > 0 ? under : n) + 0.5)
                    let heat = n == 0 ? 0.72 - 0.42 * old : (1.16 - 0.66 * along) * (0.72 + 0.28 * said) * (1 - 0.62 * old)
                    let i = y * cols + x
                    touch(i)
                    out[i] = min(max(heat, 0.15), 3.9)
                }
            }
        }
    }

    private func draw(_ r: Int, cols: Int, rows: Int, over: Bool = false) {
        let deep0 = Self.depth[r]
        // Each column's top row, then a pixel artist's pass: a one column bump up or down
        // between two level neighbors is a jaggy, and goes.
        for c in 0..<lane where hits[c] > 0 {
            let t = 1 - min(max(sumA[c], 0), 1)
            let deep = max(1, Int((deep0 * sumW[c] * pow(t, 1.15)).rounded()))
            soft[c] = (sumY[c] - Float(deep - 1) * 0.5).rounded()
            heatAt[c] = sumH[c] * t
        }
        if lane > 2 {
            for c in 1..<(lane - 1) where hits[c] > 0 && hits[c - 1] > 0 && hits[c + 1] > 0 {
                if soft[c - 1] == soft[c + 1] && abs(soft[c] - soft[c - 1]) == 1 { soft[c] = soft[c - 1] }
            }
        }
        var lastTop = 0, lastBottom = -1
        var lastOn = false
        storage.withUnsafeMutableBufferPointer { f in
            let out = f.baseAddress! + Self.header
            for c in 0..<lane {
                guard hits[c] > 0 else { lastOn = false; continue }
                let x = c - pad
                let a = min(max(sumA[c], 0), 1)
                let t = 1 - a
                let v = sumH[c] * t
                // Deep at the bird, a thread at the end.
                let deep = max(1, Int((deep0 * sumW[c] * pow(t, 1.15)).rounded()))
                var top = Int(soft[c])
                // How the heat falls off from one column to the next. Each row down reads the heat
                // a column further along, so a color step crosses the ribbon on a diagonal, one
                // pixel a row, never a straight seam.
                var slope: Float = 0
                if c > 0, hits[c - 1] > 0 { slope = v - heatAt[c - 1] }
                else if c < lane - 1, hits[c + 1] > 0 { slope = heatAt[c + 1] - v }
                slope = clamp(slope, -0.08, 0.08)
                var bottom = top + deep - 1
                // Join a step to the last column so the ribbon stays whole.
                if lastOn {
                    if top > lastBottom + 1 { top = lastBottom + 1 }
                    if bottom < lastTop - 1 { bottom = lastTop - 1 }
                }
                lastTop = top; lastBottom = bottom; lastOn = true
                guard x >= 0, x < cols, v > 0.05 else { continue }
                if over && sumZ[c] < 0.12 { continue }
                let span = bottom - top
                for y in top...bottom {
                    guard y >= 0, y < rows else { continue }
                    let k = y - top
                    // The top edge catches the light, the inner band runs deeper, and a wide
                    // ribbon's lowest row deepest of all. Same color, three lights.
                    let shade: Float = span == 0 ? 0 : k == 0 ? 1 : (k == span && span >= 3) ? 2 : 0
                    let i = y * cols + x
                    touch(i)
                    let lean = max(v - slope * Float(k), 0.001)
                    out[i] = Float(r) * 16 + shade * 4 + min(lean, 3.9)
                }
            }
        }
    }

    /// Notes a cell as painted, so the next paint clears it.
    private func touch(_ i: Int) {
        guard painted[i] == 0 else { return }
        painted[i] = 1
        touched[touchedCount] = Int32(i)
        touchedCount += 1
    }

    // MARK: Ribbons off the wing: the wash and the song

    /// One ribbon along a line of points, from its far end `b` back to its near end `a`, the near
    /// end on top, the whole line moved `along` pixels right. A round nib a whole number of pixels wide, a single line kept one pixel wide
    /// round its corners, then the same three lights as the flight's ribbons.
    private func stroke(_ line: [SIMD2<Float>], from a: Int, to b: Int, along: Int = 0, offset: (Int) -> Float,
                        kind: (Int) -> Float, nib: (Int) -> (width: Float, heat: Float)) {
        let lo = max(a, 0), hi = min(b, line.count - 1)
        guard hi > lo else { return }
        let cols = columns, rws = rows
        func cell(_ i: Int) -> SIMD2<Int32> {
            let p = line[i]
            return SIMD2(Int32(p.x.rounded()) + Int32(along), Int32((p.y + offset(i)).rounded()))
        }
        storage.withUnsafeMutableBufferPointer { f in
            let out = f.baseAddress! + Self.header
            var count = 0
            var front: Float = 0
            func lights() {
                // A lone pixel standing out from the side of a wide stretch is a jaggy, and goes.
                for n in 0..<count {
                    let i = Int(inked[n])
                    let x = i % cols, y = i / cols
                    guard x > 1, x < cols - 2, y > 1, y < rws - 2 else { continue }
                    var beside = 0, by = 0
                    for d in [-1, 1, -cols, cols] where ink[i + d] > 0 { beside += 1; by = d }
                    guard beside == 1 else { continue }
                    var wide = 0
                    for d in [-1, 1, -cols, cols] where ink[i + by + d] > 0 { wide += 1 }
                    if wide >= 3 && ink[i + 2 * by] > 0 { ink[i] = 0 }
                }
                for n in 0..<count where ink[Int(inked[n])] > 0 {
                    let i = Int(inked[n])
                    let h = ink[i]
                    let up = i >= cols ? ink[i - cols] : 0, down = i + cols < cols * rws ? ink[i + cols] : 0
                    // An edge, too, where it crosses over an older turn of itself.
                    let top = up <= 0 || abs(up - h) > 0.22
                    let bottom = down <= 0
                    let shade: Float = top && !bottom ? 1 : bottom && !top && i >= 2 * cols && ink[i - 2 * cols] > 0 ? 2 : 0
                    touch(i)
                    out[i] = front * 16 + shade * 4 + min(h, 3.9)
                }
                for n in 0..<count { ink[Int(inked[n])] = 0 }
                count = 0
            }
            var i = hi
            var last = SIMD2<Int32>(-999, 0)
            front = kind(hi)
            while i >= lo {
                let k = kind(i)
                if k != front {
                    lights()
                    front = k
                }
                let (w, h) = nib(i)
                let c = cell(i)
                var skip = h < 0.1 || w <= 0
                let n = max(Int(w.rounded()), 1)
                if n == 1 && i > lo && i < hi {
                    // A corner between two diagonal neighbors makes the line look thick there.
                    let next = cell(i - 1)
                    if last != c && next != c && last.x != next.x && last.y != next.y
                        && (last.x == c.x || last.y == c.y) && (next.x == c.x || next.y == c.y)
                        && abs(last.x - next.x) == 1 && abs(last.y - next.y) == 1 { skip = true }
                }
                if !skip {
                    last = c
                    let from = -((n - 1) / 2)
                    for dy in from..<(from + n) {
                        for dx in from..<(from + n) {
                            // A round nib loses its corners.
                            if n > 2 && (dx == from || dx == from + n - 1) && (dy == from || dy == from + n - 1) { continue }
                            let x = Int(c.x) + dx, y = Int(c.y) + dy
                            guard x >= 1, y >= 0, x < cols - 1, y < rws - 1 else { continue }
                            let j = y * cols + x
                            if ink[j] <= 0 {
                                inked[count] = Int32(j)
                                count += 1
                            }
                            ink[j] = h
                        }
                    }
                }
                i -= 1
            }
            lights()
        }
    }

    /// Cuts wing ribbon `r` where the wash takes it over, and keeps the height it hands on at.
    private func join(_ r: Int) {
        let line = r == 0 ? around : past
        let c = min(max(Int(line[0].x) + washShift + pad, 0), lane - 1)
        if hits[c] > 0 {
            washJoin[r] = sumY[c] - line[0].y
            washEnd[r] = washed
        }
        if c + 1 < lane { for k in (c + 1)..<lane { hits[k] = 0 } }
    }

    /// The flight's ribbons, caught up by their own momentum: a sweep of the near wing's goes
    /// round the bird, under the breast on our side and back over its head behind it, and the
    /// far wing's washes on past. They thin out as it finds its feet.
    private func paintWash() {
        let t = clock - landAt - washAt
        let fade = 1 - smooth(0.5, 0.95, t)
        guard fade > 0.02 else { return }
        for r in 0..<2 {
            let line = r == 0 ? around : past
            // The near one's sweep takes over where the wing's ribbon is cut, with no gap.
            var tip = r == 0 ? 7 + washed * 1.15 : washed
            // The far wing's waits behind the body, then comes out ahead of it all at once, already
            // a ribbon, so its end never pokes from the breast like a leg.
            if r == 1 { tip = min(tip, 14 + max(tip - 24, 0) * 2) }
            // As much of it as there was, up to a sweep that never closes on itself.
            let much = r == 0 ? min(7 + washEnd[r] * 1.15, 60) : min(washEnd[r], 50)
            let tail = max(tip - much, 0)
            let shift = washJoin[r]
            stroke(line, from: Int(tail), to: Int(tip), along: washShift, offset: { i in
                shift * max(1 - Float(i) / 22, 0)
            }, kind: { i in
                // The stretch under the breast is on our side.
                r == 0 && i > 12 && i < 42 ? 5 : 4
            }, nib: { i in
                let s = Float(i)
                let ahead = min((tip - s + (r == 0 ? 3 : 6)) / 9, 1), behind = tail > 0 ? min((s - tail) / 22, 1) : 1
                let w = (r == 0 ? 4 : 3.2) * (0.3 + 0.7 * fade) * ahead * (0.25 + 0.75 * behind)
                return (max(w, 1), (1 - 0.35 * (1 - ahead) - 0.3 * (1 - behind)) * (0.22 + 0.76 * fade))
            })
        }
    }

    /// How much the song is sounding, 0 to 1, for the light it throws.
    private func songGlow(_ t: Float) -> Float {
        return smooth(Self.phrases[0].from, Self.phrases[0].from + 0.2, t) * (1 - smooth(Self.phrases[2].to, 2.8, t))
    }

    /// The song: each phrase pours from the open beak while it sings, runs out along its line and
    /// winds up in the curl at the end, hot where it is new and cooling through the hour's colors.
    private func paintSong() {
        let t = clock - landAt
        if t < 3 {
            for n in 0..<Self.phrases.count {
                pour(songs[n], from: Self.phrases[n].from, to: Self.phrases[n].to, now: t, fast: n == 0 ? 150 : n == 1 ? 180 : 190,
                     wide: 1.1, cool: n == 2 ? 1.35 : 1.1, haste: n == 0 ? 0.9 : n == 1 ? 2 : 1.2)
            }
        }
        if t > 3 {
            let loop = Float(Self.perchTicks) / 60
            let q = (t - 3).truncatingRemainder(dividingBy: loop)
            let from = Float(Self.softTick) / 60
            pour(songs[0], from: from, to: from + 0.36, now: q, fast: 105, wide: 0.8)
        }
    }

    private func pour(_ line: [SIMD2<Float>], from: Float, to: Float, now t: Float, fast: Float, wide: Float, cool: Float = 1.35, haste: Float = 1.2) {
        guard t > from else { return }
        let tip = (t - from) * fast
        // Let go, the end runs after the rest and winds in with it.
        let gone = max(t - to, 0)
        let tail = gone * fast * (1 + haste * gone)
        guard tail < Float(line.count) else { return }
        let end = Float(line.count - 1)
        // It begins clear of the bill's tips, a thread that swells once it is out, so the open
        // mouth always shows.
        stroke(line, from: max(Int(tail), 3), to: Int(min(tip, end)), offset: { _ in 0 }, kind: { _ in 4 }, nib: { i in
            let s = Float(i)
            // How long ago this bit left the beak.
            let age = s / fast + max(tip - end, 0) / fast * (s / end)
            let made = t - s / fast
            // It swells with each note of the trill.
            let note = 0.5 - 0.5 * cos(2 * Float.pi * 12 * (made - from))
            let point = min((min(tip, end) - s + 2) / 9, 1)
            let loose = tail > 0 ? min((s - tail + 1) / 7, 1) : 1
            let w = (2.3 + 2.4 * note) * wide * point * loose * max(1 - age * 1.15, 0.2)
            return (1 + max(w - 1, 0) * min(max(s - 6, 0) / 5, 1), 1.12 - cool * age)
        })
    }

    // MARK: The field

    private func write(calm: Float, twig: SIMD2<Float>) {
        storage[0] = 1
        storage[1] = Float(frame)
        storage[2] = shown.x
        storage[3] = shown.y + bob
        storage[4] = Float(Self.layer(scroll, 0.16, 34))
        storage[5] = speed
        storage[6] = twig.x
        storage[7] = twig.y
        storage[8] = calm
        storage[9] = flash
        storage[10] = Float(columns)
        storage[11] = Float(rows)
        var glow: Float = 0
        for r in 0..<2 where feeding[r] { glow = 1 }
        glow *= 0.7 + 0.3 * min(burst, 1)
        if act == .land { glow = max(glow, songGlow(clock - landAt)) }
        glow = max(glow, songLight)
        storage[12] = glow
        storage[13] = Self.art
        storage[14] = Float(Self.layer(scroll, 0.38, 26))
        storage[15] = Float(Self.layer(scroll, 0.72, 20))
        storage[16] = give
        // The twig it left, sliding away with the world.
        let left = perchAt.x + twigFrom - Float(scroll - leftScroll)
        if leavingTwig && left < -60 { leavingTwig = false }
        storage[18] = leavingTwig ? left.rounded() : -1000
        storage[19] = perchAt.y
        dirty = true
    }

    /// A motes layer's offset in whole art pixels, wrapped where its pattern repeats.
    static func layer(_ scroll: Double, _ depth: Double, _ cell: Double) -> Double {
        (scroll * depth).rounded(.down).truncatingRemainder(dividingBy: cell * 256)
    }

    /// Still on the twig, for the welcome with Reduce Motion.
    static func perched(_ still: WelcomeStill, size: SIMD2<Float>) -> [Float] {
        let sim = IslandPixelWrenSim(perchedIn: size)
        sim.frame = switch still {
        case .resting: Pose.perch
        case .looking: Pose.facing
        case .singing: Pose.sing + 3
        }
        sim.write(calm: 1, twig: SIMD2(sim.twigX, sim.perchAt.y))
        return sim.field
    }

    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let sim = IslandPixelWrenSim(talkingIn: size)
        sim.frame = Pose.perch
        let twig = SIMD2((Float(sim.columns) * talkingAt).rounded(), sim.perchAt.y)
        sim.shown = twig - SIMD2(0, feet)
        sim.write(calm: 1, twig: twig)
        // A calm level where the voice would be: every line the same length, but for its ends.
        var field = sim.field
        let from = 16, to = Int(twig.x) - 26, middle = Int(sim.shown.y)
        for x in from..<max(to, from) where (x - from) % 3 == 0 {
            let ends = smooth(0, 26, Float(min(x - from, to - x)))
            let n = Int((clamp(voice, 0, 1) * ends * voiceReach * 0.8).rounded())
            for y in (middle - n)...(middle + 1 + n) where y >= 0 && y < sim.rows {
                let along = abs(Float(y - middle) - 0.5) / (Float(n) + 0.5)
                field[header + y * sim.columns + x] = 0.95 - 0.5 * min(along, 1)
            }
        }
        return field
    }

    static func settled(size: SIMD2<Float>) -> [Float] {
        let sim = IslandPixelWrenSim(size: size)
        sim.frame = Pose.perch
        // Nothing to leave room for: it sits in the middle.
        let middle = SIMD2((Float(sim.columns) * 0.5).rounded(), sim.perchAt.y)
        sim.shown = middle - SIMD2(0, feet)
        sim.write(calm: 1, twig: middle)
        return sim.field
    }
}

/// The wood the wren flies through (IslandPixelWren.metal, pw_wood): which plants are near, where
/// they stand and where the light on them comes from. It holds no pattern of its own: the far and
/// near ones are read off how far the world has gone, and each middle one is settled once, out of
/// sight past the right edge, and stays what it is until it has left on the other side. The same
/// turn always shows the same wood.
///
/// In the field, `size` floats from IslandPixelWrenSim.woodAt:
///   0, 1   the light, art pixels: the bird's body, eased so its beat never shakes the shadows,
///          or the song
///   2      how far back along the ribbons the light runs, art pixels
///   3, 4   how far it reaches, art pixels, and its strength, 0 to 1
///   5      the streak a near piece drags behind it, whole art pixels
///   6...   eighteen pieces, four floats each: the piece plus 1 (0 for none), its top left
///          corner, its layer plus 4 when turned over. 0 to 3 far, 4 to 6 middle, 7 to 10 the
///          ones the flight asks for (`ask`), 11 the one by the twig, 12 to 16 loose leaves (the
///          last two the twig's own), 17 near.
struct PixelWrenWood {
    static let slots = 18
    static let size = 6 + slots * 4

    /// The plants by name (pw_woodBox).
    enum Plants { static let fern = 4, fiddleheads = 5, ivy = 6, bramble = 7, oak = 8, bluebells = 9, catkins = 10, branch = 11 }
    /// How wide each of those is, from the fern on, art pixels.
    private static let widths = [44, 18, 28, 49, 44, 28, 36, 48]
    static func wide(_ piece: Int) -> Int { widths[min(max(piece - 4, 0), 7)] }
    /// A piece (pw_woodBox) and the row its top stands on.
    typealias Plant = (piece: Int, top: Int)
    static let far: [Plant] = [(1, 28), (2, 39), (3, 28), (0, 28)]
    /// The catkins are kept for the flight to go under.
    static let middle: [Plant] = [(4, 38), (6, 29), (9, 35), (11, 28), (5, 40), (8, 28), (7, 41)]
    static let near: [Plant] = [(13, 51), (12, 52), (14, 53)]
    /// How far each layer moves for the world's one, and how far apart its places are.
    static let farPace = 0.36, middlePace = 0.88, nearPace = 1.9
    static let farGap = 84, middleGap = 92, nearGap = 440
    /// Where the first near leaf stands: it sweeps by as the opening gets up to speed.
    static let nearFirst = 146

    /// Pieces the flight has asked for, a branch to dip under or a pair to weave between: the
    /// piece plus 1 (0 for none), where its left side stands in the world (`scroll` plus the
    /// column it is to be seen at now) and its top row. Each keeps its place until it is gone.
    private var cast = [SIMD3<Double>](repeating: .zero, count: 4)
    /// The middle places already settled: the next one to settle, and what stands in the last
    /// four, an index into `middle` plus 1, 0 for nothing.
    private var nextMiddle = 1
    private var settled = SIMD4<Int32>(0, 0, 0, 0)
    /// The last three plants to come up, so none comes again too soon.
    private var recent = SIMD3<Int32>(-1, -1, -1)
    /// One that stands by the twig when the world has stopped, for the song to light: the piece
    /// plus 1, where its left side stands in the world, and its top row.
    var perchPlant = SIMD3<Double>.zero
    /// Where the world was when the answer came. Nothing new grows past it, and what there is
    /// slips by quicker, so the twig comes into clear black.
    var closed: Double = .infinity
    /// How far below its usual height the bird is or means to go; the near leaves sink out of
    /// its way.
    var low: Float = 0

    private var light = SIMD2<Float>(-14, 50)
    private var strength: Float = 0
    private var sunk: Float = 0
    /// Loose leaves: x, y, how long each has been blown about (below 0: not out), its own sway.
    private var leaf = (SIMD4<Float>(0, 0, -1, 0), SIMD4<Float>(0, 0, -1, 0), SIMD4<Float>(0, 0, -1, 0))
    /// The two that ride in on the twig, and whether they still hold on.
    private var twig = (SIMD4<Float>(0, 0, -1, 0), SIMD4<Float>(0, 0, -1, 0))
    private var holding = false
    private var nextLeaf: Float = 1.1
    private var shed = 0

    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }

    private mutating func remember(_ piece: Int) { recent = SIMD3(Int32(piece), recent.x, recent.y) }

    /// The next of `list` after `n` that has not just been by.
    func fresh(_ list: [Int], _ n: Int) -> Int {
        for k in 0..<list.count {
            let p = Int32(list[(n + k) % list.count])
            if p != recent.x && p != recent.y && p != recent.z { return Int(p) }
        }
        return list[n % list.count]
    }

    /// The bird is off again: the wood grows on from here, past the edge and out of sight.
    mutating func reopen(scroll: Double, columns: Int) {
        closed = .infinity
        cast = [SIMD3<Double>](repeating: .zero, count: 4)
        settled = .zero
        holding = false
        // Any place already in the frame stays empty: too late for a plant to come in from the dark.
        let gone = Int((scroll * Self.middlePace).rounded(.down))
        while scroll > 0 && Self.middleX(nextMiddle) - gone < columns { nextMiddle += 1 }
    }

    /// Where middle place `i` stands along its layer.
    private static func middleX(_ i: Int) -> Int { i * middleGap + hash(i, 1) % 30 }

    /// Stands a plant in the world with its left side at `x`, or a little further on when one is
    /// there already. Hands back where its middle is, or nil when there is no place
    /// for one.
    mutating func ask(_ piece: Int, at x: Double, top: Int, scroll: Double) -> Double? {
        guard let s = cast.firstIndex(where: { $0.x < 0.5 || $0.y - scroll < -50 }) else { return nil }
        var x = x
        let gone = Int((scroll * Self.middlePace).rounded(.down))
        for i in max(nextMiddle - 3, 1)..<max(nextMiddle, 2) where settled[i & 3] > 0 {
            // One still out in the dark near there makes way.
            let left = Double(Self.middleX(i) - gone) + scroll
            if left > x - 4 && left < x + 80 {
                settled[i & 3] = 0
                continue
            }
            let other = Self.middle[Int(settled[i & 3]) - 1].piece
            let end = left + Double(Self.wide(other))
            guard end > x && left < x + Double(Self.wide(piece)) else { continue }
            x = end - 4
        }
        // One asked for before, by an act a step cut short, does the same.
        for c in 0..<4 where c != s && cast[c].x > 0.5 {
            let left = cast[c].y, end = left + Double(Self.wide(Int(cast[c].x) - 1))
            guard end > x && left < x + Double(Self.wide(piece)) else { continue }
            if left > x - 4 { cast[c] = .zero } else { x = end - 4 }
        }
        cast[s] = SIMD3(Double(piece + 1), x, Double(top))
        remember(piece)
        return x + Double(Self.wide(piece)) / 2
    }

    /// Settles each middle place as it comes up to the right edge: its plant, or nothing, where
    /// the flight has asked for one near by.
    private mutating func settle(scroll: Double, columns: Int) {
        guard closed == .infinity else { return }
        let gone = Int((scroll * Self.middlePace).rounded(.down))
        while Self.middleX(nextMiddle) - gone < columns + 3 {
            let i = nextMiddle
            nextMiddle += 1
            settled[i & 3] = 0
            guard Self.hash(i, 11) % 100 >= 18 else { continue }
            let at = Double(Self.middleX(i) - gone) + scroll
            guard !cast.contains(where: { $0.x > 0.5 && abs($0.y - at) < 56 }) else { continue }
            // Two or three on through the list each time, and on past any that has just been by.
            var k = (2 * i + Self.hash(i, 21) % 2) % Self.middle.count
            for _ in 0..<Self.middle.count {
                let p = Int32(Self.middle[k].piece)
                if p != recent.x && p != recent.y && p != recent.z { break }
                k = (k + 1) % Self.middle.count
            }
            settled[i & 3] = Int32(k + 1)
            remember(Self.middle[k].piece)
        }
    }

    /// One step: the light follows the bird, the wood comes up and the loose leaves blow by.
    mutating func step(dt: Float, bird: SIMD2<Float>, light to: SIMD2<Float>, speed: Float, lit: Float, scroll: Double, columns: Int, rows: Int) {
        let k = 1 - exp(-dt * 9)
        light += (to - light) * k
        strength += (lit - strength) * k
        // Out of the way at once, back up in its own time.
        sunk = max(sunk + (low - sunk) * (1 - exp(-dt * 2)), 2.4 * low)
        settle(scroll: scroll, columns: columns)
        nextLeaf -= dt
        // One drifts in ahead now and then, from past the light.
        if nextLeaf <= 0 && speed > 30 && closed == .infinity {
            nextLeaf = 1.7 + Float(Self.hash(shed, 5) % 100) * 0.012
            drop(at: bird + SIMD2(64, -6 + Float(Self.hash(shed, 6) % 14)))
        }
        blow(&leaf.0, dt, bird, speed, rows)
        blow(&leaf.1, dt, bird, speed, rows)
        blow(&leaf.2, dt, bird, speed, rows)
        if !holding {
            blow(&twig.0, dt, bird, speed, rows)
            blow(&twig.1, dt, bird, speed, rows)
        }
    }

    /// How far the light reaches, and how far back along the ribbons it runs, art pixels.
    private var reach: Float = 48, tail: Float = 70
    mutating func reaches(_ reach: Float, tail: Float) {
        self.reach = reach
        self.tail = tail
    }

    /// Lets a leaf go at `at`, in the first place that has none out.
    mutating func drop(at: SIMD2<Float>) {
        let new = SIMD4<Float>(at.x, at.y, 0, Float(Self.hash(shed, 7) % 64) * 0.1)
        shed += 1
        if leaf.0.z < 0 { leaf.0 = new } else if leaf.1.z < 0 { leaf.1 = new } else if leaf.2.z < 0 { leaf.2 = new }
    }

    /// The twig's two leaves, held on it while it rides in with its hold point at `at`.
    mutating func carry(at: SIMD2<Float>) {
        holding = true
        twig.0 = SIMD4(at.x + 17, at.y - 4, 0, 0)
        twig.1 = SIMD4(at.x + 31, at.y - 1, 0, 2)
    }

    /// And let go.
    mutating func shake() { holding = false }

    /// Ahead of the bird a leaf comes with the world; past the wing the wake takes it, carries it
    /// along the ribbons a while, and lets it fall. In still air it rocks down.
    private func blow(_ l: inout SIMD4<Float>, _ dt: Float, _ bird: SIMD2<Float>, _ speed: Float, _ rows: Int) {
        guard l.z >= 0 else { return }
        let still = speed < 20
        let behind = !still && l.x < bird.x - 2
        if behind || still { l.z += dt }
        let held = max(1 - l.z / 1.1, 0)
        l.x -= speed * (0.95 - 0.6 * (behind ? held : 0)) * dt
        let sway = sin(l.z * 7 + l.w)
        if still {
            l.x += 11 * sway * dt
            l.y += (15 + 7 * cos(l.z * 14 + 2 * l.w)) * dt
        } else if behind {
            l.y += (bird.y + 1 + 9 * sway * (0.5 + 0.5 * held) - l.y) * held * 7 * dt
            l.y += (1 - held) * (13 + 5 * sway) * dt
        } else {
            l.y += 5 * dt
        }
        if l.x < -8 || l.y > Float(rows) + 2 { l.z = -1 }
    }

    /// Writes the wood as it stands into the field, once a frame.
    func write(_ f: UnsafeMutablePointer<Float>, scroll: Double, speed: Float, columns: Int) {
        f[0] = light.x
        f[1] = light.y
        f[2] = tail
        f[3] = reach
        f[4] = strength
        f[5] = min((speed * 0.045).rounded(.down), 9)
        let o = f + 6
        func set(_ s: Int, _ piece: Int, _ x: Int, _ y: Int, _ layer: Int, _ over: Bool) {
            let p = o + s * 4
            p[0] = Float(piece + 1); p[1] = Float(x); p[2] = Float(y); p[3] = Float(layer + (over ? 4 : 0))
        }
        for s in 0..<Self.slots { o[s * 4] = 0 }
        let slip = closed == .infinity ? 0 : (scroll - closed) * 0.8

        // The far wood: each place its own plant, a little out of line, some empty.
        var gone = Int((scroll * Self.farPace).rounded(.down))
        var i = max((gone - 96) / Self.farGap, 0)
        for s in 0..<4 {
            var x = i * Self.farGap + Self.hash(i, 0) % 26
            while x + 70 < gone { i += 1; x = i * Self.farGap + Self.hash(i, 0) % 26 }
            if x - gone < columns && i > 0 && Self.hash(i, 10) % 100 >= 12 {
                let plant = Self.far[(2 * i + Self.hash(i, 20) % 2) % Self.far.count]
                set(s, plant.piece, x - gone, plant.top + Self.hash(i, 30) % 4, 0, Self.hash(i, 40) % 2 == 1)
            }
            i += 1
        }

        // The middle, as settled.
        gone = Int((scroll * Self.middlePace + slip).rounded(.down))
        for s in 0..<3 {
            let i = nextMiddle - 1 - s
            guard i > 0, settled[i & 3] > 0 else { continue }
            let plant = Self.middle[Int(settled[i & 3]) - 1]
            let x = Self.middleX(i) - gone
            if x > -70 && x < columns { set(4 + s, plant.piece, x, plant.top + Self.hash(i, 31) % 4, 1, Self.hash(i, 41) % 2 == 1) }
        }
        for s in 0..<4 where cast[s].x > 0.5 {
            // One still past the edge when the answer came never comes.
            guard closed == .infinity || cast[s].y - closed < Double(columns) else { continue }
            let x = Int((cast[s].y - scroll - slip).rounded(.down))
            if x > -70 && x < columns { set(7 + s, Int(cast[s].x) - 1, x, Int(cast[s].z), 1, false) }
        }
        if perchPlant.x > 0.5 {
            let x = Int((perchPlant.y - scroll).rounded(.down))
            if x < columns { set(11, Int(perchPlant.x) - 1, x, Int(perchPlant.z), 1, false) }
        }

        func blown(_ s: Int, _ l: SIMD4<Float>) {
            guard l.z >= 0 else { return }
            // It turns over quicker while the wake has it.
            let turn = Int(l.z * (l.z < 1.1 ? 13 : 9) + l.w) & 3
            set(s, 15 + turn, Int(l.x.rounded()), Int(l.y.rounded()), 3, false)
        }
        blown(12, leaf.0)
        blown(13, leaf.1)
        blown(14, leaf.2)
        blown(15, twig.0)
        blown(16, twig.1)

        // Close in front, one at a time.
        gone = Int((scroll * Self.nearPace + slip).rounded(.down))
        let shut = closed == .infinity ? Int.max : Int((closed * Self.nearPace).rounded(.down)) + columns
        // Far enough apart that one is always gone before the next comes up.
        let gap = Self.nearGap
        i = max((gone - 430) / gap, 0)
        func nearX(_ i: Int) -> Int { i == 0 ? Self.nearFirst : i * gap + 110 + Self.hash(i, 2) % (gap / 4) }
        while nearX(i) + 70 < gone { i += 1 }
        let x = nearX(i)
        if x - gone < columns && x < shut {
            let plant = Self.near[i % Self.near.count]
            set(17, plant.piece, x - gone, plant.top + Self.hash(i, 32) % 4 + Int(sunk.rounded()), 2, Self.hash(i, 42) % 2 == 1)
        }
    }
}

private func clamp(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max(v, a), b) }

private func mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> SIMD2<Float> { a + (b - a) * t }

private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = clamp((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}
