import Foundation
import simd

/// Pixel wolf's simulation: a grey wolf in pixel art, tracking through snow at night while the
/// agent works. It follows the prints of something we never see. Each one is dark until its nose
/// comes near, then wakes, and goes on glowing for a while after its own paws have been in it.
/// Every step it meets something different; the answer is the last and brightest print, and it sits
/// and howls the sky's colors out over its head. Everything here is in art pixels (four of a 3x
/// screen's), the frame's top left at 0, so what the shader draws stays on one grid.
///
/// The wolf is a run of drawn frames, lined up ahead of time (`Cue`). A paw on the snow moves back
/// by exactly what the world does, because the world only ever moves when the frame changes, by the
/// pixels that frame is drawn for. So no paw slides, whatever the speed: going faster is holding
/// each frame for less long. As the frames ahead are known, so is every place a forepaw will land,
/// and the trail's prints are laid just there.
///
/// It walks with its nose down, breaks into a trot once it has the line, and trots faster the longer
/// the agent thinks. Each step is one act, in turn: it stops dead with a paw up and a hare's ears
/// show; it shoulders through a snowy bough and shakes itself; it leaps a log; it digs and light
/// comes out; it loses the line, circles back and finds it. With no step for a while it does one by
/// itself.
///
/// The field:
///   0      1 once made
///   1, 2   the grid's columns and rows
///   3      the art pixel, points
///   4, 5   the snow under the wolf's middle, art pixels, whole
///   6, 7   its two drawings, body and head (IslandPixelWolf.metal, wo_frames)
///   8      1 when it looks left
///   9      where along its back the wind is in its coat, from its middle (99 for nowhere)
///   10, 11 the bough's snow on its back, from here to here along it from its middle (99, 99 for none)
///   12-51  the world's lights and pieces (PixelWolfWorld)
///   52...  the grid, row by row from the top (PixelWolfWorld, ww_spark)
final class IslandPixelWolfSim: TalkSimulation {
    static let rate: Double = 120

    /// One art pixel, points: four pixels of a 3x screen, which every phone with an island has.
    static let art: Float = 4.0 / 3.0
    static let worldAt = 12
    static let header = worldAt + PixelWolfWorld.size
    /// The row the drawings stand on: near paws fill the one above it.
    static let ground = 66
    /// Where it ends up, whenever the answer comes.
    static let home = 66

    // BEGIN POSES
    /// The wolf is two drawings: a body, and a head with its neck and ruff laid over the withers.
    /// All points are art pixels, x ahead (right), y down, from the drawing's anchor. A body's is
    /// the snow's row under its middle; a head's is the withers.
    enum Body {
        static let walk = 0, trot = 24, point = 40, gather = 44, dig = 48, leap = 54, crouch = 68, turn = 80
        static let settle = 83, sit = 86, lower = 90, lie = 91, sittail = 95
    }
    enum Head {
        static let track = 0, sniff = 4, dig = 6, low = 8, mid = 12, lowblink = 14, alert = 15, alertear = 17
        static let alertblink = 18, flat = 19, squint = 20, shake = 21, rest = 23, restblink = 24, restear = 25, rise = 26
        static let us = 27, usblink = 28, front = 29, howl = 30, sit = 31, sitdown = 32, sithalf = 33, situs = 34
        static let sitblink = 35, sitear = 36, situsblink = 37, situsear = 38, howlwide = 39
    }
    /// The withers of each body: add to a head point to place it.
    static let neck: [SIMD2<Float>] = [
        [6, -17], [6, -17], [6, -17], [6, -17], [6, -17], [6, -17], [6, -18], [6, -18], [6, -18], [6, -18],
        [6, -18], [6, -18], [6, -17], [6, -17], [6, -17], [6, -17], [6, -17], [6, -17], [6, -18], [6, -18],
        [6, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -17], [6, -17], [6, -18],
        [6, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -17], [6, -17], [6, -18], [6, -18], [6, -18],
        [6, -18], [5, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -18], [6, -15], [6, -14],
        [6, -15], [6, -15], [6, -15], [6, -15], [6, -16], [7, -17], [7, -19], [7, -20], [7, -20], [8, -21],
        [8, -20], [8, -19], [8, -18], [8, -17], [7, -17], [7, -16], [7, -16], [7, -16], [6, -15], [6, -15],
        [6, -14], [6, -16], [6, -16], [6, -15], [6, -15], [6, -15], [6, -14], [6, -16], [6, -16], [6, -15],
        [6, -18], [5, -19], [5, -18], [6, -17], [5, -16], [6, -17], [5, -13], [5, -13], [5, -13], [5, -13],
        [6, -11], [6, -7], [6, -7], [6, -7], [6, -7], [5, -13],
    ]
    /// Four for each body: near fore, far fore, near hind, far hind. On the snow at y 0 (near) or -1 (far, a row up the picture).
    static let paws: [SIMD2<Float>] = [
        [15, 0], [3, -1], [-9, 0], [-6, -3.2], [14, 0], [2, -1], [-10, 0], [-4, -2.7],
        [13, 0], [1, -1], [-11, 0], [-3, -2.3], [12, 0], [2, -2.2], [-12, 0], [-2, -1.7],
        [11, 0], [3, -3.2], [-13, 0], [-1, -1], [10, 0], [4, -3.7], [-14, 0], [-2, -1],
        [9, 0], [6, -4.2], [-15, 0], [-3, -1], [8, 0], [8, -4.2], [-14, -1], [-4, -1],
        [7, 0], [10, -3.6], [-13, -2.1], [-5, -1], [6, 0], [12, -3], [-12, -2.2], [-6, -1],
        [5, 0], [13, -2.6], [-10, -2.4], [-7, -1], [4, 0], [14, -1.7], [-8, -2.6], [-8, -1],
        [3, 0], [15, -1], [-6, -2.2], [-9, -1], [2, 0], [14, -1], [-4, -1.7], [-10, -1],
        [1, 0], [13, -1], [-3, -1.3], [-11, -1], [2, -1.2], [12, -1], [-2, -0.7], [-12, -1],
        [3, -2.2], [11, -1], [-1, 0], [-13, -1], [4, -2.7], [10, -1], [-2, 0], [-14, -1],
        [6, -3.2], [9, -1], [-3, 0], [-15, -1], [8, -3.2], [8, -1], [-4, 0], [-14, -2],
        [10, -2.6], [7, -1], [-5, 0], [-13, -3.1], [12, -2], [6, -1], [-6, 0], [-12, -3.2],
        [13, -1.6], [5, -1], [-7, 0], [-10, -3.4], [14, -0.7], [4, -1], [-8, 0], [-8, -3.6],
        [14, 0], [4, -4.3], [-12, -3.7], [-2, -1], [12, 0], [5, -5.1], [-11, -3.9], [-4, -1],
        [10, 0], [6, -5.9], [-10, -4.3], [-6, -1], [8, 0], [8, -5.9], [-8, -4.6], [-8, -1],
        [6, 0], [10, -5], [-6, -3.9], [-10, -1], [4, 0], [11, -4.1], [-5, -3], [-12, -1],
        [2, 0], [12, -3.5], [-4, -2.3], [-14, -1], [3, -1.8], [13, -2.1], [-3, -1.1], [-13, -2.8],
        [4, -3.3], [14, -1], [-2, 0], [-12, -4.7], [5, -4.1], [12, -1], [-4, 0], [-11, -4.9],
        [6, -4.9], [10, -1], [-6, 0], [-10, -5.3], [8, -4.9], [8, -1], [-8, 0], [-8, -5.6],
        [10, -4], [6, -1], [-10, 0], [-6, -4.9], [11, -3.1], [4, -1], [-12, 0], [-5, -4],
        [12, -2.5], [2, -1], [-14, 0], [-4, -3.3], [13, -1.1], [3, -2.8], [-13, -1.8], [-3, -2.1],
        [9, -3], [9, -1], [-3, 0], [-15, -1], [9, -5.6], [9, -1], [-3, 0], [-15, -1],
        [9, -5.2], [9, -1], [-3, 0], [-15, -1], [9, -5.2], [9, -1], [-3, 0], [-15, -1],
        [8, -0.8], [9, -1], [-3, 0], [-9, -3.4], [9, 0], [10, -1.8], [-9, -2.4], [-3, -1],
        [8, -0.8], [9, -1], [-7, 0], [-11, -3.4], [9, 0], [10, -1.8], [-10, -2.6], [-7, -1],
        [13, -3.6], [7, -1], [-5, 0], [-14, -1], [14, -0.4], [4, -2.6], [-5, 0], [-14, -1],
        [11, 0], [8, -5.2], [-5, 0], [-14, -1], [6, 0], [14, -4.6], [-5, 0], [-14, -1],
        [3, -1.6], [15, -1.4], [-5, 0], [-14, -1], [7, -4.2], [12, -1], [-5, 0], [-14, -1],
        [9, -1.6], [11, -1.8], [-3, 0], [-1, -1], [10, -4], [12, -4.1], [-6, 0], [-4, -1],
        [10, -7.2], [12, -7.1], [-9, 0], [-7, -1], [11, -9.6], [13, -9.4], [-12, 0], [-10, -1],
        [11, -10.2], [13, -10], [-15, -1.8], [-13, -2.5], [12, -10.8], [14, -10.6], [-19, -3.6], [-17, -4],
        [13, -9.6], [15, -9.4], [-18, -5], [-16, -5.4], [15, -8.4], [17, -8.2], [-17, -6.4], [-15, -6.8],
        [16, -5.8], [17, -6.3], [-15, -7.5], [-14, -7.9], [17, -3.2], [18, -4.4], [-13, -8.6], [-12, -9],
        [15, 0], [18, -2.7], [-12, -9.1], [-12, -8], [12, 0], [17, -1], [-10, -9.6], [-12, -7],
        [9, 0], [14, -1], [-7, -7.2], [-11, -3.6], [6, 0], [11, -1], [-4, -2.6], [-10, -1],
        [15, 0], [3, -1], [-9, 0], [-6, -3.2], [13, 0], [1, -1], [-11, 0], [-3, -2.3],
        [11, 0], [3, -3.2], [-13, 0], [-1, -1], [9, 0], [6, -4.2], [-15, 0], [-3, -1],
        [7, 0], [10, -3.6], [-13, -2.1], [-5, -1], [5, 0], [13, -2.6], [-10, -2.4], [-7, -1],
        [3, 0], [15, -1], [-6, -2.2], [-9, -1], [1, 0], [13, -1], [-3, -1.3], [-11, -1],
        [3, -2.2], [11, -1], [-1, 0], [-13, -1], [6, -3.2], [9, -1], [-3, 0], [-15, -1],
        [10, -2.6], [7, -1], [-5, 0], [-13, -3.1], [13, -1.6], [5, -1], [-7, 0], [-10, -3.4],
        [9, -3], [10, -1], [-8, 0], [-9, -1], [8, 0], [9, -3], [-9, 0], [-7, -2.6],
        [6, -1], [7, -3.4], [-8, -0.6], [-6, -2.4], [7, 0], [9, -1], [-3, 0], [-2, -1],
        [7, 0], [9, -1], [-3, 0], [-1, -1], [7, 0], [9, -1], [-5, -1.8], [-4, -1],
        [7, 0], [9, -1], [-1, 0], [1, -1], [7, 0], [9, -1], [-1, 0], [1, -1],
        [7, 0], [9, -1], [-1, 0], [1, -1], [7, 0], [9, -1], [-1, 0], [1, -1],
        [14, 0], [16, -1], [-1, 0], [-1, -1], [14, 0], [16, -1], [-1, 0], [-1, -1],
        [14, 0], [16, -1], [-1, 0], [-1, -1], [14, 0], [16, -1], [-1, 0], [-1, -1],
        [14, 0], [16, -1], [-1, 0], [-1, -1], [7, 0], [9, -1], [-1, 0], [1, -1],
    ]
    /// How high over the snow to carry each body (the leap), and how far to shift it (the turn, about its middle; the other way when mirrored).
    static let rise: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 3, 5, 6, 5, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    static let shift: [Int] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1, -3, -5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    /// Head points: the nose, where the prints wake.
    static let nose: [SIMD2<Float>] = [
        [23, 7], [23, 7], [23, 7], [23, 7], [20, 12], [20, 11], [19, 9], [21, 5], [22, 0], [22, 0],
        [22, 0], [22, 0], [23, 3], [23, 3], [22, 0], [21, -5], [21, -5], [21, -5], [21, -5], [23, 2],
        [22, 2], [22, -1], [22, 1], [22, 1], [22, 1], [22, 1], [22, -3], [8, -4], [8, -4], [2, -5],
        [9, -19], [12, -9], [14, -4], [10, -18], [4, -9], [12, -9], [12, -9], [4, -9], [4, -9], [9, -19],
    ]
    /// The mouth: breath, and the howl.
    static let mouth: [SIMD2<Float>] = [
        [22, 9], [22, 9], [22, 9], [22, 9], [19, 14], [19, 13], [18, 11], [20, 7], [21, 2], [21, 2],
        [21, 2], [21, 2], [22, 5], [22, 5], [21, 2], [20, -3], [20, -3], [20, -3], [20, -3], [22, 4],
        [21, 4], [21, 1], [21, 3], [21, 3], [21, 3], [21, 3], [21, -1], [8, -2], [8, -2], [2, -3],
        [10, -18], [11, -7], [13, -2], [10, -16], [4, -7], [11, -7], [11, -7], [4, -7], [4, -7], [10, -18],
    ]
    /// The ruff's back edge: bright flakes shed from here.
    static let ruff: [SIMD2<Float>] = [
        [-5, 3], [-5, 4], [-5, 4], [-5, 3], [-6, 2], [-6, 3], [-5, 3], [-5, 4], [-5, 1], [-5, 1],
        [-5, 1], [-5, 1], [-5, 1], [-5, 1], [-5, 1], [-6, -2], [-6, -2], [-6, -2], [-6, -2], [-5, 1],
        [-5, 1], [-5, 1], [-5, 1], [-5, 1], [-5, 1], [-5, 1], [-5, 0], [-6, -2], [-6, -2], [-6, 0],
        [-16, 3], [-16, 3], [-16, 3], [-16, 3], [-16, 3], [-16, 3], [-16, 3], [-16, 3], [-16, 3], [-16, 3],
    ]
    // END POSES

    // MARK: Cues

    /// What happens as a frame comes up.
    enum Event: UInt8 { case none, hare, bough, snowed, shaken, scoop, spill, found, over, howl, hush }

    /// One frame, lined up. `head` -1 leaves the head to how it carries itself (`carry`). `ticks` is
    /// how long it is held, sixtieths of a second; below 0, that many times what its gait asks. `dx`
    /// is how far the wolf goes on as it comes up.
    private struct Cue {
        var body: Int16 = 0, head: Int16 = -1
        var ticks: Float = -1
        var dx: Int16 = 0
        var flip = false
        var event = Event.none
    }
    private typealias Beat = (body: Int, head: Int, ticks: Float, event: Event)

    /// It stops dead, a forepaw up, and listens. From walk 18, on to walk 19.
    private static let point: [Beat] = [
        (Body.point, Head.rise, 4, .none), (Body.point + 1, Head.alert, 13, .none), (Body.point + 1, Head.alert, 5, .hare),
        (Body.point + 1, Head.alertear, 12, .none), (Body.point + 2, Head.alert + 1, 9, .none), (Body.point + 3, Head.alert, 13, .none),
        (Body.point + 2, Head.alertblink, 5, .none), (Body.point + 2, Head.alert, 9, .none), (Body.point, Head.rise, 3, .none), (Body.point, Head.mid, 3, .none),
    ]
    /// It digs, and there is light under the snow. From walk 18, on to walk 19.
    private static let digging: [Beat] = [
        (Body.gather, Head.track, 3, .none), (Body.gather, Head.sniff, 7, .none),
        (Body.dig, Head.dig, 4, .none), (Body.dig + 1, Head.dig + 1, 4, .scoop), (Body.dig + 2, Head.dig, 4, .none),
        (Body.dig + 3, Head.dig, 4, .none), (Body.dig + 4, Head.dig + 1, 4, .scoop), (Body.dig + 5, Head.dig, 4, .none),
        (Body.dig, Head.dig, 3, .none), (Body.dig + 1, Head.dig + 1, 3, .scoop), (Body.dig + 2, Head.dig, 3, .none),
        (Body.dig + 3, Head.dig, 3, .none), (Body.dig + 4, Head.dig + 1, 3, .scoop), (Body.dig + 5, Head.dig, 3, .none),
        (Body.dig, Head.dig, 3, .none), (Body.dig + 1, Head.dig + 1, 3, .spill), (Body.dig + 1, Head.mid, 3, .none),
        (Body.dig + 2, Head.low, 14, .none), (Body.dig + 2, Head.lowblink, 5, .none), (Body.dig + 2, Head.low, 12, .none),
        (Body.gather, Head.low + 1, 4, .none), (Body.gather, Head.mid, 3, .none),
    ]
    /// How long each frame of the leap is held, and its head.
    private static let leapTicks: [Float] = [4, 4, 3, 2, 2, 2, 2.5, 3, 2.5, 2, 2, 2, 2, 2]
    private static let leapHead = [Head.flat, Head.flat, Head.flat, Head.rise, Head.low, Head.low + 1, Head.low + 1, Head.low + 2, Head.low + 3, Head.low + 3, Head.low, Head.low, Head.mid, Head.mid]

    /// The quiet after the answer, seventeen seconds of it, over and over.
    private static let quiet: [Beat] = [
        (Body.sit, Head.situs, 26, .none), (Body.sit + 1, Head.situs, 20, .none), (Body.sit + 2, Head.situs, 20, .none), (Body.sit + 3, Head.situsear, 24, .none),
        (Body.sit, Head.situs, 50, .none), (Body.sit, Head.situsblink, 6, .none), (Body.sit, Head.situs, 30, .none), (Body.sit, Head.sit, 40, .none),
        (Body.sit + 1, Head.sit, 14, .none), (Body.sit + 2, Head.sitear, 30, .none), (Body.sit + 3, Head.sit, 14, .none), (Body.sittail, Head.sit, 9, .none),
        (Body.sit, Head.sit, 9, .none), (Body.sittail, Head.sit, 9, .none), (Body.sit, Head.sit, 40, .none), (Body.sit, Head.sitblink, 6, .none),
        (Body.sit, Head.sit, 24, .none), (Body.settle + 1, Head.sit, 4, .none), (Body.lower, Head.alert, 7, .none), (Body.lie, Head.alert, 40, .none),
        (Body.lie, Head.us, 60, .none), (Body.lie, Head.usblink, 6, .none), (Body.lie, Head.us, 24, .none), (Body.lie, Head.rise, 5, .none),
        (Body.lie, Head.rest, 50, .none), (Body.lie + 1, Head.rest, 26, .none), (Body.lie + 2, Head.rest, 40, .none), (Body.lie + 3, Head.rest, 26, .none),
        (Body.lie, Head.restblink, 90, .none), (Body.lie + 1, Head.restblink, 26, .none), (Body.lie + 2, Head.restblink, 40, .none), (Body.lie + 3, Head.restblink, 26, .none),
        (Body.lie, Head.rest, 40, .none), (Body.lie, Head.restear, 16, .none), (Body.lie, Head.rest, 30, .none), (Body.lie, Head.rise, 5, .none),
        (Body.lie, Head.alert, 30, .none), (Body.lower, Head.alert, 7, .none), (Body.settle + 1, Head.sit, 5, .none), (Body.sit, Head.sit, 60, .none),
        (Body.sit, Head.situs, 60, .none), (Body.sit, Head.situsblink, 6, .none),
    ]

    enum Act: Int { case none = -1, point, bough, log, dig, circle }
    private enum Gait { case walk, trot, crouch }

    // MARK: State

    let columns: Int
    let rows: Int
    private var storage: [Float]
    private let world: PixelWolfWorld
    private var dirty = true

    private let queue: UnsafeMutablePointer<Cue>
    private static let most = 256
    private var first = 0
    private var waiting = 0
    /// Where the last frame lined up leaves the wolf, that frame, and whether its forepaws stand.
    private var planAt = 0
    private var planBody = 0
    private var planDown = (near: true, far: true)
    /// While the line is lost nothing is laid.
    private var lost = false

    private var now = Cue()
    private var left: Float = 0
    /// The wolf's middle in the world, and in the frame.
    private var at = 0
    private var x = 48
    private var panned: Float = 0
    private var head = Head.track
    /// How high it carries its head: 0 in a print, 1 low on the trail, 2 between, 3 level with its
    /// back, 4 rising, 5 up.
    private var carried = 1
    private var carriedFor: Float = 0
    private var stood = (true, true, true, true)

    private var steps: Float = 0
    private var asked = 0
    private var met = 0
    private var act = Act.none
    private var wary = false
    private var trotting = false
    private var clock: Float = 0
    private var acted: Float = 0
    private var ended = false
    private var quietAt = 0
    private var speed: Float = 0
    private var warm: Float = 0
    private var nextBreath: Float = 0.75
    private var nextShed: Float = 0.5
    private var nextBlink: Float = 2.9
    private var digAt = 0
    private var gust: Float = 99
    private var gustIn: Float = 0.9
    /// The snow on its back: seconds since it began to land, and since it began to be shaken off.
    private var snowed: Float = -1, shaken: Float = -1

    // The message bar (TalkSimulation): your voice is the sky's light, standing over the snow it has crossed.
    var talk: TalkCues?
    static var lift: Int { 4 }
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Where it starts, off the frame, and how long it is on its way in.
    private static let outside: Float = -34, entering: Float = 1.0
    private var voice = TalkTrail()
    /// Since it was told to leave.
    private var going: Float = 0
    /// How far it still is from its place across the bar, or past it.
    private var astray: Float = 0
    /// Still on its way in: its prints are laid as its paws come down.
    private var arriving = false

    convenience init(size: SIMD2<Float>) { self.init(size: size, floats: 16384) }

    /// In the message bar, trotting in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: SIMD2(min(size.x, 640 * Self.art), size.y), floats: 65536)
        talk = TalkCues()
        arriving = true
        trotting = true
        lost = true
        x = Int(Self.outside)
        astray = Self.outside - Float(place)
        clear()
        world.crossing(from: SIMD2(Float(x), Float(Self.ground) - 18))
        line()
    }

    /// Where it holds in the message bar.
    private var place: Int { Int((Float(columns) * Self.talkingAt).rounded()) }

    /// As many rows as `floats` numbers have room for.
    private init(size: SIMD2<Float>, floats: Int) {
        columns = max(Int((size.x / Self.art).rounded(.up)), 8)
        rows = min(max(Int((size.y / Self.art).rounded(.up)), 8), (floats - Self.header) / columns)
        storage = [Float](repeating: 0, count: Self.header + columns * rows)
        storage[0] = 1
        storage[1] = Float(columns)
        storage[2] = Float(rows)
        storage[3] = Self.art
        world = PixelWolfWorld(columns: columns, rows: rows)
        queue = .allocate(capacity: Self.most)
        queue.initialize(repeating: Cue(), count: Self.most)
        world.start(at: at - x, nose: SIMD2(Float(x) + 26, 53), heart: SIMD2(Float(x), Float(Self.ground) - 18))
        // It is on the trail already: the prints behind it are its own, going out.
        for k in 0..<7 { world.mark(at: 3 - 12 * k, near: k % 2 == 1, cooled: 0.5 + 0.62 * Float(k)) }
        world.mark(at: 15, near: true, cooled: 0)
        now = Cue(body: 0, head: -1, ticks: -1)
        planBody = 0
        left = 1
        line()
    }

    deinit { queue.deallocate() }

    // MARK: Lining up frames

    private func add(_ body: Int, _ head: Int = -1, _ ticks: Float = -1, _ dx: Int = 0, flip: Bool = false, _ event: Event = .none) {
        guard waiting < Self.most else { return }
        let c = Cue(body: Int16(body), head: Int16(head), ticks: ticks, dx: Int16(dx), flip: flip, event: event)
        queue[(first + waiting) % Self.most] = c
        waiting += 1
        plan(c)
    }

    /// Follows one frame ahead of time: where it takes the wolf, and a print where a forepaw lands.
    private func plan(_ c: Cue) {
        let b = Int(c.body)
        planAt += Int(c.dx)
        planBody = b
        let n = Self.paws[b * 4], f = Self.paws[b * 4 + 1]
        let near = n.y >= 0, far = f.y >= -1
        if !lost, !c.flip, Self.lays(b) {
            if near, !planDown.near { world.mark(at: planAt + Int(n.x), near: true) }
            if far, !planDown.far { world.mark(at: planAt + Int(f.x), near: false) }
        }
        planDown = (near, far)
    }

    /// The gaits and the leap land on the trail; the rest is done on the spot.
    private static func lays(_ b: Int) -> Bool { b < Body.point || (b >= Body.leap && b < Body.turn) }

    /// Drops every frame lined up and takes up the prints laid for them.
    private func clear() {
        waiting = 0
        replan()
    }

    private func replan() {
        world.clearAhead()
        planAt = at
        planBody = Int(now.body)
        planDown = (Self.paws[planBody * 4].y >= 0, Self.paws[planBody * 4 + 1].y >= -1)
        for k in 0..<waiting { plan(queue[(first + k) % Self.most]) }
    }

    /// The next frame of a gait after the last one lined up, changing over where no standing paw has
    /// to slip: between walk and trot when only one of them stands, or none.
    private func follow(_ g: Gait, _ head: Int = -1, _ ticks: Float = -1, _ event: Event = .none) {
        let b = planBody
        var to = Body.walk, dx = 1
        switch b {
        case Body.walk..<Body.trot:
            let k = b - Body.walk
            if g == .trot && (k == 1 || k == 13) { to = Body.trot + (k == 1 ? 1 : 9); dx = 2 }
            else if g == .crouch && k % 2 == 1 { to = Body.crouch + (k + 1) / 2 % 12 }
            else { to = Body.walk + (k + 1) % 24 }
        case Body.trot..<Body.point:
            let k = b - Body.trot
            if g != .trot && (k == 7 || k == 15) {
                to = g == .walk ? Body.walk + (k == 15 ? 0 : 12) : Body.crouch + (k == 15 ? 0 : 6)
            } else { to = Body.trot + (k + 1) % 16; dx = 2 }
        case Body.crouch..<Body.turn:
            let k = b - Body.crouch
            if g == .walk { to = Body.walk + (2 * k + 1) % 24 }
            else if g == .trot && (k == 0 || k == 6) { to = Body.trot + (k == 0 ? 1 : 9); dx = 3 }
            else { to = Body.crouch + (k + 1) % 12; dx = 2 }
        case Body.leap + 13: to = Body.trot + 5; dx = 2
        case Body.leap..<Body.leap + 13: to = b + 1; dx = 3
        case Body.gather + 1: to = Body.walk + 7
        default: to = Body.walk + 19
        }
        add(to, head, ticks, dx, event)
    }

    /// Keeps the frames lined up a frame's width ahead.
    private func line() {
        while planAt - at < 64, waiting < Self.most - 40 { follow(trotting ? .trot : .walk) }
    }

    /// On to where the walk can stop: walk 18, far forepaw and near hind paw under it.
    private func halt() {
        var k = 0
        while planBody != Body.walk + 18, k < 48 {
            follow(.walk, -1, planBody < Body.trot ? -0.62 : -0.9)
            k += 1
        }
    }

    // MARK: Acts

    private func begin(_ a: Act) {
        act = a
        wary = true
        acted = clock
        clear()
        switch a {
        case .none: break
        case .point:
            halt()
            // Past the light's edge as it is put there, and as near as that allows.
            world.bring(.hare, at: max(planAt + 52, at + 72))
            for c in Self.point { add(c.body, c.head, c.ticks, 0, c.event) }
            trotting = true
        case .bough:
            trotting = true
            while planAt - at < 40 { follow(.trot, -1, -0.85) }
            while planBody < Body.crouch || planBody >= Body.turn { follow(.crouch) }
            let from = planAt
            world.bring(.bough, at: from + 33)
            for k in 0..<17 {
                follow(.crouch, k > 2 && k < 12 ? Head.squint : Head.flat, 2.6, k == 10 ? .bough : k == 12 ? .snowed : .none)
            }
            while planBody < Body.trot || planBody >= Body.point { follow(.trot) }
            for _ in 0..<2 { follow(.trot) }
            for k in 0..<11 { follow(.trot, Head.shake + k / 2 % 2, -1, k == 2 ? .shaken : .none) }
        case .log:
            trotting = true
            while planAt - at < 50 || planBody != Body.trot + 8 { follow(.trot, -1, -0.82) }
            world.bring(.log, at: planAt + 18)
            for k in 0..<14 { add(Body.leap + k, Self.leapHead[k], Self.leapTicks[k], k == 0 ? 1 : 3) }
            for k in 0..<4 { follow(.trot, k < 2 ? Head.mid : Head.low) }
        case .dig:
            halt()
            digAt = planAt + 25
            var was = planBody
            for c in Self.digging {
                // It leans in over the hole, two pixels, and back out.
                let inTo = c.body >= Body.dig && was < Body.dig, out = c.body < Body.dig && was >= Body.dig
                add(c.body, c.head, c.ticks, inTo ? 2 : out ? -2 : 0, c.event)
                was = c.body
            }
            trotting = true
        case .circle:
            // The line is gone. It looks round at us, goes back along it nose down, and there it is.
            lost = true
            replan()
            halt()
            add(Body.gather, Head.sniff, 6); add(Body.gather, Head.track, 3); add(Body.gather, Head.mid, 3); add(Body.gather, Head.rise, 4)
            add(Body.turn, Head.us, 4); add(Body.turn + 1, Head.us, 14); add(Body.turn + 1, Head.usblink, 5); add(Body.turn + 1, Head.us, 4)
            add(Body.turn + 2, Head.front, 4); add(Body.turn + 2, Head.front, 4, 0, flip: true); add(Body.turn + 1, Head.us, 3, 0, flip: true)
            add(Body.turn, Head.mid, 3, 0, flip: true); add(Body.gather, Head.track, 3, 0, flip: true)
            for k in 0..<12 { add(Body.walk + (19 + k) % 24, k < 2 ? Head.track : Head.sniff + k / 4 % 2, 2.6, -1, flip: true, k == 8 ? .found : .none) }
            add(Body.gather + 1, Head.sniff, 9, 0, flip: true); add(Body.gather + 1, Head.rise, 3, 0, flip: true)
            add(Body.turn, Head.us, 3, 0, flip: true); add(Body.turn + 1, Head.us, 3, 0, flip: true); add(Body.turn + 2, Head.front, 3, 0, flip: true)
            add(Body.turn + 2, Head.front, 3); add(Body.turn + 1, Head.us, 3); add(Body.turn, Head.mid, 3); add(Body.gather, Head.track, 3)
            trotting = true
        }
        follow(trotting ? .trot : .walk, -1, -1, .over)
        line()
    }

    /// The answer, wherever it catches the wolf. It comes to a stand the shortest way its paws allow,
    /// noses the last print, sits, and howls. Three seconds and the island folds: what the way there
    /// took comes out of the nosing first, then the howl.
    private func finish() {
        ended = true
        act = .none
        wary = false
        lost = true
        waiting = 0
        replan()
        // The bough's snow is shaken off first, so it is always the same wolf that howls.
        if snowed >= 0, shaken < 0 { happen(.shaken) }
        left = min(left, 2)
        var spent = left
        func go(_ b: Int, _ h: Int, _ t: Float, _ dx: Int = 0, flip: Bool = false, _ e: Event = .none) { add(b, h, t, dx, flip: flip, e); spent += t }
        if now.flip {
            if planBody < Body.point { go(Body.gather, Head.mid, 2, 0, flip: true) }
            if planBody != Body.turn + 2 { go(Body.turn, Head.us, 3, 0, flip: true); go(Body.turn + 1, Head.us, 3, 0, flip: true) }
            go(Body.turn + 2, Head.front, 3, 0, flip: true); go(Body.turn + 2, Head.front, 3); go(Body.turn + 1, Head.us, 3); go(Body.turn, Head.mid, 3)
        }
        var stand = -1, k = 0
        while stand < 0, k < 40 {
            k += 1
            let b = planBody, near = Int(Self.paws[b * 4].x), far = Int(Self.paws[b * 4 + 1].x)
            switch b {
            case Body.walk + 3...Body.walk + 7: stand = Body.gather + 1; go(stand, Head.track, 3, near - 9)
            case Body.walk + 15...Body.walk + 20: stand = Body.gather; go(stand, Head.track, 3, far - 9)
            case Body.trot + 1...Body.trot + 3: stand = Body.gather + 3; go(stand, Head.mid, 3, near - 9)
            case Body.trot + 9...Body.trot + 11: stand = Body.gather + 2; go(stand, Head.mid, 3, far - 9)
            case Body.crouch + 2...Body.crouch + 4: stand = Body.gather + 1; go(stand, Head.flat, 3, near - 9)
            case Body.crouch + 8...Body.crouch + 10: stand = Body.gather; go(stand, Head.flat, 3, far - 9)
            case Body.point..<Body.gather: stand = Body.gather; go(stand, Head.mid, 3)
            case Body.gather..<Body.dig: stand = b
            case Body.dig..<Body.leap: stand = Body.gather; go(stand, Head.track, 3, -2)
            case Body.leap + 13: stand = Body.settle; go(stand, Head.mid, 4, -1)
            case Body.turn..<Body.settle: stand = Body.gather; go(stand, Head.mid, 3)
            case Body.settle...: stand = b
            case Body.leap..<Body.leap + 13: go(b + 1, Self.leapHead[b + 1 - Body.leap], b < Body.leap + 2 ? 2 : 1.9, 3)
            case Body.trot..<Body.point: follow(.trot, -1, 1.5); spent += 1.5
            case Body.crouch..<Body.turn: follow(.crouch, Head.flat, 2); spent += 2
            default: follow(.walk, -1, 1.4); spent += 1.4
            }
        }
        // On its feet, its nose in the last print.
        let square = stand >= Body.gather && stand < Body.dig
        if square {
            let long = min(max(17 - spent * 0.7, 4), 14)
            go(stand, Head.sniff, long)
            go(stand, Head.track, 2)
            go(stand, Head.mid, 2)
            go(stand, Head.rise, 2)
            if stand > Body.gather + 1 { go(Body.settle + 2, Head.alert, 3, stand == Body.gather + 3 ? 2 : 0) }
            go(Body.settle, Head.alert, 3, stand == Body.gather + 1 ? 2 : 0)
        }
        go(Body.settle + 1, Head.sit, 4)
        go(Body.sit, Head.sitdown, 8)
        go(Body.sit, Head.sit, 2)
        go(Body.sit, Head.sithalf, 3)
        go(Body.sit, Head.howl, 7, 0, .howl)
        // From here to the still pose takes 41 more, and that is held for 24 at the least.
        let note = min(max(180 - 24 - 41 - spent, 40), 62)
        for i in 0..<5 { go(Body.sit + i % 4, Head.howlwide, note / 5) }
        go(Body.sit + 1, Head.howl, 4)
        go(Body.sit, Head.sithalf, 4, 0, .hush)
        go(Body.sit, Head.sit, 7)
        go(Body.sit, Head.sitear, 8)
        go(Body.sit, Head.sit, 2)
        go(Body.sit, Head.situs, 11)
        go(Body.sit, Head.situsblink, 5)
        go(Body.sit, Head.situs, 40)
        world.finish(at: planAt + 26)
    }

    // MARK: Playing them

    private func next(over: Float) {
        if waiting == 0 {
            if ended {
                let q = Self.quiet[quietAt]
                quietAt = (quietAt + 1) % Self.quiet.count
                add(q.body, q.head, q.ticks, 0)
            } else { line() }
        }
        now = queue[first]
        first = (first + 1) % Self.most
        waiting -= 1
        let b = Int(now.body), dx = Int(now.dx)
        at += dx
        if dx > 0 { pan(moving: true) }
        // How fast this frame's gait goes, pixels a second, and how many it is drawn for.
        let walk = 23 + 7 * warm, trot = talk == nil ? 47 + 24 * warm : Self.talkingSpeed * hurry
        let gait = b < Body.trot ? (walk, Float(1)) : b < Body.point ? (trot, 2) : (max(trot * 0.75, 30), 2)
        let ticks = now.ticks > 0 ? now.ticks : -now.ticks * 60 * gait.1 / gait.0
        left = max(ticks + over, 0.2)
        pace = Float(dx) * 60 / max(ticks, 0.5)
        land(b)
        happen(now.event)
    }
    private var pace: Float = 0

    /// Each paw that has just come down sets off the print under it.
    private func land(_ b: Int) {
        let i = b * 4
        let down = (Self.paws[i].y >= 0, Self.paws[i + 1].y >= -1, Self.paws[i + 2].y >= 0, Self.paws[i + 3].y >= -1)
        if arriving {
            if down.0, !stood.0 { world.mark(at: at + Int(Self.paws[i].x), near: true, cooled: 0) }
            if down.1, !stood.1 { world.mark(at: at + Int(Self.paws[i + 1].x), near: false, cooled: 0) }
        }
        if Self.lays(b), !now.flip, !ended {
            if down.0, !stood.0 { world.press(at + Int(Self.paws[i].x), near: true, speed: speed) }
            if down.1, !stood.1 { world.press(at + Int(Self.paws[i + 1].x), near: false, speed: speed) }
        }
        stood = down
    }

    private func happen(_ e: Event) {
        switch e {
        case .none: break
        case .hare: world.startle()
        case .bough: world.shake()
        case .snowed: snowed = 0; shaken = -1
        case .shaken:
            shaken = 0
            world.scatter(from: SIMD2(Float(x) - 16, Float(Self.ground) - 24), to: SIMD2(Float(x) + 14, Float(Self.ground) - 27))
        case .scoop: world.scoop(at: digAt)
        case .spill: world.scoop(at: digAt); world.spill()
        case .found:
            world.mark(at: at - 27, near: true)
            // The line goes on from here, once it has turned round.
        case .over:
            act = .none
            acted = clock
        case .howl: world.howl(from: point(Self.mouth, head: Head.howlwide) + SIMD2(1, 0))
        case .hush: world.hush()
        }
    }

    /// Where a point of the head is in the frame.
    private func point(_ p: [SIMD2<Float>], head h: Int) -> SIMD2<Float> {
        let b = Int(now.body), q = Self.neck[b] + p[h]
        let side: Float = now.flip ? -1 : 1
        return SIMD2(Float(x) + side * (q.x + Float(Self.shift[b])), Float(Self.ground - Self.rise[b]) + q.y)
    }

    /// Where the frame would like it: further on when it goes fast, back when it stands and there is
    /// something ahead to see.
    private var wanted: Int {
        if ended { return Self.home }
        switch act {
        case .point: return 57
        case .dig: return 66
        case .circle: return 72
        default: return trotting ? 72 : 67
        }
    }

    /// The frame follows it a whole pixel at a time, and only as the wolf's own frame changes, or by
    /// itself while the wolf stands.
    private func pan(moving: Bool) {
        guard talk == nil else { return }
        let d = wanted - x
        guard d != 0 else { return }
        if moving {
            guard panned > (ended ? 0 : 0.10) else { return }
        } else {
            let a = abs(d)
            guard panned > (ended ? (a > 7 ? 0.028 : a > 3 ? 0.045 : 0.075) : a > 4 ? 0.07 : 0.13) else { return }
        }
        x += d > 0 ? 1 : -1
        panned = 0
    }

    /// Art pixels a second in the message bar, always the same, so a word is as long whenever you say it.
    private static let talkingSpeed: Float = 72
    /// How much quicker its legs go on the way in and out.
    private var hurry: Float { going > 0 ? 2.1 : 1 + 1.1 * min(abs(astray) / 60, 1) }

    /// In the message bar: in from the left as the bar opens, a place to hold, and off to the right
    /// when the talking is over. The snow goes by as ever; it covers more ground than its steps do,
    /// too quickly to see, and once it's in its place no paw slips.
    private func crossBar(dt: Float, open: Float, leaving: Bool) {
        if leaving {
            going += dt
            astray += (70 + 1500 * going) * dt
        } else {
            let u = min(open / Self.entering, 1)
            astray = (Self.outside - Float(place)) * (1 - u) * (1 - u)
        }
        let on = place + Int(astray.rounded()) - x
        x += on
        at += on
        planAt += on
        if arriving, astray == 0 {
            arriving = false
            lost = false
            replan()
        }
    }

    // MARK: The head

    /// Carries the head a rung at a time toward where it wants it, and picks that rung's drawing for
    /// the frame its body is in.
    private func carry(dt: Float) {
        let b = Int(now.body)
        if now.head >= 0 {
            head = Int(now.head)
            carried = rung(head)
            carriedFor = 0
            return
        }
        carriedFor += dt
        let running = b >= Body.trot && b < Body.point
        var to: Int
        // It looks up as something comes, and stays so where it stops for it.
        if wary, act == .point || clock - acted < 0.4 { to = 4 } else if running {
            // Level, and down to the line for a moment every couple of strides.
            let c = (clock * 0.62).truncatingRemainder(dividingBy: 1)
            to = c < 0.42 ? 1 : 3
        } else {
            let k = b % 12
            to = clock < 0.35 || (clock > 0.95 && clock < 1.45) ? 0 : clock > 1.5 && clock < 2.1 ? 2 : k >= 3 && k < 8 ? 0 : 1
        }
        if ended { to = 1 }
        if to != carried, carriedFor > (wary ? 0.034 : 0.05) { carried += to > carried ? 1 : -1; carriedFor = 0 }
        let k = running ? (b - Body.trot) / 2 : b / 3
        switch carried {
        case 0: head = Head.sniff + k / 2 % 2
        case 1: head = Head.track + k % 4
        case 2: head = Head.mid + k / 2 % 2
        case 3: head = clock > nextBlink ? Head.lowblink : Head.low + k % 4
        case 4: head = Head.rise
        default: head = Head.alert + k / 2 % 2
        }
        if clock > nextBlink + 0.09 { nextBlink = clock + 2.3 + Float(met % 3) * 0.8 }
    }

    private func rung(_ h: Int) -> Int {
        switch h {
        case Head.sniff, Head.sniff + 1: return 0
        case Head.track..<Head.sniff, Head.dig, Head.dig + 1: return 1
        case Head.mid, Head.mid + 1, Head.flat, Head.squint: return 2
        case Head.low..<Head.mid, Head.lowblink, Head.shake, Head.shake + 1: return 3
        case Head.rise: return 4
        default: return 5
        }
    }

    // MARK: Stepping

    func step(dt: Float, life: IslandLife) {
        dirty = true
        clock += dt
        panned += dt
        let open = min(life.open, 1000)
        warm = 1 - exp(-open / 7)

        if life.steps > steps {
            asked = min(asked + Int(min(life.steps - steps, 4)), 2)
            steps = life.steps
        }
        if life.landed >= 0 {
            if !ended { finish() }
        } else if !ended, act == .none, talk == nil {
            if asked > 0 {
                asked -= 1
                begin(Act(rawValue: met % 5)!)
                met += 1
            } else if clock - acted > 5.2 {
                // Nothing asked of it for a while: it meets something by itself.
                begin(Act(rawValue: [2, 1, 3, 0, 4][met % 5])!)
                met += 1
            } else if !trotting, open > 2.3 {
                trotting = true
                clear()
                line()
            }
        }

        left -= dt * 60
        var n = 0
        if let talk { crossBar(dt: dt, open: open, leaving: talk.leaving) }
        while left <= 0, n < 8 { next(over: left); n += 1 }
        if let talk { voice.lay(talk.voice, row: 0, to: at - 19) }
        if now.dx == 0 { pan(moving: false) }
        if now.head >= 0 { wary = false }
        if !ended, act == .none || waiting < 80 { line() }
        carry(dt: dt)

        // The breeze goes through its coat from head to tail.
        if gust < 90 {
            gust -= dt * (46 + speed * 0.3)
            if gust < -44 { gust = 99; gustIn = 1.1 }
        } else {
            gustIn -= dt
            if gustIn <= 0 { gust = 34 }
        }

        if snowed >= 0 { snowed = min(snowed + dt, 9) }
        if shaken >= 0 { shaken += dt; if shaken > 0.3 { snowed = -1; shaken = -1 } }

        speed += (pace - speed) * (1 - exp(-dt * 10))
        let b = Int(now.body)
        let nose = point(Self.nose, head: head)
        let answered = life.landed
        if answered >= 0, answered < 2.15 { nextBreath = clock + 0.9 }
        if act == .dig, now.dx == 0 { nextBreath = max(nextBreath, clock + 0.3) }
        if clock > nextBreath {
            world.breathe(size: speed > 40 ? 1.0 : 0.85)
            nextBreath = clock + (ended ? 2.8 : speed > 40 ? 0.8 : 1.15)
        }
        if clock > nextShed, speed > 10, !ended {
            world.shed(from: point(Self.ruff, head: head))
            nextShed = clock + 0.42
        }
        let lift = Float(Self.rise[b])
        world.step(dt: dt, scroll: Double(at - x), nose: nose, mouth: point(Self.mouth, head: head),
                   heart: SIMD2(Float(x), Float(Self.ground) - 18 - lift), speed: speed, thinking: warm,
                   alert: act == .point && now.dx == 0 ? 1 : 0)
        if lost, !ended, act == .none, !arriving { lost = false; replan() }
    }

    // MARK: The field

    var field: [Float] {
        if dirty { write(); dirty = false }
        return storage
    }

    private func write() {
        storage.withUnsafeMutableBufferPointer { s in
            let f = s.baseAddress!
            world.paint(f + Self.header, voice: talk == nil ? nil : voice, from: x - 19)
            world.write(f + Self.worldAt, scroll: Double(at - x))
            let b = Int(now.body)
            f[4] = Float(x + (now.flip ? -1 : 1) * Self.shift[b])
            f[5] = Float(Self.ground - Self.rise[b])
            f[6] = Float(b)
            f[7] = Float(head)
            f[8] = now.flip ? 1 : 0
            f[9] = gust < 90 ? gust.rounded() : 99
            // It lands from its head back as it goes under, and is shaken off the same way.
            let some = snowed >= 0 && shaken < 0.24
            f[10] = some ? (30 - snowed * 170).rounded() : 99
            f[11] = some ? (shaken < 0 ? 40 : 30 - shaken * 260).rounded() : 99
        }
    }

    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let s = IslandPixelWolfSim(talkingIn: size)
        s.voice = .level(voice, row: 0, from: 12, to: s.place - 22)
        return s.sitting(at: s.place)
    }

    static func settled(size: SIMD2<Float>) -> [Float] { IslandPixelWolfSim(size: size).sitting(at: home) }

    /// Its one still picture.
    private func sitting(at home: Int) -> [Float] {
        let s = self
        s.now = Cue(body: Int16(Body.sit), head: Int16(Head.situs), ticks: 1)
        s.head = Head.situs
        s.x = home
        s.at = home
        s.gust = 99
        s.world.settle(wolf: SIMD2(Float(home), Float(Self.ground) - 18), mouth: s.point(Self.mouth, head: Head.howlwide) + SIMD2(1, 0), print: home + 26,
                       howled: s.talk == nil)
        s.dirty = true
        return s.field
    }
}

/// The wolf's night: everything in the scene that isn't the wolf. The trail of prints left by
/// something we never see, the breath it leaves behind it, the falling snow, the few things that
/// stand beside the trail, and the curtains of light its howl opens when the answer comes.
///
/// The trail is the search. Every print lies dark until the wolf's nose comes near, then wakes: the
/// pad, the toes, a flare over the snow round it, and two or three motes that rise from it. After
/// the wolf's own paws have been in it, it goes on glowing and cools through the hour's colors, so
/// a line of light runs back into the dark.
///
/// The prints lie in the world, a whole art pixel at a time, just where the wolf's paws are to land:
/// its frames are lined up ahead of time and it marks each landing (`mark`), so its gait and the
/// trail are one thing.
///
/// Whatever is a single pixel, a print or a puff is painted here into the grid as a spark (its own
/// flat light), so the shader looks at one cell for all of it. The drawn pieces go into the field
/// as places, and the shader lights them. Everything stands on whole art pixels.
///
/// A cell's value: 256 and up a spark behind the pieces (the snow's floor, the prints, the
/// curtains), 512 and up one in front of them and behind the wolf, 768 and up one in front of the
/// wolf. What is left over is the spark's hue times 8 plus its step (ww_spark).
///
/// In the field, `size` floats:
///   0, 1   the wolf's light, art pixels; 2 its reach; 3 its strength, 0 to 1
///   4      1 while it searches, down to 0 once it has the answer
///   5, 6   the woken print nearest its nose; 7 how strongly that lights things, 0 to 3; 8 its band
///   9, 10  the middle of the curtains; 11 how strongly they light it, 0 to 3
///   12...  seven pieces, four floats each: the piece plus 1 (0 for none), its top left corner, its
///          layer (0 far, 1 beside the trail) plus 4 when turned over. 0 and 1 far, 2 to 4 beside the
///          trail, 5 what a step brings, 6 the bough overhead.
final class PixelWolfWorld {
    static let slots = 7
    static let size = 12 + slots * 4
    static let behind: Float = 256, middle: Float = 512, front: Float = 768

    /// The drawn pieces by name (ww_box), and how wide and high each is.
    enum Piece {
        static let birch = 0, birches = 1, broken = 2, spruce = 3, bough = 4, boughBare = 5, log = 6, stump = 7
        static let boulder = 8, reeds = 9, fence = 10, drift = 11, bracken = 12, hare = 13, hareTurned = 14
        static let hareHalf = 15, hareGone = 16, farSpruces = 17, farBirches = 18, cones = 19, boughHalf = 20
    }
    /// What a step can bring to the trail.
    enum Meeting { case log, bough, hare }

    /// The row the near paws stand on, and the far ones; pieces beside the trail stand on `bank`.
    static let near = 64, far = 62, bank = 60

    // MARK: State

    private let columns: Int
    private let rows: Int
    /// The cells painted last time.
    private let touched: UnsafeMutablePointer<Int32>
    private var touchedCount = 0
    private let touchedMost: Int

    /// One print: where its middle is in the world, which side, seconds since it woke (-1 while it is
    /// dark), how far it has cooled, seconds since a paw was in it.
    private struct Print {
        var x = 0, side = 0
        var woke: Float = -1, cooled: Float = 0, pressed: Float = 9
        var last = false, there = false
    }
    private let prints: UnsafeMutablePointer<Print>
    private static let printMost = 24
    private var nextPrint = 0
    /// Things in the air: x, y, across, down, age (below 0 it has yet to leave), life, kind, its own number. Kinds: 0 a mote off
    /// the trail, 1 snow kicked or shaken loose, 2 a bright flake off the ruff, 3 a clump of snow.
    private let bits: UnsafeMutablePointer<SIMD8<Float>>
    private static let bitMost = 128
    private var nextBit = 0
    private var bitNumber = 0

    /// Breath, a plume at a time: x, y, how fast it goes up, age, life, how it lies (1 turned over),
    /// 1 for the howl's, and 1 while it still hangs from the mouth.
    private let puffs: UnsafeMutablePointer<SIMD8<Float>>
    private static let puffMost = 8
    private var nextPuff = 0

    /// The light it digs up: where in the world, seconds since the first scoop (-1 for none), and
    /// since it spilled.
    private var hole = (x: 0, age: Float(-1), open: Float(-1))

    /// What a step brought: the meeting, its left edge in the world, seconds since it happened (-1
    /// while it is still to come). The world is kept clear of other things from `clearFrom` to `clearTo`.
    private var met: (kind: Meeting, x: Int, age: Float)?
    private var bough: (x: Int, age: Float)?
    private var clearFrom = Int.max, clearTo = Int.min

    private var light = SIMD2<Float>(84, 50)
    private var strength: Float = 0
    private var wide: Float = 46
    private var nose = SIMD2<Float>(100, 56), lips = SIMD2<Float>(99, 58)
    private var rest: Float = 1
    private var glow = (at: SIMD2<Float>(0, 90), level: Float(0), band: 1)
    private var clock: Float = 0
    private var gone = 0
    private var wind: Float = 0
    private var wake: Float = 5

    /// The answer: seconds since the last print was laid, since the howl began, and since it ended.
    private var ending: Float = -1
    private var howling: Float = -1
    private var hushed: Float = -1
    private var mouth = SIMD2<Float>(0, 0)
    private var sway: Float = 0
    /// How far the curtain behind it has closed over its head, 0 to 1: only while it lies under them.
    private var over: Float = 0


    /// Where the frame's left edge starts out in the world, and the nose in the frame.
    func start(at scroll: Int, nose: SIMD2<Float>, heart: SIMD2<Float>) { gone = scroll; self.nose = nose; lips = nose; light = heart + SIMD2(6, 0) }

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        // The message bar's frame is wider, and your voice is in it.
        touchedMost = columns > 180 ? columns * 60 : 4000
        touched = .allocate(capacity: touchedMost)
        prints = .allocate(capacity: Self.printMost)
        prints.initialize(repeating: Print(), count: Self.printMost)
        bits = .allocate(capacity: Self.bitMost)
        bits.initialize(repeating: SIMD8(0, 0, 0, 0, 9, 1, 0, 0), count: Self.bitMost)
        puffs = .allocate(capacity: Self.puffMost)
        puffs.initialize(repeating: SIMD8(0, 0, 0, 9, 1, 0, 0, 0), count: Self.puffMost)
    }

    deinit {
        touched.deallocate()
        prints.deallocate()
        bits.deallocate()
        puffs.deallocate()
    }

    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }

    // MARK: The trail

    /// One print at `x` in the world, still dark, unless this side has one there already. `cooled` lays
    /// one that is awake and has been cooling that long.
    func mark(at x: Int, near: Bool, cooled: Float = -1) {
        let side = near ? 0 : 1
        for i in 0..<Self.printMost where prints[i].there && prints[i].side == side && abs(prints[i].x - x) < 6 { return }
        put(x, side)
        if cooled >= 0 {
            let i = (nextPrint + Self.printMost - 1) % Self.printMost
            prints[i].woke = 1
            prints[i].cooled = cooled
        }
    }

    /// In the message bar: it comes in from off the frame, its light with it.
    func crossing(from heart: SIMD2<Float>) {
        light = heart + SIMD2(6, 0)
        nose = heart + SIMD2(26, 5)
        prints.update(repeating: Print(), count: Self.printMost)
    }

    /// Whatever is still dark is taken up: the wolf has changed its mind about where it goes.
    func clearAhead() { for i in 0..<Self.printMost where prints[i].there && prints[i].woke < 0 { prints[i].there = false } }

    private func put(_ x: Int, _ side: Int) {
        prints[nextPrint] = Print(x: x, side: side, there: true)
        nextPrint = (nextPrint + 1) % Self.printMost
    }

    /// A paw comes down at `x` in the world: the print under it flares, and at a trot a little snow
    /// is thrown back.
    func press(_ x: Int, near: Bool, speed: Float) {
        for i in 0..<Self.printMost where prints[i].there && prints[i].side == (near ? 0 : 1) && abs(prints[i].x - x) < 5 {
            if prints[i].woke < 0 { prints[i].woke = 0.2 }
            prints[i].pressed = 0
        }
        let n = speed < 32 ? 1 : speed < 60 ? 2 : 4
        for k in 0..<n {
            let h = Self.hash(bitNumber, 21)
            throwBit(Float(x - gone) - 2 - Float(k), Float(near ? Self.near : Self.far) - 1,
                     -4 - Float(h % 14) - speed * 0.12, -10 - Float(h >> 6 % 16), 0.42, 1)
        }
    }

    // MARK: What the wolf does to it

    /// It breathes out, from its open mouth. `size` 1 is a quiet breath, and it is as long in the air.
    func breathe(size: Float = 1) { letGo(howl: false, life: 0.62 + 0.42 * size) }

    private func letGo(howl: Bool, life: Float) {
        let n = Self.hash(bitNumber, 31)
        puffs[nextPuff] = SIMD8(lips.x, lips.y, 0, 0, life, Float(n & 1), howl ? 1 : 0, 1)
        nextPuff = (nextPuff + 1) % Self.puffMost
        bitNumber += 1
    }

    /// It shakes itself: snow flies off its back, from the ruff to the tail.
    func scatter(from a: SIMD2<Float>, to b: SIMD2<Float>) {
        for k in 0..<34 {
            let h = Self.hash(bitNumber, 39), u = Float(k) / 33
            let p = a + (b - a) * u
            throwBit(p.x + Float((h >> 3) % 5) - 2, p.y - 3 + Float(h % 14), (u - 0.45) * 70 + Float((h >> 4) % 36) - 18, 8 - Float((h >> 8) % 36), 0.6, k % 5 == 0 ? 3 : 1,
                     after: (1 - u) * 0.17 + Float((h >> 6) % 8) * 0.012)
        }
    }

    /// A flake or two comes off the ruff.
    func shed(from at: SIMD2<Float>) {
        let h = Self.hash(bitNumber, 23)
        throwBit(at.x, at.y, Float(h % 8) - 2, -7 - Float((h >> 5) % 6), 1.5, 2)
    }

    /// Something comes to the trail, its middle at `x` in the world. Forty pixels past the nose it is
    /// still in the dark, so it never shows as it is put there.
    func bring(_ kind: Meeting, at x: Int) {
        let half = kind == .bough ? 22 : kind == .log ? 15 : 8
        // What was to stand there and has not been seen yet stays away.
        clearFrom = max(x - half - 26, gone + Int(light.x + wide * 1.05))
        clearTo = x + half + 34
        if kind == .bough { bough = (x - 2, -1) } else { met = (kind, x - half, -1) }
    }

    /// It shoulders through the bough: the snow on it comes down and the bough springs up.
    func shake() {
        guard let b = bough, b.age < 0 else { return }
        bough = (b.x, 0)
        let left = b.x - gone
        for k in 0..<48 {
            let h = Self.hash(bitNumber, 25), u = Float(k) / 47
            // Along the bough, from its low tip up to where it goes into the dark: it slides off the tip
            // first, in clumps and what they shed.
            let x = Float(left) + 2 + u * 33 + Float(h % 4), y = 50 - u * 14 + Float((h >> 4) % 5)
            throwBit(x, y, Float((h >> 7) % 14) - 8, Float((h >> 2) % 26) - 14 - 6 * u, 1.05 + 0.3 * u, k % 3 == 0 ? 3 : 1,
                     after: 0.17 * u + Float((h >> 5) % 6) * 0.01)
        }
    }

    /// The hare's ears come up, turn, and are gone, all by themselves in a second and a half.
    func startle() { if let m = met, m.kind == .hare, m.age < 0 { met = (m.kind, m.x, 0) } }

    /// It digs at `x` in the world: one call for every stroke of its paws.
    func scoop(at x: Int) {
        if hole.age < 0 || abs(hole.x - x) > 6 { hole = (x, 0, -1) }
        for k in 0..<7 {
            let h = Self.hash(bitNumber, 27)
            throwBit(Float(x - gone) - 1 - Float(h % 3), Float(Self.near) - 1, -22 - Float((h >> 4) % 34), -26 - Float((h >> 8) % 30), 0.75, k == 0 ? 3 : 1)
        }
    }

    /// The light under the snow comes out.
    func spill() {
        guard hole.age >= 0, hole.open < 0 else { return }
        hole.open = 0
        for _ in 0..<7 {
            let h = Self.hash(bitNumber, 29)
            throwBit(Float(hole.x - gone) - 3 + Float(h % 7), Float(Self.near) - 3, Float((h >> 4) % 12) - 6, -16 - Float((h >> 7) % 16), 1.3, 0)
        }
    }

    /// The answer is here: the trail ends in one last print at `x` in the world, on the near side, the
    /// brightest of them all. The rest of the search goes back to the dark.
    func finish(at x: Int) {
        guard ending < 0 else { return }
        ending = 0
        for i in 0..<Self.printMost where prints[i].there && prints[i].woke < 0 { prints[i].there = false }
        for i in 0..<Self.printMost where prints[i].there && abs(prints[i].x - x) < 9 { prints[i].there = false }
        put(x, 0)
        let i = (nextPrint + Self.printMost - 1) % Self.printMost
        prints[i].last = true
    }

    /// The howl leaves its mouth, at `at` in the frame, and opens.
    func howl(from at: SIMD2<Float>) {
        guard howling < 0 else { return }
        howling = 0
        mouth = SIMD2(at.x.rounded(), at.y.rounded())
        letGo(howl: true, life: 0.36)
    }

    /// It lowers its head: the curtains stay, quieter and all but still.
    func hush() { if howling >= 0, hushed < 0 { hushed = 0 } }

    /// The still for Reduce Motion: the curtains open over it, the last print at its feet.
    func settle(wolf: SIMD2<Float>, mouth at: SIMD2<Float>, print x: Int, howled: Bool = true) {
        light = wolf
        strength = 1
        rest = 0
        ending = 9
        clock = 4
        mouth = SIMD2(at.x.rounded(), at.y.rounded())
        howling = howled ? 9 : -1
        hushed = howled ? 9 : -1
        sway = 2.2
        prints.update(repeating: Print(), count: Self.printMost)
        prints[0] = Print(x: x, side: 0, woke: 9, last: true, there: true)
        nextPrint = 1
        glow = (SIMD2(Float(x), Float(Self.near)), 1, 1)
    }

    // MARK: Stepping

    /// `scroll` is how far the world has gone by, art pixels; the wolf's nose and the middle of its
    /// body are in the frame. `alert` is 1 while it stands and listens: its light reaches further.
    func step(dt: Float, scroll: Double, nose to: SIMD2<Float>, mouth: SIMD2<Float>, heart: SIMD2<Float>, speed: Float, thinking: Float, alert: Float = 0) {
        clock += dt
        gone = Int(scroll.rounded(.down))
        nose = to
        lips = mouth
        let k = 1 - exp(-dt * 7)
        light += (heart + SIMD2(6, 0) - light) * k
        strength += ((ending >= 0 ? 0.8 : 1) - strength) * (1 - exp(-dt * 5))
        wide += (46 + 26 * alert - wide) * k
        if ending >= 0 {
            ending += dt
            rest = max(rest - dt * 1.8, 0)
        }
        wind += dt * (7 + 0.10 * speed)

        // The prints. They cool as the wolf goes on, so the line behind it is as long at a walk as at
        // a trot, and longer the longer it thinks.
        wake = 7 + 15 * min(thinking, 1.2)
        let cooling = dt * (ending >= 0 ? 3.6 : (0.30 + 0.036 * abs(speed)) * (1 - 0.28 * min(thinking, 1)))
        var nearest: Float = 99
        var level: Float = 0, band = 1, at = glow.at
        for i in 0..<Self.printMost where prints[i].there {
            let x = Float(prints[i].x - gone)
            if x < -9 && speed >= 0 { prints[i].there = false; continue }
            prints[i].pressed += dt
            if prints[i].woke < 0 {
                guard x < to.x + (prints[i].last ? 9 : wake), x > to.x - 30 else { continue }
                prints[i].woke = 0
                for m in 0..<(prints[i].last ? 7 : 3) {
                    let h = Self.hash(bitNumber, 33)
                    throwBit(x - 3 + Float(h % 7), Float(prints[i].side == 0 ? Self.near : Self.far) - 1 - Float((h >> 2) % 6), Float((h >> 4) % 8) - 4, -7 - Float((h >> 7) % 13), 1.0 + 0.16 * Float(m), 0)
                }
            }
            prints[i].woke += dt
            if (x < to.x - 6 || ending >= 0) && !prints[i].last {
                // Past the last print there is nothing more to follow: that goes out first.
                prints[i].cooled += cooling * (ending >= 0 && x > to.x - 6 ? 2.6 : 1)
            }
            if prints[i].cooled > 4.4 { prints[i].there = false; continue }
            let away = abs(x - to.x + 2)
            if away < nearest && prints[i].cooled < 1.4 {
                nearest = away
                at = SIMD2(x, Float(prints[i].side == 0 ? Self.near : Self.far))
                level = prints[i].last ? (howling >= 0 ? 1 : 3) : prints[i].woke < 0.30 ? 3 : 2
                band = 1
            }
        }
        if hole.age >= 0 {
            hole.age += dt
            if hole.open >= 0 { hole.open += ending >= 0 ? dt * 3 : dt }
            if hole.open >= 0 && hole.open < 1.2 { at = SIMD2(Float(hole.x - gone), Float(Self.near)); level = 3; band = 1 }
            if hole.x - gone < -12 || hole.open > 4 || (ending > 0.3 && (hole.open < 0 || hole.open > 1.25)) { hole.age = -1; hole.open = -1 }
        }
        // Its face is lit by the trail as a whole, so the light on it holds steady from print to print.
        if hole.open >= 0 && hole.open < 1.2 || ending >= 0 {
            glow = (at, level, band)
        } else {
            let k = 1 - exp(-dt * 9), here = nearest < 18
            let from = SIMD2(here ? to.x - 1 + (at.x - to.x) * 0.25 : at.x, Float(Self.near))
            let bright: Float = !here ? 0 : speed > 34 ? 3 : level
            glow = (glow.at + (from - glow.at) * k, glow.level + (bright - glow.level) * k, band)
        }

        for i in 0..<Self.bitMost where bits[i][4] < bits[i][5] {
            var b = bits[i]
            let kind = Int(b[6])
            b[4] += dt
            if b[4] < 0 { b[0] -= speed * dt; bits[i] = b; continue }
            // They ride on the air, which goes by with the world.
            b[0] += (b[2] - speed) * dt
            b[1] += b[3] * dt
            if kind == 1 || kind == 3 {
                b[3] += (kind == 3 ? 120 : 95) * dt
                if b[1] > Float(Self.near) { b[4] = b[5] }
            } else if kind == 2 {
                b[2] *= exp(-dt * 1.5)
                b[3] += (7 - b[3]) * (1 - exp(-dt * 2.2))
            } else {
                b[3] *= exp(-dt * 0.7)
                b[2] *= exp(-dt * 1.2)
            }
            bits[i] = b
        }
        for i in 0..<Self.puffMost where puffs[i][3] < puffs[i][4] {
            var p = puffs[i]
            // The howl takes every other breath with it.
            p[3] += dt * (ending >= 0 && hushed < 0 && p[6] == 0 ? 2.4 : 1)
            if p[7] == 1 {
                // It hangs from the mouth as it comes out, then the air takes it back over the ruff.
                p[0] = lips.x; p[1] = lips.y
                if p[3] > 0.12 { p[7] = 0 }
            } else {
                p[2] += (9 + 0.17 * abs(speed) - p[2]) * (1 - exp(-dt * 6))
                p[0] -= (speed * 0.86 + 3) * dt
                p[1] -= p[2] * dt
            }
            puffs[i] = p
        }
        if let m = met {
            if m.age >= 0 { met = (m.kind, m.x, m.age + dt) }
            if m.x - gone < -40 { met = nil }
        }
        if let b = bough {
            if b.age >= 0 { bough = (b.x, b.age + dt) }
            if b.x - gone < -50 { bough = nil }
        }
        if howling >= 0 {
            howling += dt
            if hushed >= 0 { hushed += dt }
            over = min(max(over + dt * (lips.y > self.mouth.y + 14 ? 1.6 : -5), 0), 1)
            sway += dt * (hushed < 0 ? 1 : max(1 - hushed * 2.4, 0.16))
        }
    }

    private func throwBit(_ x: Float, _ y: Float, _ across: Float, _ down: Float, _ life: Float, _ kind: Int, after: Float = 0) {
        bits[nextBit] = SIMD8(x, y, across, down, -after, life, Float(kind), Float(bitNumber & 1023))
        nextBit = (nextBit + 1) % Self.bitMost
        bitNumber += 1
    }

    // MARK: Painting

    @inline(__always)
    private func dot(_ f: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ kind: Float, _ hue: Int, _ step: Int, over: Bool = true) {
        // Nothing stands on the frame's edges, and toward the sides it goes down in steps.
        let edge = min(x, columns - 1 - x)
        guard edge >= 1, y >= 29, y < rows - 1, touchedCount < touchedMost else { return }
        let s = min(step, edge >> 1)
        guard s >= 0 else { return }
        let i = y * columns + x
        if !over && f[i] > 0 { return }
        f[i] = kind + Float(hue * 8 + s)
        touched[touchedCount] = Int32(truncatingIfNeeded: i)
        touchedCount += 1
    }

    /// Everything that glows, painted into the grid at `f`: call it once a frame. It clears what it
    /// painted the frame before.
    func paint(_ f: UnsafeMutablePointer<Float>, voice: TalkTrail? = nil, from tail: Int = 0) {
        for n in 0..<touchedCount { f[Int(touched[n])] = 0 }
        touchedCount = 0
        if howling >= 0 { paintCurtains(f) }
        paintSnow(f, 0)
        paintTrail(f)
        if hole.age >= 0 { paintHole(f) }
        if let voice { paintVoice(f, voice, from: tail) }
        paintSnow(f, 1)
        paintBreath(f)
        paintBits(f)
        paintSnow(f, 2)
    }

    /// A print, eight across and five deep, seen from a little above: 1 the pad, 2 the inner toes, 3
    /// the outer ones.
    private static let mark: [(x: Int, y: Int, part: Int)] = [
        (-3, -1, 1), (-2, -1, 1), (-4, 0, 1), (-3, 0, 1), (-2, 0, 1), (-1, 0, 1), (-3, 1, 1), (-2, 1, 1),
        (2, -1, 2), (3, -1, 2), (2, 1, 2), (3, 1, 2), (0, -2, 3), (1, -2, 3), (0, 2, 3), (1, 2, 3),
    ]
    /// The light it throws on the snow round it: how far each row runs either side, rows -4 to 4, for
    /// three sizes.
    private static let pool: [[Int]] = [[0, 0, 4, 6, 6, 6, 4, 0, 0], [0, 0, 6, 8, 9, 8, 6, 0, 0], [0, 5, 8, 10, 11, 10, 8, 5, 0]]

    private func paintTrail(_ f: UnsafeMutablePointer<Float>) {
        for i in 0..<Self.printMost where prints[i].there {
            let p = prints[i]
            let x = p.x - gone, y = (p.side == 0 ? Self.near : Self.far) + 1
            guard x > -8, x < columns + 8 else { continue }
            var pad = -1, toes = -1, band = 0, pool = -1, floor = 0
            if p.woke < 0 {
                // Still dark: at the edge of the wolf's light there is only the hollow of it.
                let off = Float(x) - nose.x
                if off < wake + 20 { pad = off < wake + 10 ? 1 : 0; toes = pad; band = 4 }
            } else if p.last {
                // The brightest of them all, until its light goes up with the howl.
                let spent = howling < 0 ? 0 : howling < 0.16 ? 1 : howling < 0.36 ? 2 : 3
                pad = [7, 6, 5, 4][spent]; toes = pad; band = [0, 0, 1, 2][spent]
                pool = p.woke < 0.08 ? 1 : spent < 2 ? 2 : 1; floor = spent < 2 ? 2 : 1
            } else if p.woke < 0.05 { pad = 4; band = 2
            } else if p.woke < 0.10 { pad = 5; toes = 3; band = 1; pool = 0
            } else if p.woke < 0.30 || p.pressed < 0.12 { pad = 7; toes = 7; band = 0; pool = 2; floor = 2
            } else {
                // Cooling, a band at a time; the toes go first.
                let c = p.cooled
                func at(_ c: Float) -> (Int, Int) {
                    c < 0.7 ? (1, 6) : c < 1.5 ? (1, 5) : c < 2.3 ? (2, 5) : c < 3.0 ? (3, 4) : c < 3.6 ? (4, 3) : c < 4.1 ? (4, 2) : (4, 1)
                }
                let a = at(c), b = at(c + 0.18)
                band = a.0; pad = a.1; toes = b.0 == a.0 ? b.1 : max(a.1 - 1, 0)
                pool = c < 0.5 ? 1 : c < 1.5 ? 0 : -1; floor = c < 0.5 ? 1 : 0
            }
            if pool >= 0 {
                let rows = Self.pool[pool], inner = Self.pool[max(pool - 1, 0)], core = pool > 0
                for r in 0..<9 where rows[r] > 0 {
                    for d in -rows[r]..<rows[r] {
                        let deep = core && d >= -inner[r] && d < inner[r]
                        dot(f, x + d, y + r - 4, Self.behind, 6, floor + (deep ? 1 : 0), over: false)
                    }
                }
            }
            guard pad >= 0 else { continue }
            for m in Self.mark {
                let step = m.part == 1 ? pad : toes
                if step >= 0 { dot(f, x + m.x, y + m.y, Self.behind, band, step) }
            }
        }
    }

    /// The hole it digs, and the light that stands up out of it.
    private func paintHole(_ f: UnsafeMutablePointer<Float>) {
        let x = hole.x - gone, y = Self.near + 1
        let open = hole.open
        let deep = min(1 + Int(hole.age * 7), 5)
        // Once it is open its light stands before whatever grows there, and behind the wolf.
        let layer = open >= 0 ? Self.middle : Self.behind
        // Snow heaped behind it, lit by what is under it.
        for d in 0..<(3 + deep) { dot(f, x - 6 - d, y, layer, 6, open >= 0 ? 3 : 1); if d > 0 && d < deep { dot(f, x - 6 - d, y - 1, layer, 6, open >= 0 ? 4 : 2) } }
        let cool = open < 0 ? 0 : open < 1.3 ? 0 : open < 2.0 ? 1 : open < 2.8 ? 2 : 3
        for d in -deep...deep {
            let step = open < 0 ? 2 + deep / 2 : 7 - cool
            dot(f, x + d, y, layer, open < 0 ? 2 : cool, step)
            if abs(d) < deep { dot(f, x + d, y + 1, layer, open < 0 ? 2 : cool, step - (open < 0 ? 0 : 1)) }
        }
        guard open >= 0, open < 1.25 else { return }
        let rise = ease(open / 0.16) * (1 - ease((open - 0.75) / 0.5))
        let high = Int((17 * rise).rounded())
        guard high > 0 else { return }
        // Four shafts, leaning apart from under the snow, with the dark between them.
        for (lean, wide, most) in [(-0.62, 0.13, 10), (-0.16, 0.17, 17), (0.26, 0.12, 13), (0.72, 0.12, 8)] as [(Float, Float, Int)] {
            for j in 1...max(min(high, most), 1) {
                let u = Float(j) / Float(most), from = Float(j) + 2.5
                let a = Int((from * (lean - wide)).rounded()), b = Int((from * (lean + wide)).rounded())
                let band = u < 0.22 ? 0 : u < 0.5 ? 1 : u < 0.76 ? 2 : 3
                for d in a...max(b, a) { dot(f, x + d, y - j, layer, band, max(6 - Int(u * 4.4), 1)) }
            }
        }
    }

    private func paintSnow(_ f: UnsafeMutablePointer<Float>, _ layer: Int) {
        let count = [26, 30, 11][layer]
        let pace = [0.45, 0.8, 1.35][layer], fall: Float = [5.5, 8.5, 13][layer]
        let wideAcross = columns + 12, high: Float = 44
        let kind = layer == 0 ? Self.behind : layer == 1 ? Self.middle : Self.front
        for i in 0..<count {
            let h = Self.hash(i, 40 + layer), g = Self.hash(i, 44 + layer)
            let along = Double(h % (wideAcross * 8)) / 8 - Double(gone) * pace - Double(wind) * (0.7 + 0.1 * Double(g % 7))
            let x = Int(along - (along / Double(wideAcross)).rounded(.down) * Double(wideAcross)) - 6
            var y = Float(g % 440) / 10 + clock * fall * (0.8 + 0.05 * Float(h % 8))
            y = y.truncatingRemainder(dividingBy: high) + 27
            let row = Int(y)
            guard row < Self.near + (layer == 2 ? 3 : 0) else { continue }
            let dx = (Float(x) - light.x) / (wide + 6), dy = (y - light.y) / 27
            let r = (dx * dx + dy * dy).squareRoot() / max(strength, 0.1)
            var step = r < 0.45 ? 3 : r < 0.75 ? 2 : r < 1.0 ? 1 : r < 1.18 ? 0 : -1
            if layer == 1 { step += 1 } else if layer == 2 { step += 1 }
            guard r < 1.18, step >= 0 else { continue }
            // Round the curtains it takes their color.
            let hue = howling > 0.4 && row < 50 ? 6 : 5
            dot(f, x, row, kind, hue, step, over: false)
            if layer == 2 && h % 3 == 0 && step > 1 { dot(f, x + 1, row, kind, hue, step - 1, over: false) }
        }
    }

    /// A breath as it comes out, swells and thins away, six drawings of it: from its near end at the
    /// mouth, a digit for each pixel's step.
    private static let plume: [[(x: Int, y: Int, step: Int)]] = [
        ["5", "65"],
        [".55", "6655", ".5"],
        ["..44", ".5554", "66554", ".544"],
        ["...33.3", "..4444", ".455443", "55.5443.3", "..444"],
        ["...33..2", "..3443.32", "3444.4432", ".34.44333", "...33..2"],
        ["....2..2", ".2..33..22", "233.2.332", "...233.2", "..2"],
        [".1....2", "2...22...1", ".12..2.2", "....1"],
    ].map { (rows: [String]) in
        rows.enumerated().flatMap { r, row in
            row.enumerated().compactMap { c, ch in ch.wholeNumberValue.map { (x: c, y: r - rows.count / 2, step: $0) } }
        }
    }

    private func paintBreath(_ f: UnsafeMutablePointer<Float>) {
        for n in 0..<Self.puffMost {
            let p = puffs[(nextPuff + n) % Self.puffMost]
            guard p[3] < p[4] else { continue }
            let u = p[3] / p[4]
            let k = u < 0.06 ? 0 : u < 0.14 ? 1 : u < 0.28 ? 2 : u < 0.46 ? 3 : u < 0.66 ? 4 : u < 0.86 ? 5 : 6
            let x = Int(p[0].rounded()) + 2, y = Int(p[1].rounded())
            for m in Self.plume[k] {
                let howl = p[6] == 1
                dot(f, x + m.x, y + (p[5] == 1 ? -m.y : m.y), Self.middle, howl ? (k < 2 ? 0 : 1) : 5, m.step + (howl ? 1 : 0))
            }
        }
    }

    private func paintBits(_ f: UnsafeMutablePointer<Float>) {
        for i in 0..<Self.bitMost {
            let b = bits[i]
            guard b[4] >= 0, b[4] < b[5] else { continue }
            let u = b[4] / b[5], x = Int(b[0].rounded()), y = Int(b[1].rounded())
            switch Int(b[6]) {
            case 0:
                let band = u < 0.16 ? 0 : u < 0.4 ? 1 : u < 0.62 ? 2 : u < 0.82 ? 3 : 4
                dot(f, x, y, Self.middle, band, u < 0.16 ? 7 : u < 0.4 ? 6 : u < 0.62 ? 5 : u < 0.82 ? 4 : 2)
            case 2:
                dot(f, x, y, Self.middle, 5, u < 0.3 ? 7 : u < 0.55 ? 5 : u < 0.8 ? 3 : 2)
            case 3:
                let step = u < 0.5 ? 5 : 4
                dot(f, x, y, Self.front, 5, step); dot(f, x + 1, y, Self.front, 5, step)
                dot(f, x, y + 1, Self.front, 5, step - 1); dot(f, x + 1, y + 1, Self.front, 5, step - 1)
            default:
                dot(f, x, y, Self.front, 5, u < 0.45 ? 5 : u < 0.8 ? 4 : 3)
            }
        }
    }

    /// The howl. The breath going up from its mouth opens into two curtains, the wide one
    /// in front of the wolf and a smaller one behind it: a hard bright hem, folds that hang from it
    /// upward and lean into each other, green to violet by night and gold to violet at dusk. Their
    /// tops are lost in the island's own black.
    private func paintCurtains(_ f: UnsafeMutablePointer<Float>) {
        let t = howling
        let opened = ease((t - 0.02) / 0.52)
        let quiet = hushed < 0 ? 0 : ease(hushed / 0.6)
        let mx = Int(mouth.x), my = mouth.y
        guard opened > 0 else { return }
        for side in 0..<2 {
            let span: Float = side == 0 ? 50 : 34
            let out = Int((span * opened).rounded())
            guard out > 1 else { continue }
            // Behind its head only scraps of it would show, over the muzzle and between the ears.
            let from = side == 0 ? 0 : Int(14 * (1 - over))
            guard from < out else { continue }
            for d in from..<out {
                let x = side == 0 ? mx + 2 + d : mx + 1 - d
                guard x > 1, x < columns - 2 else { break }
                let u = Float(d) / span, w = Float(side == 0 ? d : -d)
                // The ends thin out. From its mouth the front one comes down quickly to its full height; the
                // one behind comes from over its back.
                let end = ease(Float(out - d) / 14), start = side == 0 ? min(Float(d) / 9 + 0.16, 1) : min(Float(d) / 7 + 0.3, 1)
                let fall = side == 0 ? 15.5 * (1 - exp(-Float(d) / 8)) : 13 * ease(u * 1.25)
                let hem = my + 2 + fall + 2.3 * sin(w * 0.15 - sway * 1.0) + 1.2 * sin(w * 0.37 + sway * 0.7)
                // Folds: where the curtain turns edge on to us it is brighter and taller. Finer rays run
                // through them.
                let lean = 1.7 * sin(w * 0.115 + sway * 0.55)
                let fold = 0.5 + 0.5 * sin(w * 0.44 + lean - sway * 1.15)
                let ray = sin(w * 1.27 + 2.1 * lean - sway * 0.8)
                let bright = fold > 0.72 ? 0 : fold > 0.36 ? (ray > 0.62 ? 0 : 1) : (ray > 0.70 ? 1 : 2)
                // Its top stays under the island's black, lower between the folds, so it is never cut off.
                let room = hem - 31 - 3.5 * (1 - fold) - 1.5 * max(-ray, 0) - 1.2 * (1 + sin(w * 0.83 + sway * 0.4))
                let tall = min((11 + 10 * fold + 2.4 * ray) * (0.08 + 0.92 * end) * start * (1 - 0.12 * quiet), max(room, 0))
                let down = bright + (end < 0.35 ? 1 : 0) + (quiet > 0.12 + 0.76 * u ? 1 : 0)
                let foot = Int(hem.rounded()), top = Int(tall.rounded())
                guard top > 1 else { continue }
                for j in 0..<top {
                    let v = Float(j) / Float(top)
                    var band: Int, step: Int
                    if j == 0 { band = 7; step = 4 } else if v < 0.16 { band = bright == 0 ? 0 : 1; step = 7 } else if v < 0.38 { band = 1; step = 6 } else if v < 0.60 { band = 2; step = 5 } else if v < 0.82 { band = 3; step = 4 } else { band = 4; step = 3 }
                    step -= down
                    if step < 1 { step = 1 }
                    if bright == 2 && band == 0 { band = 1 }
                    dot(f, x, foot - j, Self.behind, band, step)
                }
            }
        }
    }

    /// The voice in the message bar: a curtain of the sky's light over the snow the wolf has crossed,
    /// hanging where each word was said and as tall as it was loud. It's the howl's: a bright hem,
    /// folds that turn slowly, tops that go to the hour's last color. Between words only the hem is left.
    private func paintVoice(_ f: UnsafeMutablePointer<Float>, _ voice: TalkTrail, from tail: Int) {
        for x in 0..<max(min(tail, columns), 0) {
            guard let laid = voice.soft(x + gone) else { continue }
            let w = Float(x + gone), away = Float(tail - x), old = away / Float(max(tail, 1))
            let hem = 59.0 + 1.3 * sin(w * 0.11 - clock * 0.9) + 0.7 * sin(w * 0.29 + clock * 0.6)
            let lean = 1.7 * sin(w * 0.115 + clock * 0.5)
            let fold = 0.5 + 0.5 * sin(w * 0.44 + lean - clock * 1.1)
            let ray = sin(w * 1.27 + 2.1 * lean - clock * 0.8)
            let bright = fold > 0.72 ? 0 : fold > 0.36 ? (ray > 0.62 ? 0 : 1) : (ray > 0.70 ? 1 : 2)
            let tall = laid.said * min(away / 10, 1) * Self.voiceReach * (0.74 + 0.20 * fold + 0.06 * ray)
            let foot = Int(hem.rounded()), top = Int(tall.rounded())
            // It fades as it goes back, a step at a time.
            let down = bright + Int(old * 2.6)
            if top < 2 {
                dot(f, x, foot, Self.middle, old < 0.4 ? 2 : 3, max(4 - Int(old * 3), 1))
                continue
            }
            for j in 0..<top {
                let v = Float(j) / Float(top)
                var (band, step) = j == 0 ? (7, 4) : v < 0.16 ? (bright == 0 ? 0 : 1, 7) : v < 0.38 ? (1, 6) : v < 0.60 ? (2, 5) : v < 0.82 ? (3, 4) : (4, 3)
                step = max(step - down, 1)
                if bright == 2 && band == 0 { band = 1 }
                dot(f, x, foot - j, Self.middle, band, step)
            }
        }
    }
    /// How far up the voice reaches at its loudest, art pixels.
    private static let voiceReach: Float = 27

    // MARK: The field

    /// Writes the lights and the pieces, once a frame.
    func write(_ f: UnsafeMutablePointer<Float>, scroll: Double) {
        f[0] = light.x; f[1] = light.y; f[2] = wide; f[3] = strength; f[4] = rest
        f[5] = glow.at.x.rounded(); f[6] = glow.at.y.rounded(); f[7] = glow.level.rounded(); f[8] = Float(glow.band)
        f[9] = mouth.x + 12; f[10] = mouth.y - 4
        f[11] = howling < 0.12 ? 0 : howling < 0.3 ? 2 : hushed < 0 ? 3 : 2
        let o = f + 12
        for s in 0..<Self.slots { o[s * 4] = 0 }
        func set(_ s: Int, _ piece: Int, _ x: Int, _ y: Int, _ layer: Int, _ over: Bool = false) {
            let p = o + s * 4
            p[0] = Float(piece + 1); p[1] = Float(x); p[2] = Float(y); p[3] = Float(layer + (over ? 4 : 0))
        }
        guard rest > 0.02 else { return }
        // Everything stands in the world and comes in past the right edge, where no light reaches. The
        // far things go by slower and the near ones faster, no two in step.
        func layer(_ first: Int, _ count: Int, pace: Double, gap: Int, start: Int, depth: Int, _ pick: (Int) -> (piece: Int, top: Int, turns: Bool)) {
            let slid = Int((Double(gone) * pace).rounded(.down))
            func at(_ i: Int) -> Int { start + i * gap + Self.hash(i, 90 + first) % (gap / 3) }
            var i = max((slid - start) / gap - 1, 0)
            while at(i) + 48 < slid { i += 1 }
            for s in 0..<count {
                let x = at(i + s)
                guard x - slid < columns else { break }
                // Where a step has brought something, nothing else stands.
                if depth == 1 && x + 30 > clearFrom && x < clearTo { continue }
                let p = pick(i + s)
                set(first + s, p.piece, x - slid, p.top, depth, p.turns)
            }
        }
        layer(0, 2, pace: 0.5, gap: 118, start: 46, depth: 0) { i in
            switch i % 4 {
            case 0: (Piece.farBirches, 27, false)
            case 1: (Piece.farSpruces, 27, i % 8 > 3)
            case 2: (Piece.cones, 31, i % 8 > 3)
            default: (Piece.farBirches, 26, true)
            }
        }
        layer(2, 3, pace: 1, gap: 74, start: 118, depth: 1) { i in
            let b = Self.bank
            return switch i % 10 {
            case 0: (Piece.birch, b - 32, false)
            case 1: (Piece.reeds, b - 23, false)
            case 2: (Piece.spruce, b - 25, false)
            case 3: (Piece.fence, b - 18, false)
            case 4: (Piece.birches, b - 32, false)
            case 5: (Piece.stump, b - 11, i % 20 > 9)
            case 6: (Piece.drift, b - 5, i % 20 > 9)
            case 7: (Piece.broken, b - 24, i % 20 > 9)
            case 8: (Piece.bracken, b - 10, false)
            default: (Piece.boulder, b - 12, i % 20 > 9)
            }
        }
        if let m = met {
            switch m.kind {
            case .log: set(5, Piece.log, m.x - gone - 3, Self.near - 9, 1)
            case .bough: break
            case .hare:
                let a = m.age
                let up = a < 0 ? Piece.hareGone : a < 0.07 ? Piece.hareHalf : a < 0.55 ? Piece.hare : a < 1.0 ? Piece.hareTurned : a < 1.12 ? Piece.hare : a < 1.18 ? Piece.hareHalf : Piece.hareGone
                set(5, up, m.x - gone, Self.bank - 12, 1)
            }
        }
        if let b = bough {
            if b.age < 0 {
                set(6, Piece.bough, b.x - gone, 33, 1)
            } else {
                // It springs up past its place and settles, a pixel at a time.
                let a = b.age
                if a < 0.07 { set(6, Piece.boughHalf, b.x - gone, 33, 1); return }
                let y = 33 - 3 * (1 - exp(-a * 9)) - 3.4 * exp(-a * 3.2) * sin(a * 15)
                set(6, Piece.boughBare, b.x - gone, Int(y.rounded()), 1)
            }
        }
    }
}

private func ease(_ x: Float) -> Float {
    let t = min(max(x, 0), 1)
    return t * t * (3 - 2 * t)
}
