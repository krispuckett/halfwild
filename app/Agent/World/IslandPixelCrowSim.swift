import Foundation
import simd

/// Pixel crow's simulation: a raven in pixel art with the night sky inside it, flying through
/// space while the agent works. Its wingtips come apart into starlight; every step it hooks a
/// star and adds it to a constellation it trails; the answer brings it down onto the horn of a
/// thin moon, where it croaks once and lets one star go. Everything here is in art pixels (four
/// of a 3x screen's), the frame's top left at 0, so what the shader draws stays on one grid.
///
/// The world slides left past the raven, faster the longer the agent thinks, a whole art pixel at
/// a time. Each stream is a run of points dropped under a wing every step, aged here and painted
/// into a grid the size of the frame, so the shader reads one cell a pixel.
///
/// It flies as a raven does: a few slow deep strokes, a bank, and a long glide on set wings. It
/// plays one act at a time (`Act`). Every step brings a catch, a different big move each time (a
/// banking snatch with a claw, a roll onto its back, a tuck and drop, a hanging stall): a wind-up,
/// the star hooked on one frame, and the follow through. With no step for a while it picks one
/// up by itself with a quick turn of the bill. Each act is a run of drawn frames (`Cue`) and a
/// path of its own (`Key`), so its timing is written down in one place.
///
/// The frame is hardly taller than the raven with its wings up, so the body gives way to the
/// wings: every frame knows how far it reaches (`reach`), and the body sinks or rises to fit it.
///
/// The field:
///   0      1 once made
///   1      the raven's frame (IslandPixelCrow.metal, pc_frames)
///   2, 3   its body's center, art pixels, whole
///   4      a flash along its edge, 0 to 1: a star caught
///   5      the world's speed, art pixels a second
///   6, 7   the grid's columns and rows
///   8      the art pixel, points
///   9      1 while the star comes up its throat
///   10-53  the dark round it (PixelCrowCosmos)
///   54...  the grid, row by row from the top. 0 nothing; 1 to 63 a stream: its number times 16
///          (0 the near wing's, 1 the far wing's, 2 and 3 its feathers'), plus its light across the
///          stream times 4 (0 inner, 1 the lit top edge, 2 the deep lowest row), plus its heat (0
///          to 3.9); 256 and up a spark (PixelCrowCosmos)
final class IslandPixelCrowSim: TalkSimulation {
    static let rate: Double = 120

    /// One art pixel, points: four pixels of a 3x screen, which every phone with an island has.
    static let art: Float = 4.0 / 3.0
    static let cosmosAt = 10
    static let header = cosmosAt + PixelCrowCosmos.size
    /// Streams: the near wing, the far wing, and two feathers that come away from the
    /// near wing's.
    static let streams = 4
    /// The order they are painted in, back to front: the near wing's goes over the rest.
    static let paintOrder = [1, 2, 3, 0]
    /// Points a stream holds, a little over three seconds of steps.
    static let capacity = 400
    /// What each point keeps: x, y, drift, age, life, starting heat, 1 where a stream starts (2
    /// one let go early), and how deep it may get.
    static let stride = 8
    /// How deep each stream is where it leaves the wing, art pixels; it tapers to a thread.
    static let depth: [Float] = [4.0, 2.7, 1.3, 1.3]

    /// A frame and how long it is held, in sixtieths of a second.
    typealias Cue = (frame: Int, ticks: Int)

    // BEGIN TIPS
    /// The raven's frames by name, the first of each run. A wingbeat's frame is
    /// `(roll * 3 + pitch) * 12 + beat`, roll and pitch 0, 1, 2 (roll 0 leans away, 2 toward us;
    /// pitch 0 down, 2 up), beat 0 to 9, then the smears.
    enum Pose {
        static let smearDown = 10, smearUp = 11
        static let glideL = 108, glideC = 110, glideR = 112, tuck = 114, drop = 116, roll = 120, back = 124
        static let bill = 132, claw = 137, hang = 142, spot = 147, swing = 149, brake = 151, reach = 154
        static let touch = 155, fold = 157, shrug = 161, ruffle = 164, stand = 166, standBlink = 167, breath = 168
        static let lean = 169, croak = 171, hold = 175, cock = 177, cockBlink = 179, turn = 180, us = 181
        static let usBlink = 182, tilt = 183, tiltBlink = 184, behind = 185, behindBlink = 187, up = 188, stretch = 189
    }
    /// The wingtip nearer us, from the body's center (art pixels, y down), for every frame.
    static let near: [SIMD2<Float>] = [
        [-12.6, -24.2], [-14.6, -19.6], [-21.6, -7.9], [-25.4, 2.8], [-27.6, 12], [-28.7, 16.7], [-28.7, 13.8], [-29.7, 7.7], [-30.2, 1.5], [-24.5, -13.2],
        [-27.6, 12], [-24.5, -13.2], [-16.4, -24.6], [-18.8, -21], [-24.7, -8.9], [-27.2, 2.4], [-27.9, 12.5], [-27.7, 18.3], [-27.3, 16.5], [-28.9, 10.5],
        [-30.7, 3.5], [-27.5, -12.9], [-27.9, 12.5], [-27.5, -12.9], [-19.4, -23.7], [-22.8, -21.5], [-27.7, -9.2], [-28.8, 2.5], [-28.1, 13.1], [-26.6, 19.7],
        [-25.6, 19.1], [-27.7, 13.4], [-30.8, 5.9], [-30.1, -11.9], [-28.1, 13.1], [-30.1, -11.9], [-14.1, -15.7], [-17.1, -12.7], [-24.3, -1.2], [-26.8, 9.2],
        [-27.5, 17.6], [-24.4, 18.8], [-27.2, 16.7], [-28.8, 10.8], [-30.5, 5.9], [-27.3, -7.3], [-27.5, 17.6], [-27.3, -7.3], [-17.6, -16.8], [-20.2, -13.6],
        [-26.7, -1.9], [-27.6, 9.2], [-26.9, 18.5], [-21.5, 19.3], [-25.1, 19.7], [-27.4, 13.9], [-30.3, 8.3], [-29.6, -6.7], [-26.9, 18.5], [-29.6, -6.7],
        [-21.3, -17.4], [-23.9, -14.2], [-28.9, -2], [-28.4, 9.5], [-26.2, 19.3], [-19.6, 20.2], [-21.1, 20.8], [-25.6, 16.9], [-29.8, 10.8], [-31.6, -5.6],
        [-26.2, 19.3], [-31.6, -5.6], [-16.2, -9.8], [-18.3, -6], [-25.8, 5.4], [-27.2, 15.3], [-22.2, 19.1], [-19, 18.7], [-25, 18.9], [-27.3, 13.3],
        [-30.2, 10], [-28.3, -1.3], [-22.2, 19.1], [-28.3, -1.3], [-18.6, -10.4], [-20.4, -6.7], [-27.2, 5.1], [-27.1, 15.7], [-21, 20.1], [-16.3, 19.3],
        [-19.1, 19.1], [-25.4, 16.7], [-29.3, 12.6], [-29.8, -0.4], [-21, 20.1], [-29.8, -0.4], [-22.2, -11.1], [-22.8, -7], [-29.1, 5.3], [-27, 16.2],
        [-20.1, 21.3], [-14.5, 20.5], [-15.7, 20.1], [-23.1, 19.8], [-28, 15.3], [-32.2, 0.9], [-20.1, 21.3], [-32.2, 0.9], [-31.1, 5.7], [-31.4, 5.6],
        [-31.2, 10.6], [-31.4, 10.6], [-27.1, 13.6], [-26.8, 13.4], [-30.2, 6.8], [-13.5, -3.9], [-11.6, -8.7], [-10.3, -10.5], [-11.1, -9.5], [-31.6, 5.3],
        [-24.7, 15.7], [-18.9, 18], [-9.8, 19.6], [13.8, -3.1], [18.9, -24.1], [17.5, -24.9], [13.5, 1.2], [19.4, -23], [4.7, -19.7], [-8.3, -20.3],
        [-14.5, -22.9], [-28.5, -0.6], [-22.6, -21.5], [-23.8, -0.5], [-26.2, 17.8], [-18.8, 18.9], [-26.7, 18.2], [-20.7, -24], [-18.8, -22.8], [-27.6, -21.8],
        [-28.2, -20.5], [-29.8, -6.8], [-33.6, -19.6], [-35.8, -12.7], [-37.4, -10], [-34.7, -15.4], [-23.2, -19.4], [-31.2, 7], [-30.9, 2.7], [-32.6, -15.1],
        [-34.6, -14.3], [-36, -12.5], [-38.2, -6.6], [-37.3, -0.3], [-35.9, -6.6], [-29.7, -15], [-27.8, -8.8], [-21.9, 8.4], [-18, 18], [-12.5, 13.7],
        [-12.1, 13.6], [-13.1, 11.6], [-12.5, 12.8], [-11.9, 14.1], [-12.1, 13.6], [-12.1, 13.6], [-11.9, 14.1], [-11.9, 14.1], [-11.9, 14.1], [-12.5, 12.7],
        [-13.2, 11.8], [-13.3, 10.3], [-13.5, 9.6], [-13.6, 8.8], [-13.6, 8.8], [-12.5, 12.7], [-13.2, 10.8], [-12.3, 13.2], [-12.3, 13.2], [-12.3, 13.2],
        [-11.7, 14.3], [-11.7, 14.3], [-11.7, 14.3], [-11.7, 14.3], [-11.7, 14.3], [-11.7, 14.3], [-11.6, 14.5], [-11.6, 14.5], [-11.7, 14.3], [-20.1, 12.4],
        [-26, -7.3], [-25.1, -12.7], [-23.4, 5.6],
    ]
    /// The other wingtip. On its perch there is none: the wing is shut.
    static let far: [SIMD2<Float>] = [
        [20.7, -24.5], [22.1, -21.8], [23.1, -16.6], [21.7, -8.6], [16.4, 2.4], [6.8, 10.5], [-2.6, 8.9], [-1.3, -0.2], [6.1, -8.6], [14.4, -18.1],
        [16.4, 2.4], [14.4, -18.1], [19.2, -23.4], [21.5, -21.6], [23.3, -16.1], [23.1, -7.6], [19.1, 4.2], [10.4, 13.2], [0.7, 12.4], [1.2, 3.4],
        [7.8, -5.7], [14.7, -16.4], [19.1, 4.2], [14.7, -16.4], [17.6, -21.8], [21, -21.1], [23.5, -15.6], [24.5, -6.8], [21.9, 5.5], [14.2, 15.3],
        [4.3, 15.4], [4.1, 6.7], [9.7, -2.9], [15.2, -14.6], [21.9, 5.5], [15.2, -14.6], [16.9, -24.7], [19.8, -25], [22.8, -22.2], [22.6, -14.8],
        [18.7, -3.9], [9.4, 4.3], [0.4, 4.6], [0.8, -4.5], [7.3, -13.6], [14.1, -23.2], [18.7, -3.9], [14.1, -23.2], [15.2, -24.8], [18.1, -24.7],
        [22, -22.1], [23, -14.2], [20.7, -2.5], [11.7, 6.1], [3.4, 8], [2.8, -1.1], [8.2, -11], [13.6, -21.8], [20.7, -2.5], [13.6, -21.8],
        [14, -25.1], [17.1, -25], [21.3, -21.9], [23.5, -13.6], [22.7, -1.3], [14.1, 7.4], [6.4, 10], [5.2, 2], [9.5, -8.4], [13.3, -20.3],
        [22.7, -1.3], [13.3, -20.3], [15.1, -24.9], [17.5, -24.7], [21.8, -24.5], [22.6, -17.9], [17, -6.3], [9.6, 1.2], [1.6, 2.1], [1.5, -6.9],
        [7.4, -16.2], [13.2, -24.7], [17, -6.3], [13.2, -24.7], [12.9, -24.7], [15.5, -24.6], [20.6, -24.6], [22.5, -17.5], [18.3, -5.3], [11.2, 2.6],
        [4.2, 4.4], [3.2, -3.7], [7.9, -13.7], [12.2, -23.7], [18.3, -5.3], [12.2, -23.7], [11.6, -25.7], [13.9, -24.6], [19.8, -24.9], [22.5, -17.1],
        [19.9, -4.6], [13.2, 3.8], [6.5, 6.2], [5.3, -0.6], [8.8, -11.2], [11.8, -23], [19.9, -4.6], [11.8, -23], [22.9, -19.9], [22.9, -20.1],
        [21.7, -24.1], [21.7, -24.4], [18.1, -24.9], [17.8, -24.7], [-3.8, -7.2], [-13.5, -3.9], [-11.6, -8.7], [-10.3, -10.5], [-11.1, -9.5], [9.6, -18.1],
        [13.9, -24.9], [-11.2, -23.1], [-15.7, -20], [-26.4, -6.9], [-27.2, 5.6], [-24.4, 1.7], [-16.2, 20.4], [-28, 9.4], [-19.6, 20.7], [-13.2, 19.5],
        [-6.6, 15.7], [16.6, -16.4], [16.5, -24.6], [22, -24.8], [23.1, -19], [14.6, -2], [6.3, 3.4], [16.6, -22.5], [13.3, -12.6], [14.2, -20.5],
        [16.6, -22.9], [13.7, -16.4], [15.5, -20.9], [18.6, -14.3], [23.7, -11.8], [15.1, -16.9], [9, -15.7], [22.1, -23.1], [22.3, -22.5], [18.1, -20.4],
        [14.7, -16.6], [20.5, -18.5], [26.5, -8.4], [30.9, -2.3], [19.6, -9.2], [0, 0], [0, 0], [-1.7, 8.5], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0],
    ]
    /// The point of the bill; open, the middle of the gape.
    static let bill: [SIMD2<Float>] = [
        [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5], [19.5, 2.5],
        [19.5, 2.5], [19.5, 2.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5],
        [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [19.5, 1.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5],
        [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5],
        [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [19.5, 3.5], [18.5, 1.5], [18.5, 1.5],
        [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5],
        [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5], [18.5, -0.5],
        [18.5, -0.5], [18.5, -0.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5],
        [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 3.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5],
        [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5],
        [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [17.5, -0.5], [18.5, 1.5], [18.5, 1.5],
        [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [18.5, 1.5], [19.5, 0.5], [20.5, 1.5], [18.5, 9.5], [17.5, 10.5], [18.5, 9.5], [17.5, 8.5],
        [18.5, 3.5], [18.5, -0.5], [18.5, 1.5], [18.5, 5.5], [19.5, 5.5], [19.5, 5.5], [19.5, 4.5], [19.5, 5.5], [21.5, 2.5], [20.5, 0.5],
        [20.5, -0.5], [19.5, 3.5], [15.5, -4.5], [20.5, 0.5], [22.5, 2.5], [20.5, 3.5], [18.5, 1.5], [18.5, -0.5], [16.5, -0.5], [15.5, -0.5],
        [16.5, 1.5], [18.5, 0.5], [15.5, -6.5], [13.5, -8.5], [13.5, -8.5], [11.5, -4.5], [17.5, 1.5], [19.5, 0.5], [16.5, 5.5], [14.5, -0.5],
        [12.5, -3.5], [10.5, -5.5], [11.5, -4.5], [11.5, -4.5], [12.5, -4.5], [14.5, -1.5], [16.5, 3.5], [20.5, -0.5], [19.5, -2.5], [18.5, -3.5],
        [18.5, -5.5], [17.5, -4.5], [16.5, -5.5], [17.5, -5.5], [18.5, -5.5], [19.5, -5.5], [17.5, -5.5], [17.5, -5.5], [17.5, -5.5], [18.5, -4.5],
        [20.5, -1.5], [21.5, -5.5], [21.5, -4.5], [22.5, -3.5], [23.5, -4.5], [18.5, -4.5], [20.5, -3.5], [16.5, 0.5], [17.5, -1.5], [17.5, -1.5],
        [13.5, -2.5], [7.5, 0.5], [7.5, 0.5], [10.5, 0.5], [10.5, 0.5], [5.5, 0.5], [1.5, -5.5], [1.5, -5.5], [15.5, -9.5], [18.5, -4.5],
        [18.5, -4.5], [19.5, -2.5], [18.5, -4.5],
    ]
    /// The claws; on its perch, the toes. (0, 0) where they are tucked away.
    static let claw: [SIMD2<Float>] = [
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0],
        [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [8.5, 10.5], [14.5, 10.5], [16.5, 9.5],
        [13.5, 10.5], [7.5, 9.5], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [0, 0], [6, 11],
        [9, 11], [12, 13], [11, 13], [11, 13], [11, 13], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14],
        [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14],
        [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14],
        [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14], [0, 14],
        [0, 14], [0, 14], [0, 14],
    ]
    /// The perched frames' toes stand this far below the body's center.
    static let feet: Float = 14
    static let landCues: [Cue] = [
        (Pose.spot, 9), (Pose.spot + 1, 9), (Pose.swing, 5), (Pose.swing + 1, 5), (Pose.brake, 6), (Pose.brake + 1, 4),
        (Pose.brake + 2, 15), (Pose.reach, 5), (Pose.touch, 2), (Pose.touch + 1, 5), (Pose.fold, 4), (Pose.fold + 1, 3),
        (Pose.fold + 2, 2), (Pose.fold + 3, 2), (Pose.shrug, 4), (Pose.shrug + 1, 2), (Pose.shrug + 2, 2), (Pose.ruffle, 2),
        (Pose.ruffle + 1, 2), (Pose.lean, 3), (Pose.lean + 1, 5), (Pose.croak, 2), (Pose.croak + 1, 2), (Pose.croak + 2, 3),
        (Pose.croak + 3, 8), (Pose.croak + 2, 3), (Pose.croak + 1, 2), (Pose.croak, 2), (Pose.lean + 1, 2), (Pose.lean, 2),
        (Pose.cock, 2), (Pose.cock + 1, 18), (Pose.turn, 2), (Pose.tilt, 8), (Pose.tiltBlink, 4), (Pose.tilt, 3),
        (Pose.turn, 2), (Pose.stand, 19),
    ]
    static let perchedCues: [Cue] = [
        (Pose.stand, 60), (Pose.breath, 40), (Pose.stand, 30), (Pose.standBlink, 6), (Pose.stand, 40), (Pose.cock, 3),
        (Pose.cock + 1, 50), (Pose.cockBlink, 6), (Pose.cock + 1, 24), (Pose.cock, 3), (Pose.stand, 50), (Pose.stretch, 5),
        (Pose.stretch + 1, 5), (Pose.stretch + 2, 34), (Pose.stretch + 1, 5), (Pose.stretch + 3, 5), (Pose.fold + 2, 4), (Pose.fold + 3, 4),
        (Pose.shrug, 5), (Pose.shrug + 1, 3), (Pose.stand, 60), (Pose.turn, 3), (Pose.us, 40), (Pose.usBlink, 6),
        (Pose.us, 20), (Pose.behind, 4), (Pose.behind + 1, 50), (Pose.behindBlink, 6), (Pose.behind + 1, 20), (Pose.behind, 4),
        (Pose.us, 3), (Pose.turn, 3), (Pose.stand, 60),
    ]
    /// How far each frame goes above and below the body's center, art pixels.
    static let reach: [SIMD2<Float>] = [
        [-23, 7], [-21, 7], [-16, 7], [-10, 7], [-9, 14], [-9, 18], [-9, 14], [-9, 9], [-10, 7], [-18, 7], [-13, 14], [-18, 7],
        [-23, 6], [-20, 6], [-15, 6], [-9, 6], [-6, 13], [-6, 18], [-6, 16], [-6, 10], [-8, 6], [-16, 6], [-12, 13], [-16, 6],
        [-23, 4], [-21, 4], [-14, 4], [-8, 5], [-7, 13], [-7, 19], [-7, 18], [-7, 12], [-7, 5], [-15, 4], [-11, 13], [-15, 7],
        [-23, 8], [-23, 8], [-21, 8], [-15, 12], [-9, 19], [-9, 19], [-9, 18], [-9, 12], [-14, 8], [-22, 8], [-18, 19], [-22, 9],
        [-23, 6], [-23, 6], [-21, 6], [-14, 11], [-7, 19], [-6, 19], [-6, 19], [-7, 14], [-12, 8], [-21, 6], [-18, 19], [-21, 10],
        [-23, 4], [-23, 4], [-20, 4], [-12, 10], [-7, 19], [-7, 19], [-7, 19], [-7, 16], [-10, 10], [-19, 4], [-18, 19], [-19, 11],
        [-23, 8], [-23, 8], [-23, 9], [-18, 17], [-9, 19], [-9, 19], [-9, 19], [-10, 15], [-16, 11], [-23, 8], [-20, 19], [-23, 13],
        [-23, 6], [-23, 6], [-23, 8], [-17, 16], [-7, 19], [-7, 19], [-7, 19], [-8, 17], [-14, 12], [-23, 6], [-19, 19], [-23, 15],
        [-23, 4], [-23, 4], [-23, 7], [-16, 16], [-7, 19], [-7, 19], [-7, 19], [-7, 19], [-13, 14], [-22, 4], [-19, 19], [-22, 17],
        [-18, 7], [-19, 8], [-23, 12], [-23, 12], [-23, 14], [-23, 15], [-8, 7], [-6, 6], [-13, 10], [-15, 11], [-13, 10], [-17, 9],
        [-23, 16], [-23, 18], [-20, 19], [-7, 11], [-23, 11], [-23, 11], [-7, 20], [-22, 13], [-19, 19], [-21, 19], [-23, 15], [-15, 8],
        [-23, 4], [-23, 7], [-19, 19], [-8, 19], [-7, 18], [-23, 13], [-23, 13], [-23, 12], [-22, 12], [-16, 10], [-22, 16], [-19, 19],
        [-16, 19], [-22, 18], [-20, 3], [-22, 9], [-21, 6], [-18, 12], [-19, 17], [-20, 18], [-15, 20], [-15, 20], [-15, 19], [-18, 15],
        [-12, 14], [-7, 14], [-9, 16], [-10, 16], [-12, 17], [-11, 17], [-12, 17], [-12, 17], [-12, 17], [-12, 17], [-12, 17], [-12, 17],
        [-12, 17], [-11, 15], [-8, 14], [-10, 14], [-9, 14], [-9, 14], [-10, 14], [-11, 15], [-10, 14], [-10, 16], [-11, 16], [-11, 16],
        [-12, 17], [-12, 17], [-12, 17], [-12, 17], [-12, 17], [-12, 17], [-12, 18], [-12, 18], [-12, 17], [-11, 16], [-11, 15], [-16, 14],
        [-11, 15],
    ]
    // END TIPS

    /// A place on an act's path: sixtieths of a second in, how far ahead of its place the raven
    /// is and how far below, art pixels, and how fast the world goes by, 1 its usual pace.
    typealias Key = (tick: Float, ahead: Float, down: Float, pace: Float)
    /// One catch: its frames, its path, the tick the star is hooked, and what hooks it there.
    struct Catch {
        let cues: [Cue]
        let path: [Key]
        let at: Float
        let frame: Int
        let hook: Hook
        /// Where in the wingbeat it flies on from.
        let after: Float
    }
    enum Hook { case bill, claw, wing }

    /// A hard banking snatch: it leans back, wings high, throws its feet out and takes the star on
    /// the claw, then carries it through.
    static let snatch = Catch(
        cues: [(Pose.glideL, 4), (Pose.glideL + 1, 5), (Pose.claw, 7), (Pose.claw + 1, 4), (Pose.claw + 2, 6), (Pose.claw + 3, 6), (Pose.claw + 4, 7)],
        path: [(0, 0, 0, 1), (10, -9, -1, 0.75), (20, 9, 1, 1.5), (27, 13, 2, 1.6), (39, 4, -2, 1.2), (52, 0, 0, 1)],
        at: 21, frame: Pose.claw + 2, hook: .claw, after: 0.86)
    /// Over onto its back for the fun of it, a glide upside down, the star picked off as it comes
    /// by, one stroke the wrong way up, and on over.
    static let over = Catch(
        cues: [(Pose.roll, 5), (Pose.roll + 1, 3), (Pose.roll + 2, 3), (Pose.roll + 3, 3), (Pose.back, 15), (Pose.back + 1, 5), (Pose.back + 2, 5), (Pose.back + 3, 9),
               (Pose.roll + 4, 3), (Pose.roll + 5, 3), (Pose.roll + 6, 3), (Pose.roll + 7, 4)],
        path: [(0, 0, 0, 1), (6, -5, 2, 0.9), (16, 2, -3, 1.2), (32, 9, 2, 1.25), (42, 12, 0, 1.4), (56, 4, -2, 1.2), (70, 0, 0, 1)],
        at: 32, frame: Pose.back + 1, hook: .bill, after: 0.02)
    /// Tucks its wings at the top of a hard stroke, falls, takes the star at the bottom and pulls
    /// out of it.
    static let drop = Catch(
        cues: [(60 + Pose.smearDown, 1), (60 + 4, 3), (60 + 6, 4), (Pose.tuck, 3), (Pose.tuck + 1, 8), (Pose.drop, 4), (Pose.drop + 1, 9), (Pose.drop + 2, 5), (Pose.drop + 3, 6)],
        path: [(0, 0, 0, 1), (8, -3, -5, 0.9), (17, -4, -11, 0.7), (23, 0, -8, 1), (32, 9, 7, 1.9), (37, 12, 8, 1.9), (45, 9, 1, 1.5), (62, 0, 0, 1)],
        at: 33, frame: Pose.drop + 2, hook: .bill, after: 0.0)
    /// Stands on its tail with every feather spread, hangs there while the star drifts onto the
    /// wing, looks at it, and falls away.
    static let hang = Catch(
        cues: [(48 + 9, 3), (48, 3), (Pose.hang, 5), (Pose.hang + 1, 8), (Pose.hang + 2, 11), (Pose.hang + 1, 5), (Pose.hang + 3, 8), (Pose.hang + 4, 5), (Pose.tuck, 3), (Pose.tuck + 1, 5)],
        path: [(0, 0, 0, 1), (8, 7, 0, 0.8), (18, 6, 0, 0.34), (36, -3, 0, 0.30), (46, -6, 0, 0.7), (56, 3, 1, 1.7), (74, 0, 0, 1)],
        at: 23, frame: Pose.hang + 2, hook: .wing, after: 0.0)
    /// A quick turn of the head and shoulders, and the bill has it.
    static let peck = Catch(
        cues: [(Pose.bill, 8), (Pose.bill + 1, 3), (Pose.bill + 2, 3), (Pose.bill + 3, 5), (Pose.bill + 4, 5)],
        path: [(0, 0, 0, 1), (7, -5, -1, 0.85), (12, 9, 1, 1.4), (24, 4, 0, 1.2), (34, 0, 0, 1)],
        at: 11, frame: Pose.bill + 2, hook: .bill, after: 0.58)

    private let columns: Int
    private let rows: Int
    /// What the shader reads (see the layout above). The streams are painted into it when it is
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
    /// The curl of the dark at each column, padded either side for streams just off the frame.
    private let curls: UnsafeMutablePointer<Float>
    private let curlPad = 40
    private var curlNext = false
    private let curlColumns: Int

    /// Every stream point, `stride` floats each, stream after stream.
    private let points: UnsafeMutablePointer<Float>
    private var head = [Int](repeating: 0, count: streams)
    private var live = [Int](repeating: 0, count: streams)
    /// Where each stream is fed from, eased a little.
    private var source = [SIMD2<Float>](repeating: .zero, count: streams)
    private var feeding = [Bool](repeating: false, count: streams)
    /// One stream at a time, column by column: its center, age, heat and depth summed over the
    /// points that fall in each column, then smoothed. `pad` columns spare either side.
    private let pad = 6
    private let lane: Int
    private let sumY: UnsafeMutablePointer<Float>
    private let sumA: UnsafeMutablePointer<Float>
    private let sumH: UnsafeMutablePointer<Float>
    private let sumW: UnsafeMutablePointer<Float>
    /// Each column's heat, for leaning the color steps across the stream.
    private let heatAt: UnsafeMutablePointer<Float>
    private let hits: UnsafeMutablePointer<Float>
    private let soft: UnsafeMutablePointer<Float>
    /// Each column's depth, whole pixels, and the first and last column the stream covers.
    private let deepAt: UnsafeMutablePointer<Int>
    private var from = 0, to = -1
    /// The cells painted last time, so only they need clearing.
    private let touched: UnsafeMutablePointer<Int32>
    private var touchedCount = 0
    private let painted: UnsafeMutablePointer<UInt8>

    // The performance: one act at a time.
    enum Act {
        case fly, glide, look, snatch, over, drop, hang, peck, land
        var isCatch: Bool { self == .snatch || self == .over || self == .drop || self == .hang || self == .peck }
    }
    private var act = Act.fly
    /// When the act began, and how long it runs.
    private var actAt: Float = 0
    private var actLength: Float = .infinity
    /// Steps asked for and not yet flown, how many big ones have been, and the last.
    private var waiting = 0
    private var bigCount = 0
    private var lastBig = Act.fly
    /// How much quicker than written this catch goes, when steps come fast.
    private var haste: Float = 1
    private var hooked = false
    /// When it last took a star, or a step last asked for one.
    private var lastCatch: Float = 0
    private var ownCount = 0
    /// Strokes left before the next glide, the glides so far, and which way it banks for this one.
    private var strokes = 5
    private var glides = 0
    private var bank = 2
    /// What the act asks of the flight this step.
    private var ahead: Float = 0
    private var down: Float = 0
    private var quicker: Float = 0
    private var shown0: Int?

    // The flight.
    private var clock: Float = 0
    private var speed: Float = 0
    private var warm: Float = 0
    private var scroll: Double = 0
    private var whole: Int = 0
    private var phase: Float = 0.9
    private var burst: Float = 0
    private var partLeft: Float = 0
    private var flash: Float = 0
    private var steps: Float = 0
    private var pos = SIMD2<Float>(-30, 0)
    private var shown = SIMD2<Float>(-30, 0)
    private var climb: Float = 0
    private var surge: Float = 0
    private var wander: Float = 0
    /// The pitch and roll drawn (0, 1, 2; 1 is level). A pitch changes with the wing's next pose,
    /// a roll only at the foot of a stroke, where the wings are alike.
    private var pitch = 1, drawnPitch = 1, drawnRoll = 1
    private var beatPose = -1
    /// The stroke's pose after this one, and how far through this one it is.
    private var nextFrame = Pose.glideC
    private var through: Float = 0
    private var cadence = 0
    private var frame = Pose.glideC
    private var frameAt: Float = -1
    /// How wide the wings are, for how much of the sky inside shows.
    private var wide: Float = 0.6

    // The landing.
    private var landFrom = SIMD2<Float>.zero
    private var landScroll: Double = 0
    private var landSpeed: Float = 0
    /// Frames of a roll the answer came in the middle of, still to play: the first, which way, and
    /// how many.
    private var leaving = (from: 0, by: 1, count: 0)
    /// The answer came while it was high in a drop, its wings still shut.
    private var high = false
    private var give: Int = 0

    private let cosmos: PixelCrowCosmos

    // The message bar (TalkSimulation): your voice is starlight off its wings.
    var talk: TalkCues?
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Art pixels a second, always the same, so a word is as long whenever you say it.
    private static let talkingSpeed: Float = 84
    /// How far the voice reaches over and under its middle at its loudest, art pixels.
    private static let voiceReach: Float = 15
    /// The clear rows it leaves at the bar's foot.
    private static let voiceFoot = 4
    private var voice = TalkTrail()
    /// Since it was told to leave.
    private var going: Float = 0

    convenience init(size: SIMD2<Float>) { self.init(size: size, columns: 300, floats: 16384) }

    /// In the message bar, flying in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: size, columns: 640, floats: 65536)
        talk = TalkCues()
        cosmos.near = false
    }

    /// `most` columns, and as many rows as `floats` numbers have room for.
    private init(size: SIMD2<Float>, columns most: Int, floats: Int) {
        columns = min(max(Int((size.x / Self.art).rounded(.up)), 8), most)
        // The field is at most 16384 floats, so a bigger frame than the island's gives up rows.
        rows = min(max(Int((size.y / Self.art).rounded(.up)), 8), (floats - Self.header) / columns)
        cosmos = PixelCrowCosmos(columns: columns, rows: rows)
        let n = Self.streams * Self.capacity * Self.stride
        points = .allocate(capacity: n)
        points.initialize(repeating: 0, count: n)
        lane = columns + 2 * pad
        sumY = .allocate(capacity: lane)
        sumA = .allocate(capacity: lane)
        sumH = .allocate(capacity: lane)
        sumW = .allocate(capacity: lane)
        heatAt = .allocate(capacity: lane)
        hits = .allocate(capacity: lane)
        soft = .allocate(capacity: lane)
        for p in [sumY, sumA, sumH, sumW, heatAt, hits, soft] { p.initialize(repeating: 0, count: lane) }
        deepAt = .allocate(capacity: lane)
        deepAt.initialize(repeating: 1, count: lane)
        touched = .allocate(capacity: columns * rows)
        painted = .allocate(capacity: columns * rows)
        painted.initialize(repeating: 0, count: columns * rows)
        storage = [Float](repeating: 0, count: Self.header + columns * rows)
        curlColumns = columns + 80
        curls = .allocate(capacity: curlColumns)
        curls.initialize(repeating: 0, count: curlColumns)
        pos = SIMD2(-30, home.y - 2)
        shown = pos
        write()
    }

    deinit {
        points.deallocate()
        for p in [sumY, sumA, sumH, sumW, heatAt, hits, soft] { p.deallocate() }
        deepAt.deallocate()
        curls.deallocate()
        touched.deallocate()
        painted.deallocate()
    }

    // MARK: Where things sit

    /// Where the raven holds while flying, before it wanders.
    private var home: SIMD2<Float> { SIMD2((Float(columns) * (talk == nil ? 0.56 : Self.talkingAt)).rounded(), Float(rows) - 19) }
    /// Where its toes come down: low, left of the middle, so the star has the open side.
    private var perchAt: SIMD2<Float> { SIMD2((Float(columns) * (talk == nil ? 0.42 : Self.talkingAt)).rounded(), Float(rows) - 10) }
    private var perchBody: SIMD2<Float> { perchAt - SIMD2(0, Self.feet) }
    /// Where the star it lets go sets itself, from the perched body.
    private static let starAt = SIMD2<Float>(39, 0)

    // MARK: Stepping

    func step(dt: Float, life: IslandLife) {
        clock += dt
        let open = min(life.open, 1000)
        burst = max(burst - dt * 1.5, 0)
        flash = max(flash - dt * 3.2, 0)
        partLeft = max(partLeft - dt, 0)

        // A new step asks for a catch; the answer for the landing.
        if life.steps > steps {
            waiting = min(waiting + Int(life.steps - steps), 3)
            steps = life.steps
        }
        let answered = life.landed >= 0
        if answered && act != .land { beginLanding() }
        let landing = act == .land

        // How fast the world goes: up with the time spent thinking, near its top by twelve
        // seconds, with a catch's burst on top.
        warm = 1 - exp(-open / 5)
        ahead = 0; down = 0; quicker = 0; shown0 = nil
        if landing {
            carryToPerch(dt: dt)
        } else {
            choose(open: open)
            perform()
            var cruise = (48 + 84 * warm) * (1 + quicker)
            cruise = min(cruise + 34 * min(burst, 1), 215)
            // The opening: the world is already going by as it comes in.
            cruise *= 0.35 + 0.65 * smooth(0, 0.8, open)
            if talk != nil { cruise = Self.talkingSpeed }
            speed += (cruise - speed) * (1 - exp(-dt * (talk == nil ? 7 : 12)))
            scroll += Double(speed * dt)
        }
        shiftWorld()

        if !landing {
            beat(dt: dt, open: open)
            fly(dt: dt, open: open)
        }
        if landing { chooseLandingFrame() } else { chooseFrame() }
        place()

        let hook = shown + point(Self.bill, frame)
        if !landing { catching() }
        if let talk {
            // It leaves the raven under its wings, and rises and falls with it by half.
            voice.lay(talk.voice, row: home.y + (shown.y - home.y) * 0.4, to: Int(shown.x) - 4 + whole)
        } else {
            feed(dt: dt, open: open)
        }
        move(dt: dt)
        for r in 0..<Self.streams where live[r] > 0 { burnDown(r) }

        let since = clock - actAt
        let span = frame >= Pose.stretch + 1 || frame == Pose.touch || frame == Pose.touch + 1 ? 0.8 : isPerched ? 0.6 : isBraking ? 1 : act == .hang ? 0.95 : act == .glide || act == .look ? 0.9 : frame >= Pose.tuck && frame < Pose.roll ? 0.4 : Float(0.62)
        wide += (span - wide) * (1 - exp(-dt * 12))
        if landing {
            let t = since * 60
            // It leans, and what it gathered draws in to the open bill.
            if t >= 76 { cosmos.gather() }
            if t >= 103 { cosmos.letGo(from: hook, to: perchBody + Self.starAt) }
            cosmos.perch = SIMD3(PixelCrowCosmos.Piece.horn + 1, Int(perchX) - PixelCrowCosmos.hornHold.x, Int(perchAt.y) + give - PixelCrowCosmos.hornHold.y)
        }
        cosmos.step(dt: dt, raven: shown, bill: hook, speed: max(speed, 0), lit: smooth(0.05, 0.6, open),
                    open: wide, landing: landing, thinking: warm)
        write()
    }

    /// The streams move with the world, a whole art pixel at a time.
    private func shiftWorld() {
        let next = Int(scroll.rounded(.down))
        let moved = next - whole
        whole = next
        guard moved != 0 else { return }
        let m = Float(moved)
        for r in 0..<Self.streams where live[r] > 0 {
            var j = head[r], left = live[r]
            while left > 0 {
                left -= 1
                j = j == 0 ? Self.capacity - 1 : j - 1
                points[(r * Self.capacity + j) * Self.stride] -= m
            }
        }
    }

    /// Each point of stream `r` that has just burnt out leaves its star, oldest first.
    private func burnDown(_ r: Int) {
        let base = r * Self.capacity
        var j = (head[r] - live[r] + Self.capacity) % Self.capacity
        for _ in 0..<live[r] {
            let p = points + (base + j) * Self.stride
            guard p[5] * (1 - p[3] / p[4]) < PixelCrowCosmos.burnt else { return }
            cosmos.burn(r, x: p[0], y: p[1], world: whole, speed: max(speed, 0))
            j += 1
            if j == Self.capacity { j = 0 }
        }
    }

    // MARK: The performance

    private func play(_ next: Act, for length: Float) {
        act = next
        actAt = clock
        actLength = length
        hooked = false
    }

    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }

    private static func ticks(_ cues: [Cue]) -> Float {
        var n = 0
        for c in cues { n += c.ticks }
        return Float(n)
    }

    /// The frame a run of cues shows `t` ticks in; its last one after the end.
    private static func cue(_ cues: [Cue], at t: Float) -> Int {
        var left = Int(t + 0.01)
        for c in cues {
            if left < c.ticks { return c.frame }
            left -= c.ticks
        }
        return cues[cues.count - 1].frame
    }

    /// The path at `t` ticks, eased from each key to the next.
    private static func along(_ path: [Key], at t: Float) -> SIMD3<Float> {
        var last = path[0]
        for k in path {
            if t < k.tick {
                let u = smooth(last.tick, k.tick, t)
                return SIMD3(last.ahead + (k.ahead - last.ahead) * u, last.down + (k.down - last.down) * u, last.pace + (k.pace - last.pace) * u)
            }
            last = k
        }
        return SIMD3(last.ahead, last.down, last.pace)
    }

    private func move(of act: Act) -> Catch {
        switch act {
        case .snatch: Self.snatch
        case .over: Self.over
        case .drop: Self.drop
        case .hang: Self.hang
        default: Self.peck
        }
    }

    private static let order: [Act] = [.snatch, .over, .drop, .hang]
    private static let rounds = [1, 3, 0, 2, 2, 0, 3, 1, 3, 1, 2, 0]

    /// Ends an act that has run its length and picks the next: a step's catch as soon as it is
    /// asked for, one of its own when none has come for a while, and flying in between.
    private func choose(open: Float) {
        if act != .fly && clock - actAt >= actLength {
            if act.isCatch { phase = move(of: act).after; beatPose = -1; strokes = warm > 0.75 ? 3 : 2 }
            if act == .glide || act == .look { strokes = 2 + Self.hash(glides, 3) % 3 }
            play(.fly, for: .infinity)
        }
        guard !act.isCatch, open > 0.8 else { return }
        if waiting > 0 {
            waiting -= 1
            beginBig()
        } else if talk == nil, open > 2.6, clock - lastCatch > 5.2 - 2.4 * min(warm, 1) {
            lastCatch = clock
            ownCount += 1
            haste = 1
            begin(.peck)
        }
    }

    /// A step's catch. The first four go in a set order; after that each round of four goes in
    /// one of its own, never the same one twice running.
    private func beginBig() {
        let n = bigCount
        bigCount += 1
        var next = Self.order[n < 4 ? n : Self.rounds[(Self.hash(n / 4, 11) % 3) * 4 + n % 4]]
        if next == lastBig { next = next == .over ? .drop : .over }
        haste = waiting > 0 ? 1.45 : warm > 0.85 ? 1.12 : 1
        lastBig = next
        lastCatch = clock
        begin(next)
    }

    private func begin(_ next: Act) {
        let m = move(of: next)
        play(next, for: Self.ticks(m.cues) / 60 / haste)
        cosmos.bring(to: aim(m, now: 0), in: m.at / 60 / haste)
    }

    /// Where the star is to be hooked, seen from `now` ticks into the catch.
    private func aim(_ m: Catch, now t: Float) -> SIMD2<Float> {
        let a = Self.along(m.path, at: t), b = Self.along(m.path, at: m.at)
        var body = pos + SIMD2(b.x - a.x, b.y - a.y)
        body.y = fit(body.y, m.frame)
        return body + hold(m)
    }

    /// What hooks the star, from the body's center, on the frame it does.
    private func hold(_ m: Catch) -> SIMD2<Float> {
        switch m.hook {
        case .bill: point(Self.bill, m.frame)
        case .claw: point(Self.claw, m.frame)
        case .wing: point(Self.far, m.frame)
        }
    }

    private func point(_ list: [SIMD2<Float>], _ f: Int) -> SIMD2<Float> { list[min(max(f, 0), list.count - 1)] }

    /// Asks this step's flight for what the act wants.
    private func perform() {
        let t = (clock - actAt) * 60
        switch act {
        case .fly, .land:
            break
        case .glide, .look:
            // The feathers flex a pixel, slowly.
            let first = act == .look ? Pose.spot : bank == 0 ? Pose.glideL : bank == 1 ? Pose.glideC : Pose.glideR
            shown0 = act == .look ? (t < 9 || t > actLength * 60 - 7 ? Pose.glideC : first + 1) : first + (Int(t) / 13) % 2
            let u = min(t / 60 / max(actLength, 0.01), 1)
            // It settles into the bank and slides along it.
            down = 2.5 * sin(Float.pi * u)
            ahead = 7 * sin(Float.pi * u)
        default:
            let m = move(of: act)
            let q = t * haste
            shown0 = Self.cue(m.cues, at: q)
            let k = Self.along(m.path, at: q)
            ahead = k.x
            down = k.y
            quicker = k.z - 1
        }
    }

    /// The star of a catch: led to the hook as the raven moves, and taken on its frame.
    private func catching() {
        guard act.isCatch, !hooked else { return }
        let m = move(of: act), t = (clock - actAt) * 60 * haste
        if t < m.at {
            cosmos.aim(aim(m, now: t))
        } else {
            hooked = true
            take(at: shown + hold(m), burst: act == .peck ? 0.45 : 1)
        }
    }

    private func take(at: SIMD2<Float>, burst b: Float) {
        cosmos.take(at: at)
        burst = min(burst + b, 1.3)
        flash = max(flash, b)
        if b > 0.9 { partLeft = 0.36 }
        lastCatch = clock
    }

    // MARK: Flying

    /// The stroke's poses, each with its ticks: slow and deep, quicker, and hard. The two near
    /// level ones pass quickly. Every pose holds two frames of the screen or more; only a smear
    /// passes in one.
    private static let cadences: [[Cue]] = [
        [(0, 5), (1, 4), (2, 2), (3, 5), (4, 3), (5, 4), (6, 5), (7, 3), (8, 2), (9, 4)],
        [(0, 4), (1, 3), (2, 2), (3, 3), (4, 2), (5, 4), (6, 4), (7, 2), (8, 2), (9, 3)],
        [(0, 3), (1, 2), (Pose.smearDown, 1), (4, 2), (5, 3), (6, 3), (7, 2), (Pose.smearUp, 1), (9, 2)],
    ]
    private static let cadenceTicks: [Float] = [37, 29, 19]
    /// How far through the stroke the wings are where a glide sets them, just past the top.
    private static let set: Float = 0.24

    private func beat(dt: Float, open: Float) {
        guard act == .fly else { return }
        let ticks = Self.cadenceTicks[cadence]
        // Quicker as it goes on, from a stroke in 0.62 s to one in 0.32.
        let quick = 1.62 + 1.25 * min(warm, 1.2) + 0.5 * min(burst, 1)
        var rate = min(quick, 60 / Self.cadenceTicks[2])
        if open < 1.6 { rate = max(rate, 2.4) }
        let before = phase
        phase += dt * max(min(rate, 60 / ticks * 1.18), 0.4)
        if phase >= 1 {
            phase -= 1
            strokes -= 1
            cadence = rate > 2.75 ? 2 : rate > 1.95 ? 1 : 0
        }
        // The last stroke before a glide goes into it banked; there it sets its wings.
        if strokes <= 0 && before < Self.set && phase >= Self.set && drawnRoll != 1 && waiting == 0 && open > 1.6 {
            glides += 1
            let long = (1.05 - 0.35 * min(warm, 1)) + 0.004 * Float(Self.hash(glides, 5) % 100)
            play(glides % 4 == 2 ? .look : .glide, for: glides % 4 == 2 ? min(long, 0.9) : long)
        }
    }

    /// Where the raven is.
    private func fly(dt: Float, open: Float) {
        let wandered = wander
        var target = home
        target.x += (6 * sin(0.31 * clock + 0.4) + 3.5 * sin(0.71 * clock + 2.1))
        wander = 1.7 * sin(0.47 * clock + 1.0) + 1.1 * sin(1.07 * clock)
        // The body sinks as the wings go up and is thrown up as they come down.
        if act == .fly { target.y += 2.4 * cos(2 * Float.pi * (phase - 0.06)) }
        // Each downstroke throws it forward, and it falls back a little on the way up.
        let thrust: Float = act == .fly && open > 1 ? 2.6 * sin(2 * Float.pi * (phase - 0.10)) : 0
        surge += (thrust - surge) * (1 - exp(-dt * 14))
        target.y += wander + down
        // It is already on its way to where the wings' next pose will need it.
        target.y = fit(target.y, coming(6))
        target.x += ahead
        // The opening: in from the left on set wings, easing into its place.
        if open < 1.5 {
            let u = min(open / 1.5, 1)
            target.x = -30 + (target.x + 30) * (1 - pow(1 - u, 3))
        }
        target.x = clamp(target.x, -30, Float(columns) - 30)
        let k: Float = open < 1.5 ? 16 : act == .fly ? 20 : 26
        if let talk {
            flyThroughBar(dt: dt, open: open, across: ahead + 6 * sin(0.31 * clock + 0.4), leaving: talk.leaving)
        } else { pos.x += (target.x - pos.x) * (1 - exp(-dt * (open < 1.5 ? 16 : act == .fly || act == .glide || act == .look ? 5 : 20))) }
        pos.y += (target.y - pos.y) * (1 - exp(-dt * k))
        if dt > 0 { climb += ((wander - wandered) / dt - climb) * (1 - exp(-dt * 6)) }
        // Nose up on a climb, down on a fall, with a little hold so it never flickers.
        if pitch == 1 {
            if climb < -1.1 { pitch = 2 } else if climb > 1.1 { pitch = 0 }
        } else if abs(climb) < 0.5 {
            pitch = 1
        }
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
        let to = home.x + across * 0.6 * smooth(0.6, 2, open)
        pos.x = u < 1 ? -24 + (to + 24) * (1 - pow(1 - u, 3)) : pos.x + (to - pos.x) * (1 - exp(-dt * 4))
    }

    // MARK: Drawing choices

    private var isPerched: Bool { frame >= Pose.touch }
    private var isBraking: Bool { frame >= Pose.swing && frame < Pose.touch }

    /// Shows a frame, never sooner than two frames of the screen's sixty after the last, but for a
    /// smear, which passes in one.
    private func show(_ next: Int) {
        guard next != frame else { return }
        let smear = frame < Pose.glideL && frame % 12 >= Pose.smearDown
        guard smear || clock - frameAt > 0.0395 else { return }
        frame = next
        frameAt = clock
    }

    private func chooseFrame() {
        if let shown0 { show(shown0) } else { show(flapFrame()) }
    }

    private func flapFrame() -> Int {
        let list = Self.cadences[cadence]
        var left = phase * Self.cadenceTicks[cadence]
        var k = list[0].frame
        var n = 0
        for c in list {
            k = c.frame
            left -= Float(c.ticks)
            if left < 0 {
                through = clamp(1 + left / Float(c.ticks), 0, 1)
                break
            }
            n += 1
        }
        let after = list[(n + 1) % list.count].frame
        if k != beatPose {
            beatPose = k
            // The nose turns near either end of a stroke, a bank at its foot.
            if k == 0 || k == 5 { drawnPitch = pitch }
            if k == 5 {
                if strokes <= 1 {
                    bank = Self.hash(glides, 9) % 3 == 0 ? 0 : 2
                    drawnRoll = bank
                } else {
                    drawnRoll = 1
                }
            }
        }
        nextFrame = (drawnRoll * 3 + drawnPitch) * 12 + after
        return (drawnRoll * 3 + drawnPitch) * 12 + k
    }

    /// The frame it will show this many sixtieths of a second from now, or near enough.
    private func coming(_ ticks: Float) -> Int {
        if act.isCatch { return Self.cue(move(of: act).cues, at: ((clock - actAt) * 60 + ticks) * haste) }
        guard act == .fly else { return shown0 ?? frame }
        let list = Self.cadences[cadence]
        var left = (phase + (cadence == 0 ? 0.14 : 0.19)).truncatingRemainder(dividingBy: 1) * Self.cadenceTicks[cadence]
        for c in list {
            left -= Float(c.ticks)
            if left < 0 { return (drawnRoll * 3 + drawnPitch) * 12 + (c.frame == Pose.smearDown ? 4 : c.frame == Pose.smearUp ? 9 : c.frame) }
        }
        return frame
    }

    /// The nearest row to `y` the body can be at with frame `f` clear of the frame's foot, and no
    /// more than a feather's end up in the island's black.
    private func fit(_ y: Float, _ f: Int) -> Float {
        let r = point(Self.reach, f)
        return min(max(y, Float(rows) - 41 - r.x), Float(rows) - 2 - r.y)
    }

    /// The raven on whole art pixels. It moves a pixel only once it is most of a pixel away, so
    /// slow drift never flickers between two.
    private func place() {
        // A smear keeps the place of the frame before it: it is only there to be felt.
        let smear = frame < Pose.glideL && frame % 12 >= Pose.smearDown
        let wings = !smear ? frame : frame - frame % 12 + (frame % 12 == Pose.smearDown ? 4 : 9)
        let y = smear ? min(shown.y, Float(rows) - 2 - point(Self.reach, wings).y) : fit(pos.y, frame)
        let x = act == .land ? pos.x : pos.x + surge
        if abs(x - shown.x) > 0.7 { shown.x = x.rounded() }
        if abs(y - shown.y) > 0.7 { shown.y = y.rounded() }
        if act != .land && !smear { pos.y = y }
    }

    // MARK: The landing

    private func beginLanding() {
        // A roll finishes, or if it has only begun goes back the way it came.
        leaving.count = 0
        if act == .over {
            switch frame {
            case Pose.roll...(Pose.roll + 1): leaving = (frame - 1, -1, frame - Pose.roll)
            case (Pose.roll + 2)...(Pose.roll + 3), Pose.back...(Pose.back + 3): leaving = (Pose.roll + 4, 1, 4)
            case (Pose.roll + 4)...(Pose.roll + 6): leaving = (frame + 1, 1, Pose.roll + 7 - frame)
            default: break
            }
        }
        high = act == .drop && pos.y < fit(0, Pose.spot) - 3
        play(.land, for: .infinity)
        waiting = 0
        landFrom = pos
        landScroll = scroll
        landSpeed = speed
        cosmos.closed = scroll
    }

    /// How far the world travels while it lands: the perch starts just off the right edge and
    /// stops under the raven.
    private var perchFrom: Float { Float(columns) + 6 - perchAt.x }
    /// Where the toes' place on it is now.
    private var perchX: Float { (perchAt.x + perchFrom - Float(scroll - landScroll)).rounded() }

    /// Brings the world to a stop with the perch under the raven, from whatever speed it had, and
    /// the raven down onto it.
    private func carryToPerch(dt: Float) {
        let t = clock - actAt
        let u = min(t / 0.98, 1)
        let before = scroll
        let run = min(landSpeed, 2.4 * perchFrom)
        scroll = landScroll + Double(perchFrom * u * u * (3 - 2 * u) + run * u * (1 - u) * (1 - u))
        speed = dt > 0 ? Float(scroll - before) / dt : 0
        // It pulls back on its wings, hangs a moment a little high, and drops.
        var p = perchBody
        p.x += (landFrom.x - perchBody.x) * (1 - smooth(0.05, 0.86, t))
        p.x += 5 * smooth(0.2, 0.45, t) * (1 - smooth(0.5, 0.95, t))
        p.y -= 1.4 * smooth(0.72, 0.84, t) * (1 - smooth(0.9, 0.97, t))
        p.y += (landFrom.y - p.y) * (1 - smooth(0, 0.3, t))
        pos = p
        // The perch gives under its weight, comes back past level, and is still.
        let s = Int(t * 60) - 58
        give = s < 0 ? 0 : s < 9 ? 1 : s < 14 ? 0 : s < 20 ? -1 : 0
        // And dips a pixel as it croaks.
        if s >= 45 && s < 53 { give = 1 }
        if t >= 0.98 { pos = perchBody + SIMD2(0, Float(give)) }
    }

    private func chooseLandingFrame() {
        let t = (clock - actAt) * 60
        if leaving.count > 0, t < Float(leaving.count * 3) {
            show(leaving.from + leaving.by * min(Int(t) / 3, leaving.count - 1))
            return
        }
        // High in a drop, there is no room yet to open its wings.
        if high {
            high = t < 14 && pos.y < fit(0, Pose.spot) - 3
            if high {
                show(Pose.tuck + 1)
                return
            }
        }
        if t < 180 {
            show(Self.cue(Self.landCues, at: t))
            return
        }
        // Held on: the quiet loop.
        show(Self.cue(Self.perchedCues, at: (t - 180).truncatingRemainder(dividingBy: Self.perchedTicks)))
    }
    private static let perchedTicks = ticks(perchedCues)

    // MARK: The streams

    private func feed(dt: Float, open: Float) {
        let landing = act == .land
        let on = shown.x > -40 && !(landing && clock - actAt > 0.42)
        // It lasts a distance rather than a time, so it always comes apart inside the frame.
        let life = clamp(78 / max(speed, 1), 0.55, act == .hang ? 0.7 : 1.05)
        let h = 0.96 + 0.2 * min(burst, 1)
        let thin = smooth(0.1, 0.6, open)
        // Each starts under its own wing, two thirds of the way to the tip, so it comes out from
        // among the feathers whatever the wing does. In a stroke it runs on from one drawn wing to
        // the next, so it never steps.
        var (n, m) = tips(frame)
        let t = act == .fly ? tips(nextFrame) : (n, m)
        // Rolled over, the wings have changed sides: each stream keeps its side of the raven. While
        // the wings pass each other both run from the tail, and out to the other wing.
        let over = n.x > m.x
        if over { (n, m) = (m, n) }
        var near = (n + ((over ? t.1 : t.0) - n) * through) * SIMD2(0.70, 0.66), far = (m + ((over ? t.0 : t.1) - m) * through) * SIMD2(0.40, 0.52)
        if n == m {
            // Wings shut, both leave the ends of them.
            near = n * 0.9
            far = near - SIMD2(0, 1)
        } else {
            let apart = smooth(5, 22, m.x - n.x)
            near = Self.tail + (near - Self.tail) * apart
            far = Self.tail + (far - Self.tail) * apart
        }
        // On set wings the air still lifts and drops them.
        if act == .glide || act == .look {
            near += SIMD2(0, 3.8 * sin(8.5 * clock))
            far += SIMD2(0, 3.0 * sin(7.3 * clock + 1.9))
        }
        emit(0, dt: dt, target: shown + near, life: life, heat: h, drift: -0.5 * near.y, depth: thin, on: on)
        emit(1, dt: dt, target: shown + far, life: life * 0.95, heat: h * 0.88, drift: -0.5 * (far.y + 3), depth: thin, on: on)
        // Two feathers of the near wing come away from its stream, each with a curl of its own,
        // so it frays into starlight; a catch throws them wide.
        let apart = 9 + (act == .over ? 8 : 30) * min(partLeft * 3, 1)
        emit(2, dt: dt, target: shown + near + SIMD2(0, -1), life: life * 1.05, heat: h * 0.93, drift: -0.5 * near.y - apart, depth: thin, on: on)
        emit(3, dt: dt, target: shown + near + SIMD2(0, 1), life: life * 1.12, heat: h * 0.90, drift: -0.5 * near.y + apart, depth: thin, on: on)
    }

    /// Where the streams meet while the wings cross, from the body's center.
    private static let tail = SIMD2<Float>(-14, 0)
    private func tips(_ f: Int) -> (SIMD2<Float>, SIMD2<Float>) { (point(Self.near, f), point(Self.far, f)) }

    private func emit(_ r: Int, dt: Float, target: SIMD2<Float>, life: Float, heat h: Float, drift: Float, depth d: Float, on: Bool) {
        guard on else {
            feeding[r] = false
            return
        }
        if !feeding[r] { source[r] = target }
        let k = 1 - exp(-dt * 40)
        source[r].y += (target.y - source[r].y) * (1 - exp(-dt * 24))
        if target.x >= source[r].x {
            source[r].x += (target.x - source[r].x) * k
        } else {
            // A wing swung back takes the stream's end with it: what is ahead of it now is let go,
            // so the stream never folds over itself or hangs loose in front of the wing.
            source[r].x = target.x
            var j = head[r]
            for _ in 0..<live[r] {
                j = j == 0 ? Self.capacity - 1 : j - 1
                let p = points + (r * Self.capacity + j) * Self.stride
                if p[0] <= target.x { break }
                p[3] = p[4]
                p[6] = 2
            }
        }
        let p = points + (r * Self.capacity + head[r]) * Self.stride
        p[0] = source[r].x.rounded()
        p[1] = source[r].y
        p[2] = drift
        p[3] = 0
        p[4] = max(life, 0.1)
        p[5] = h
        p[6] = feeding[r] ? 0 : 1
        p[7] = d
        feeding[r] = true
        head[r] = (head[r] + 1) % Self.capacity
        live[r] = min(live[r] + 1, Self.capacity)
    }

    /// Ages and moves every stream point one step; the points past their life at the old end are
    /// let go. Painting waits until the field is read (`field`), once a frame.
    private func move(dt: Float) {
        let curl = 5 * (1 - 0.2 * min(warm, 1))
        let ageRate = act == .land ? dt * (1 + 0.8 * smooth(0.3, 0.8, clock - actAt)) : dt
        let calm = exp(-dt * 2.2)
        // It turns slowly enough to need working out only every other step.
        curlNext.toggle()
        if curlNext {
            let wx0 = Float(whole % 4096)
            for x in 0..<curlColumns {
                let wx = Float(x - curlPad) + wx0
                curls[x] = sin(0.09 * wx + 1.1 * clock) + 0.6 * sin(0.041 * wx - 0.6 * clock)
            }
        }
        for r in 0..<Self.streams where live[r] > 0 {
            let base = r * Self.capacity
            let turn: Float = r == 0 ? 1 : r == 1 ? -0.8 : r == 2 ? 1.5 : -1.3
            var j = (head[r] - live[r] + Self.capacity) % Self.capacity
            var gone = 0
            var counting = true
            var left = live[r]
            while left > 0 {
                left -= 1
                let p = points + (base + j) * Self.stride
                p[3] += ageRate
                p[2] *= calm
                var col = Int(p[0]) + curlPad
                if col < 0 { col = 0 } else if col >= curlColumns { col = curlColumns - 1 }
                let aged = p[3] < p[4] ? p[3] / p[4] : 1
                let loose = p[3] < 0.625 ? p[3] * 1.6 : 1
                p[1] += (p[2] + curls[col] * turn * curl * loose * (0.8 + 0.9 * aged)) * dt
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

    /// Paints the far stars, the streams and the sparks into the grid, back to front.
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
            cosmos.clear(out)
            cosmos.paintFar(out, scroll: scroll)
            cosmos.write(f.baseAddress! + Self.cosmosAt, scroll: scroll)
        }
        touchedCount = 0
        for r in Self.paintOrder where live[r] > 1 {
            lay(r)
            draw(r, cols: cols, rows: rws)
        }
        if talk != nil { drawVoice() }
        storage.withUnsafeMutableBufferPointer { cosmos.paintNear($0.baseAddress! + Self.header) }
    }

    /// The voice in the message bar. It leaves the wings as upright strokes of light, each as long as
    /// you were loud, and further back they come apart into stars: the middles go first, and the
    /// star at either end of a stroke goes last, so a word is drawn in stars before it's gone.
    private func drawVoice() {
        storage.withUnsafeMutableBufferPointer { f in
            let out = f.baseAddress! + Self.header
            func put(_ x: Int, _ y: Int, _ value: Float) {
                guard x >= 0, x < columns, y >= 0, y < rows - 1 else { return }
                let i = y * columns + x
                if painted[i] == 0 {
                    painted[i] = 1
                    touched[touchedCount] = Int32(i)
                    touchedCount += 1
                }
                out[i] = value
            }
            func spark(_ hue: Int, _ step: Int, _ x: Int) -> Float {
                PixelCrowCosmos.middle + Float(hue * 8 + min(max(step, 0), 7, max(min(x, columns - 1 - x) / 2, 0)))
            }
            let front = max(shown.x, 1)
            for x in 0..<columns {
                guard let laid = voice.soft(x + whole) else { continue }
                let away = front - 4 - Float(x), old = clamp(away / front, 0, 1)
                let middle = Int(laid.row.rounded()), number = x + whole
                // Every third column of the world has a stroke, so they go by with it and never crawl.
                guard number % 3 == 0 else {
                    // Between them only the thread they stand on, until it breaks up too.
                    if Self.hash(number, 23) % 100 > Int(old * 150) - 20 { put(x, middle, max(0.60 - 0.45 * old, 0.1)) }
                    continue
                }
                // No two quite alike, as feathers are, so a loud word has no flat top.
                let own = 0.70 + 0.30 * Float(Self.hash(number, 19) % 100) / 100
                let n = Int((laid.said * own * clamp(away / 9, 0, 1) * Self.voiceReach).rounded())
                let under = max(min(n, rows - Self.voiceFoot - 2 - middle), 0)
                for dy in -n...(under + 1) {
                    let end = n > 1 && (dy == -n || dy == under + 1)
                    let along = n == 0 ? 0 : abs(Float(dy) - 0.5) / (Float(dy > 0 ? under : n) + 0.5)
                    // How long this pixel lasts: its own luck, and longer toward the ends.
                    let lasts = 0.16 + 0.5 * Float(Self.hash(number &* 31 &+ dy, 29) % 100) / 100
                    if end {
                        put(x, middle + dy, spark(old < 0.45 ? 5 : 4, (own > 0.86 ? 7 : 5) - Int(old * 4), x))
                    } else if old < lasts {
                        put(x, middle + dy, clamp((1.14 - 0.62 * along) * (0.74 + 0.26 * laid.said) * (1 - 0.7 * old), 0.1, 3.9))
                    } else if Self.hash(number &* 17 &+ dy, 37) % 9 == 0 {
                        put(x, middle + dy, spark(Self.hash(number, dy + 40) % 3 == 0 ? 4 : 2, 5 - Int(old * 4), x))
                    }
                }
            }
        }
    }

    /// Gathers stream `r`'s points into columns, then smooths the center line. These loops run for
    /// every column of every stream each frame, so they are written plainly (`while`, not ranges),
    /// which keeps an unoptimized build quick.
    private func lay(_ r: Int) {
        var c = 0
        while c < lane { sumY[c] = 0; sumA[c] = 0; sumH[c] = 0; sumW[c] = 0; hits[c] = 0; c += 1 }
        let base = r * Self.capacity
        var j = (head[r] - live[r] + Self.capacity) % Self.capacity
        var have = false
        var px: Float = 0, py: Float = 0, pa: Float = 0, ph: Float = 0, pw: Float = 0
        var left = live[r]
        while left > 0 {
            left -= 1
            let p = points + (base + j) * Self.stride
            j += 1
            if j == Self.capacity { j = 0 }
            let a = p[3] / p[4]
            // One let go as the wing swung back is stepped over, and the line runs on.
            if p[6] > 1.5 { continue }
            if a >= 1 { have = false; continue }
            let x = p[0], y = p[1], h = p[5], w = p[7]
            let gap = x >= px ? x - px : px - x
            if have && p[6] < 0.5 && gap >= 1 {
                // Every column between this point and the last, so a fast stream has no gaps.
                let n = Int(gap)
                if n <= 14 {
                    let way = x >= px ? 1 : -1
                    c = Int(px) + pad
                    var k = 1
                    while k <= n {
                        let t = Float(k) / Float(n)
                        c += way
                        k += 1
                        if c < 0 || c >= lane { continue }
                        sumY[c] += py + (y - py) * t
                        sumA[c] += pa + (a - pa) * t
                        sumH[c] += ph + (h - ph) * t
                        sumW[c] += pw + (w - pw) * t
                        hits[c] += 1
                    }
                }
            } else {
                c = Int(x) + pad
                if c >= 0 && c < lane {
                    sumY[c] += y; sumA[c] += a; sumH[c] += h; sumW[c] += w; hits[c] += 1
                }
            }
            px = x; py = y; pa = a; ph = h; pw = w
            have = true
        }
        // The stretch it covers.
        from = lane
        to = -1
        c = 0
        while c < lane {
            let n = hits[c]
            if n > 0 {
                sumY[c] /= n; sumA[c] /= n; sumH[c] /= n; sumW[c] /= n
                if from == lane { from = c }
                to = c
            }
            c += 1
        }
        // Three passes of a soft blur along the line take out the kinks; the ends keep their place.
        var pass = 0
        while pass < 3 {
            pass += 1
            c = from
            while c <= to {
                if hits[c] > 0 {
                    var s = 2 * sumY[c], w: Float = 2
                    if c > 0, hits[c - 1] > 0 { s += sumY[c - 1]; w += 1 }
                    if c < lane - 1, hits[c + 1] > 0 { s += sumY[c + 1]; w += 1 }
                    soft[c] = s / w
                }
                c += 1
            }
            c = from
            while c <= to {
                if hits[c] > 0 { sumY[c] = soft[c] }
                c += 1
            }
        }
    }

    /// Lays a stream down column by column: deep where it leaves the wing, a lit top edge over a
    /// deeper inner band, tapering to a thread, and past its middle coming apart into runs that
    /// each shrink to one star.
    private func draw(_ r: Int, cols: Int, rows: Int) {
        let deep0 = Self.depth[r]
        // Each column's top row, then a pixel artist's pass: a one column bump up or down
        // between two level neighbors is a jaggy, and goes.
        guard to >= from else { return }
        var c = from
        while c <= to {
            if hits[c] > 0 {
                let t = 1 - sumA[c]
                // It starts as a point under the wing and is its full depth four columns on.
                var deep = Int((deep0 * sumW[c] * t).rounded())
                if deep > to - c + 1 { deep = to - c + 1 }
                deepAt[c] = deep > 1 ? deep : 1
                soft[c] = (sumY[c] - Float(deepAt[c] - 1) * 0.5).rounded()
                heatAt[c] = sumH[c] * t
            }
            c += 1
        }
        c = from + 1
        while c < to {
            if hits[c] > 0 && hits[c - 1] > 0 && hits[c + 1] > 0 && soft[c - 1] == soft[c + 1] {
                let d = soft[c] - soft[c - 1]
                if d == 1 || d == -1 { soft[c] = soft[c - 1] }
            }
            c += 1
        }
        var lastTop = 0, lastBottom = -1
        var lastOn = false
        storage.withUnsafeMutableBufferPointer { f in
            let out = f.baseAddress! + Self.header
            var next = from
            while next <= to {
                let c = next
                next += 1
                guard hits[c] > 0 else { lastOn = false; continue }
                let x = c - pad
                let v = heatAt[c]
                let deep = deepAt[c]
                var top = Int(soft[c])
                // Each row down reads the heat a column further along, so a color step crosses the
                // stream on a diagonal, one pixel a row, never a straight seam.
                var slope: Float = 0
                if c > 0, hits[c - 1] > 0 { slope = v - heatAt[c - 1] }
                else if c < lane - 1, hits[c + 1] > 0 { slope = heatAt[c + 1] - v }
                if slope > 0.08 { slope = 0.08 } else if slope < -0.08 { slope = -0.08 }
                var bottom = top + deep - 1
                // Join a step to the last column so the stream stays whole.
                if lastOn {
                    if top > lastBottom + 1 { top = lastBottom + 1 }
                    if bottom < lastTop - 1 { bottom = lastTop - 1 }
                }
                lastTop = top; lastBottom = bottom; lastOn = true
                let held = PixelCrowCosmos.holds(x + whole, r, v)
                guard x >= 0, x < cols, held.gap <= held.left else { continue }
                if held.left < 2 { bottom = top }
                let span = bottom - top
                var row = top
                while row <= bottom {
                    let y = row, k = row - top
                    row += 1
                    guard y >= 0, y < rows - 1 else { continue }
                    // The top edge catches the light, the inner band runs deeper, and a wide
                    // stream's lowest row deepest of all.
                    let shade: Float = span == 0 ? 0 : k == 0 ? 1 : (k == span && span >= 3) ? 2 : 0
                    let i = y * cols + x
                    if painted[i] == 0 {
                        painted[i] = 1
                        touched[touchedCount] = Int32(i)
                        touchedCount += 1
                    }
                    var heat = v - slope * Float(k)
                    if heat < 0.001 { heat = 0.001 } else if heat > 3.9 { heat = 3.9 }
                    out[i] = Float(r) * 16 + shade * 4 + heat
                }
            }
        }
    }

    // MARK: The field

    private func write() {
        storage[0] = 1
        storage[1] = Float(frame)
        storage[2] = shown.x
        storage[3] = shown.y
        storage[4] = flash
        storage[5] = speed
        storage[6] = Float(columns)
        storage[7] = Float(rows)
        storage[8] = Self.art
        let t = act == .land ? (clock - actAt) * 60 : 0
        storage[9] = t >= 98 && t < 106 ? 1 : 0
        dirty = true
    }

    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let sim = IslandPixelCrowSim(talkingIn: size)
        sim.voice = .level(voice, row: sim.home.y, from: 12, to: Int(sim.perchBody.x) - 20)
        return sim.perched()
    }

    static func settled(size: SIMD2<Float>) -> [Float] { IslandPixelCrowSim(size: size).perched() }

    /// Its one still picture.
    private func perched() -> [Float] {
        let sim = self
        sim.frame = Pose.stand
        sim.act = .land
        sim.shown = sim.perchBody
        sim.cosmos.settle(raven: sim.shown, star: sim.shown + Self.starAt,
                          perch: SIMD3(PixelCrowCosmos.Piece.horn + 1, Int(sim.perchAt.x) - PixelCrowCosmos.hornHold.x, Int(sim.perchAt.y) - PixelCrowCosmos.hornHold.y))
        sim.write()
        return sim.field
    }
}

/// The raven's dark: everything in the scene that isn't the raven or its streams. The far stars
/// and the few things that drift past, the stars its streams come apart into, the constellation
/// it gathers, and the one star it lets go when the answer comes.
///
/// Whatever is a single pixel or a line is painted here into the streams' grid as a spark (its
/// own flat light), so the shader looks at one cell for all of it. The drawn pieces go into the
/// field as places, and the shader lights them. Everything stands on whole art pixels.
///
/// A cell's value: 256 and up a spark behind the drifting pieces, 512 and up one in front of
/// them and behind the raven, 768 and up one in front of the raven. What is left over is the
/// spark's hue (a band of the ramp) times 8 plus its step.
///
/// In the field, `size` floats:
///   0      how far the sky inside the raven has slid, whole art pixels
///   1      how rich that sky is, 0 perched to 3 with the wings wide
///   2, 3   the raven's own light, art pixels; 4 its reach; 5 its strength, 0 to 1
///   6      the light on what the flight leaves behind, 1 to 0 once it lands
///   7, 8   the star it let go; 9 how strongly that lights the raven's front, 0 to 3
///   10, 11 unused
///   12...  eight pieces, four floats each: the piece plus 1 (0 for none), its top left corner,
///          its layer (0 far, 1 middle, 2 near, 3 the perch) plus 4 when turned over. 0 and 1
///          far, 2 and 3 middle, 4 dust, 5 the comet, 6 the perch, 7 close in front.
final class PixelCrowCosmos {
    static let slots = 8
    static let size = 12 + slots * 4
    static let behind: Float = 256, middle: Float = 512, front: Float = 768

    /// The drawn pieces by name (ic_box), and how wide each is.
    enum Piece {
        static let ringed = 0, moon = 1, smallMoon = 2, rock = 3, shard = 4, tumble = 5
        static let nearRock = 9, nearBoulder = 10, longDust = 11, thinDust = 12
        static let comet = 13, galaxy = 14, seven = 15, horn = 16
    }
    /// Where the feet stand on the horn, from its top left corner.
    static let hornHold = SIMD2<Int>(2, 0)

    /// The most stars a constellation holds, and the most that hang in the dark.
    static let most = 9, hanging = 40

    // MARK: Where a stream breaks

    /// A stream is whole while its heat is over the first, all stars under the second.
    static let whole: Float = 0.56, burnt: Float = 0.20
    /// It comes apart in runs this many columns long, each around its own star.
    static let run = 9

    /// The column in run `i` of stream `r` its star is at.
    private static func seed(_ i: Int, _ r: Int) -> Int { i * run + 3 + hash(i, 60 + r) % 3 }

    /// How far either side of its star the run at world column `x` still holds, at this heat; -1
    /// where the stream has gone, `run` while it is whole. A column asks for `gap` at most this.
    static func holds(_ x: Int, _ r: Int, _ heat: Float) -> (gap: Int, left: Int) {
        if heat >= whole { return (0, run) }
        if heat < burnt { return (0, -1) }
        let i = x >= 0 ? x / run : (x - run + 1) / run
        let u = (heat - burnt) / (whole - burnt)
        return (abs(x - seed(i, r)), Int(u * 5))
    }

    // MARK: State

    private let columns: Int
    private let rows: Int
    /// The cells painted last time.
    private let touched: UnsafeMutablePointer<Int32>
    private var touchedCount = 0
    private let touchedMost = 1200

    /// Stars left hanging: x, y, how fast it still goes with the world, age, life, hue, its own
    /// number, and how fast it goes up or down.
    private let left: UnsafeMutablePointer<SIMD8<Float>>
    private var nextLeft = 0
    private var lastRun = [Int](repeating: .min, count: 4)

    /// The constellation: each star's place and how fast it goes, where it holds, its age.
    private let nodes: UnsafeMutablePointer<SIMD4<Float>>
    private let nodeAge: UnsafeMutablePointer<Float>
    private(set) var caught = 0
    private var oldest = 0
    private var turn: Float = 0.5
    private var center = SIMD2<Float>(0, 0)
    private var started = false

    /// One on its way in to be caught: from, to, how long it takes and how long it has been.
    private var coming = (from: SIMD2<Float>.zero, to: SIMD2<Float>.zero, length: Float(0), age: Float(-1))
    /// The flash of a catch: where, and how long ago.
    private var flash = (at: SIMD2<Float>.zero, age: Float(9))

    /// How long since the constellation began to draw in, and since the star was let go.
    private var gathering: Float = -1
    private var letting: Float = -1
    private var bill = SIMD2<Float>(0, 0)
    private var starFrom = SIMD2<Float>(0, 0), starAt = SIMD2<Float>(0, 0)
    /// The star is this long on its way, and its dawn this long.
    static let setting: Float = 0.24, dawning: Float = 0.60

    private var light = SIMD2<Float>(-14, 50)
    private var strength: Float = 0
    private var rich: Float = 1
    /// How far the sky inside the raven has slid; it starts far enough on that it can turn back.
    private var slide: Double = 160
    private var turned: Float = -1, turnBy: Float = 0
    private var clock: Float = 0
    private var comet = SIMD3<Float>(0, 0, -1)
    private var nextComet: Float = 7.5
    private var comets = 0
    /// Something far stands ahead of the raven: no comet crosses it.
    private var crowded = false
    /// Where the world was when the answer came: nothing new comes up after it.
    var closed: Double = .infinity
    /// Whether anything goes by close in front: not where your voice is behind it.
    var near = true
    private var rest: Float = 1
    /// The perch: the piece plus 1 (0 for none), its top left corner.
    var perch = SIMD3<Int>(0, 0, 0)

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        touched = .allocate(capacity: touchedMost)
        left = .allocate(capacity: Self.hanging)
        left.initialize(repeating: SIMD8(0, 0, 0, 9, 1, 0, 0, 0), count: Self.hanging)
        nodes = .allocate(capacity: Self.most)
        nodes.initialize(repeating: .zero, count: Self.most)
        nodeAge = .allocate(capacity: Self.most)
        nodeAge.initialize(repeating: 0, count: Self.most)
    }

    deinit {
        touched.deallocate()
        left.deallocate()
        nodes.deallocate()
        nodeAge.deallocate()
    }

    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }

    // MARK: What the flight asks for

    /// A star comes in out of the dark, to be at `to` in `seconds`.
    func bring(to: SIMD2<Float>, in seconds: Float) {
        let n = caught + oldest
        coming = (SIMD2(Float(columns) + 3, to.y - 6 + Float(Self.hash(n, 41) % 13)), to, seconds, 0)
    }

    /// Where the one on its way in is to be now, as the raven moves.
    func aim(_ to: SIMD2<Float>) { if coming.age >= 0 { coming.to = to } }

    /// Hooked, at `at` (a bill, a claw, a wingtip): it flashes and joins the constellation. Past
    /// nine, the first one caught is let go into the dark.
    func take(at: SIMD2<Float>) {
        coming.age = -1
        flash = (at, 0)
        if caught == Self.most {
            let k = oldest % Self.most
            hang(SIMD2(nodes[k].x, nodes[k].y), pace: 0, hue: 1, number: oldest)
            oldest += 1
            caught -= 1
        }
        let k = (oldest + caught) % Self.most
        nodes[k] = SIMD4(at.x, at.y, 0, 0)
        nodeAge[k] = 0
        caught += 1
    }

    /// The constellation, and the stars still hanging, draw in to the bill.
    func gather() { if gathering < 0 { gathering = 0 } }

    /// One star is let go from the bill and sets itself at `to`, where it opens.
    func letGo(from: SIMD2<Float>, to: SIMD2<Float>) {
        guard letting < 0 else { return }
        letting = 0
        starFrom = from
        starAt = to
    }

    /// The still for Reduce Motion: the raven perched, its star out, everything else at rest.
    func settle(raven: SIMD2<Float>, star: SIMD2<Float>, perch: SIMD3<Int>) {
        light = raven
        strength = 1
        rich = 2
        rest = 0
        slide = 162
        closed = 0
        letting = 100
        starAt = star
        self.perch = perch
    }

    // MARK: Stepping

    /// A point of stream `r` at (x, y) has burnt down to nothing: the star it was around is left
    /// where it is. Call it for each point as its heat first falls under `burnt`, oldest first.
    func burn(_ r: Int, x: Float, y: Float, world: Int, speed: Float) {
        let c = Int(x.rounded(.down)) + world
        let i = c >= 0 ? c / Self.run : (c - Self.run + 1) / Self.run
        guard i > lastRun[r], c >= Self.seed(i, r) else { return }
        lastRun[r] = i
        guard x > -4, x < Float(columns), y > 0, y < Float(rows) - 1 else { return }
        hang(SIMD2(Float(Self.seed(i, r) - world), y.rounded()), pace: speed, hue: Self.hash(i, 9 + r) % 4 == 0 ? 4 : r == 0 ? 2 : 3, number: i * 4 + r)
    }

    private func hang(_ at: SIMD2<Float>, pace: Float, hue: Int, number: Int) {
        // Two side by side would be a smudge: the second is not kept.
        for i in 0..<Self.hanging where left[i][3] < left[i][4] && abs(left[i][0] - at.x) < 2.5 && abs(left[i][1] - at.y) < 2.5 { return }
        let long: Float = Self.hash(number, 7) % 3 == 0 ? 2.8 : 1.3
        left[nextLeft] = SIMD8(at.x, at.y, pace, 0, long + 0.008 * Float(Self.hash(number, 8) % 100), Float(hue), Float(number & 1023), Float(Self.hash(number, 10) % 100) * 0.4 - 20)
        nextLeft = (nextLeft + 1) % Self.hanging
    }

    /// Where star `n` of the constellation holds, from its middle: a loose ring behind the
    /// raven, seen from a little above, turning. z is toward us.
    private func place(_ n: Int) -> SIMD3<Float> {
        let a = turn - Float(n) * 0.68
        let out = 0.74 + 0.26 * Float(Self.hash(n, 51) % 100) / 100
        let up = Float(Self.hash(n, 52) % 100) / 100 - 0.5
        return SIMD3(cos(a) * 36 * out, sin(a) * 9.5 * out + up * 12, sin(a))
    }

    func step(dt: Float, raven: SIMD2<Float>, bill: SIMD2<Float>, speed: Float, lit: Float, open wings: Float, landing: Bool, thinking: Float) {
        clock += dt
        let k = 1 - exp(-dt * 9)
        light += (raven - light) * k
        strength += (lit - strength) * k
        rest = landing ? max(rest - dt * 1.6, 0) : 1
        // Whole steps a while apart: opening is quick, calming slow.
        rich += (wings * 3 - rich) * (1 - exp(-dt * (wings * 3 > rich ? 14 : 2.2)))
        self.bill = bill
        // The sky it carries slides slower than the farthest star, and never quite stops.
        if landing {
            // As the raven swings upright the sky in it turns a little, so its brightest stretch is
            // behind the wings when they open.
            if turned < 0 {
                turned = 0
                let at = Float(slide.truncatingRemainder(dividingBy: 80))
                turnBy = min(max(at > 42 ? 82 - at : 2 - at, -22), 22)
            }
            let before = smooth(0, 0.46, turned)
            turned += dt
            slide += Double(turnBy * (smooth(0, 0.46, turned) - before))
        } else {
            slide += Double(dt * (speed * 0.055 + 0.8))
        }

        for i in 0..<Self.hanging where left[i][3] < left[i][4] {
            // It lets go of the stream and slows to the pace of the far stars.
            let far = speed * 0.10
            left[i][2] = far + (left[i][2] - far) * exp(-dt * 7)
            left[i][0] -= left[i][2] * dt
            // Up or down a little as it comes loose, so they never lie in a row; then it is still.
            left[i][1] += left[i][7] * dt
            left[i][7] *= exp(-dt * 5)
            left[i][3] += dt
        }

        if !started { center = raven; started = true }
        center += (raven + SIMD2(-32, -1) - center) * (1 - exp(-dt * 5))
        turn += dt * (0.26 + 0.34 * min(thinking, 1.2)) * (landing ? 0.5 : 1)
        if coming.age >= 0 {
            coming.age = min(coming.age + dt, coming.length)
            if landing {
                // The answer came first: it is left where it had got to, one more in the dark.
                let u = coming.age / max(coming.length, 0.01)
                hang(coming.from + (coming.to - coming.from) * u, pace: speed, hue: 5, number: caught + oldest)
                coming.age = -1
            }
        }
        flash.age += dt

        if gathering >= 0 { gathering += dt }
        if letting >= 0 { letting += dt }
        for j in 0..<caught {
            let n = oldest + j, i = n % Self.most
            nodeAge[i] += dt
            var p = nodes[i]
            if gathering >= 0 {
                // The last one caught goes first, and pulls the rest in after it.
                let t = gathering - 0.028 * Float(caught - 1 - j)
                if t > 0 {
                    let to = bill - SIMD2(p.x, p.y)
                    let u = min(t / 0.34, 1)
                    let share = 1 - exp(-dt * (2.5 + 34 * u * u))
                    p.x += to.x * share
                    p.y += to.y * share
                    p.z = 0; p.w = 0
                    nodes[i] = p
                    continue
                }
            }
            let hold = place(n)
            let to = center + SIMD2(hold.x, hold.y)
            // Loose: a spring that runs a little past, softer the longer it has hung there.
            let stiff: Float = 46, drag: Float = 8.5
            p.z += ((to.x - p.x) * stiff - p.z * drag) * dt
            p.w += ((to.y - p.y) * stiff - p.w * drag) * dt
            p.x += p.z * dt
            p.y += p.w * dt
            nodes[i] = p
        }

        // A comet now and then, far off, falling across behind it all.
        if comet.z >= 0 {
            comet.x -= (120 + speed * 0.1) * dt
            comet.y += (120 + speed * 0.1) * 0.2 * dt
            // It goes out behind the raven, clear of the streams.
            if comet.x < light.x - 16 { comet.z = -1 }
        } else if !landing && clock > nextComet && !crowded {
            // Out from under the island's black, high ahead, along the way its tail lies.
            comet = SIMD3(Float(columns) * 0.86, 17 + Float(Self.hash(comets, 71) % 5), 1)
            nextComet = clock + 13 + Float(Self.hash(comets, 72) % 60) * 0.1
            comets += 1
        }
    }

    // MARK: Painting

    @inline(__always)
    private func dot(_ f: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ kind: Float, _ hue: Int, _ step: Int, over: Bool = true) {
        // Nothing of its own stands on the frame's edges, and toward the sides it goes down in steps.
        let edge = min(x, columns - 1 - x)
        guard edge >= 1, y >= 1, y < rows - 1, touchedCount < touchedMost else { return }
        let s = min(step, edge)
        guard s >= 0 else { return }
        let i = y * columns + x
        if !over && f[i] > 0 { return }
        f[i] = kind + Float(hue * 8 + s)
        touched[touchedCount] = Int32(i)
        touchedCount += 1
    }

    /// Clears what it painted last time. Before the streams are painted.
    func clear(_ f: UnsafeMutablePointer<Float>) {
        for n in 0..<touchedCount { f[Int(touched[n])] = 0 }
        touchedCount = 0
    }

    /// The far stars. Before the streams, which go over them.
    func paintFar(_ f: UnsafeMutablePointer<Float>, scroll: Double) {
        for layer in 0..<2 {
            let cell = layer == 0 ? 11 : 19
            let gone = Int((scroll * (layer == 0 ? 0.10 : 0.19)).rounded(.down))
            var i = gone / cell - 1
            while i * cell - gone < columns {
                let h = Self.hash(i, 80 + layer)
                if h % 100 < (layer == 0 ? 62 : 55) {
                    let x = i * cell + Self.hash(i, 82 + layer) % cell - gone
                    let y = 31 + Self.hash(i, 84 + layer) % (rows - 34)
                    let kind = Self.hash(i, 86 + layer) % 8
                    // Clear dark round the star it let go: hidden first by the dawn itself.
                    if letting > Self.setting + 0.12, abs(Float(x) - starAt.x) < 7, abs(Float(y) - starAt.y) < 6 { i += 1; continue }
                    dot(f, x, y, Self.behind, kind == 0 ? 2 : kind < 4 ? 4 : 5, layer == 0 ? (kind == 0 ? 3 : 2) : (kind == 0 ? 4 : 3))
                }
                i += 1
            }
        }
    }

    /// The stars left behind, the constellation, and the star let go. After the streams.
    func paintNear(_ f: UnsafeMutablePointer<Float>) {
        for i in 0..<Self.hanging {
            let s = left[i]
            guard s[3] < s[4] else { continue }
            var x = s[0], y = s[1]
            if gathering >= 0 {
                // Those near enough are drawn in too.
                let u = min(max(gathering - 0.0006 * Float(Int(s[6]) % 100), 0) / 0.34, 1)
                x += (bill.x - x) * u * u * u
                y += (bill.y - y) * u * u * u
                if u >= 1 { continue }
            }
            // It lights as the stream lets it go, holds, and goes out in flat steps.
            let aged = s[3] / s[4]
            let step = s[3] < 0.10 ? 6 : aged < 0.35 ? 5 : aged < 0.62 ? 4 : aged < 0.84 ? 3 : 2
            dot(f, Int(x.rounded()), Int(y.rounded()), Self.middle, s[3] < 0.10 ? 1 : Int(s[5]), step, over: s[3] < 0.10)
        }
        paintConstellation(f)
        if coming.age >= 0 {
            // It comes up out of the dark, brighter as it nears, a short tail behind it.
            let u = coming.age / max(coming.length, 0.01)
            let p = coming.from + (coming.to - coming.from) * u
            let step = u < 0.15 ? 3 : u < 0.35 ? 5 : 7
            let x = Int(p.x.rounded()), y = Int(p.y.rounded())
            for t in 1...4 where step - 2 * t > 0 {
                let q = coming.from + (coming.to - coming.from) * (u - Float(t) * 0.022)
                dot(f, max(Int(q.x.rounded()), x + t), Int(q.y.rounded()), Self.middle, 5, step - t - 1)
            }
            star(f, x, y, Self.front, step, u > 0.5 ? 4 : 0)
        }
        if flash.age < 0.12 {
            // The catch flares a pixel out from what hooked it, so the hook still shows: a point, a
            // cross with long arms, a star again.
            let x = Int(flash.at.x.rounded()) + 1, y = Int(flash.at.y.rounded())
            let arm = flash.age < 0.034 ? 1 : flash.age < 0.084 ? 3 : 1
            for k in 1...arm {
                let step = k == 1 ? 6 : k == 2 ? 5 : 3
                dot(f, x - k, y, Self.front, 5, step); dot(f, x + k, y, Self.front, 5, step)
                dot(f, x, y - k, Self.front, 5, step); dot(f, x, y + k, Self.front, 5, step)
            }
            dot(f, x, y, Self.front, 5, 7)
        }
        if letting >= 0 { paintStar(f) }
    }

    /// A star big enough to have a glow: one bright pixel, and its four neighbors dim.
    private func star(_ f: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ kind: Float, _ step: Int, _ glow: Int, hue: Int = 5) {
        if glow > 0 {
            let over = kind == Self.front || letting >= Self.setting
            dot(f, x - 1, y, kind, hue, glow, over: over); dot(f, x + 1, y, kind, hue, glow, over: over)
            dot(f, x, y - 1, kind, hue, glow, over: over); dot(f, x, y + 1, kind, hue, glow, over: over)
        }
        dot(f, x, y, kind, hue, step)
    }

    private func paintConstellation(_ f: UnsafeMutablePointer<Float>) {
        guard caught > 0 else { return }
        // Lines first, so every star sits over its ends.
        if caught > 1 {
            // Only the last five are joined; the older ones hang loose.
            for j in max(1, caught - 4)..<caught {
                let a = nodes[(oldest + j - 1) % Self.most], b = nodes[(oldest + j) % Self.most]
                let za = place(oldest + j - 1).z, zb = place(oldest + j).z
                // A new one's line runs out to it from the one before.
                let grown = min(max(nodeAge[(oldest + j) % Self.most] - 0.10, 0) / 0.16, 1)
                line(f, SIMD2(a.x, a.y), SIMD2(b.x, b.y), upTo: grown, near: za + zb > 0)
            }
        }
        for j in 0..<caught {
            let i = (oldest + j) % Self.most
            let p = nodes[i]
            let near = place(oldest + j).z > -0.15
            if gathering >= 0, abs(p.x - bill.x) + abs(p.y - bill.y) < 2 { continue }
            // On its way in to the bill it passes in front of the raven.
            star(f, Int(p.x.rounded()), Int(p.y.rounded()), gathering >= 0 ? Self.front : Self.middle, near || nodeAge[i] < 0.4 ? 7 : 6, near ? 4 : 2)
        }
    }

    /// One clean pixel of line, stopping short of the star at each end, as a star chart draws it.
    private func line(_ f: UnsafeMutablePointer<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, upTo grown: Float, near: Bool) {
        let x0 = Int(a.x.rounded()), y0 = Int(a.y.rounded()), x1 = Int(b.x.rounded()), y1 = Int(b.y.rounded())
        let n = max(abs(x1 - x0), abs(y1 - y0))
        guard n > 5 else { return }
        let last = Int(Float(n) * grown)
        for k in 3..<max(min(last + 1, n - 2), 4) {
            // Rounded the same way from either end, so it never kinks as it turns.
            let x = x0 + Int((Float((x1 - x0) * k) / Float(n)).rounded()), y = y0 + Int((Float((y1 - y0) * k) / Float(n)).rounded())
            // Behind a stream: over it, a dim line would read as a crack.
            dot(f, x, y, Self.middle, near ? 5 : 4, 3, over: false)
        }
    }

    /// The star on its way out of the bill, its dawn, and the star after.
    private func paintStar(_ f: UnsafeMutablePointer<Float>) {
        let cx = Int(starAt.x.rounded()), cy = Int(starAt.y.rounded())
        if letting < Self.setting {
            for t in stride(from: 3, through: 0, by: -1) {
                let u = min(max(letting - Float(t) * 0.022, 0) / Self.setting, 1)
                let e = 1 - (1 - u) * (1 - u)
                var p = starFrom + (starAt - starFrom) * e
                p.y -= 3.5 * sin(u * .pi)
                let x = Int(p.x.rounded()), y = Int(p.y.rounded())
                if t > 0 { dot(f, x, y, Self.front, t == 1 ? 6 : 7, 6 - t) } else { star(f, x, y, Self.front, 7, 5, hue: 6) }
            }
            return
        }
        // Its small dawn: a line of light first, then a low dome over it in the hour's bands, held a
        // moment, then down again from the outside in, until only the star is left.
        let t = (letting - Self.setting) / Self.dawning
        if t < 1 {
            let wide = 14 * smooth(0, 0.16, t) * (1 - smooth(0.45, 1, t))
            let high = 9.5 * smooth(0.08, 0.34, t) * (1 - smooth(0.48, 0.96, t))
            let deep = 3.6 * smooth(0.12, 0.34, t) * (1 - smooth(0.44, 0.8, t))
            // It cools as it sets: every band moves one out.
            let cool = t < 0.5 ? 0 : t < 0.68 ? 1 : t < 0.84 ? 2 : 3
            let bands: (Int) -> (Int, Int) = { b in
                switch b { case 0: (6, 7); case 1: (6, 6); case 2: (7, 6); case 3: (7, 4); case 4: (4, 3); default: (4, 2) }
            }
            let w = Int(wide.rounded())
            for dx in -w...w {
                for dy in -Int(high.rounded(.up))...Int(deep.rounded(.up)) {
                    let u = Float(dx) / max(wide, 0.5), v = Float(dy) / max(dy < 0 ? high : deep, 0.5)
                    let r = dy == 0 ? abs(u) : (u * u + v * v).squareRoot()
                    guard r <= 1 else { continue }
                    let b = min((dx * dx + dy * dy < 6 ? 0 : r < 0.42 ? 1 : r < 0.60 ? 2 : r < 0.76 ? 3 : r < 0.90 ? 4 : 5) + cool, 5)
                    let (hue, step) = bands(b)
                    dot(f, cx + dx, cy + dy, Self.middle, hue, step)
                }
            }
        }
        // What stays: the star, a glow round it, and a fainter round to that.
        if t > 0.6 {
            for dy in -2...2 {
                for dx in -2...2 {
                    let d = dx * dx + dy * dy
                    if d == 2 { dot(f, cx + dx, cy + dy, Self.middle, 7, 3, over: t >= 1) }
                    if d == 4 || d == 5 { dot(f, cx + dx, cy + dy, Self.middle, 7, 1, over: t >= 1) }
                }
            }
        }
        star(f, cx, cy, Self.middle, 7, t > 0.06 && t < 0.6 ? 0 : 6, hue: 6)
    }

    // MARK: The field

    /// Writes the lights and the pieces, once a frame.
    func write(_ f: UnsafeMutablePointer<Float>, scroll: Double) {
        f[0] = Float(Int(slide) % 160)
        f[1] = rich.rounded()
        f[2] = light.x; f[3] = light.y
        f[4] = 58
        f[5] = strength
        f[6] = rest
        f[7] = starAt.x.rounded() + 0.5; f[8] = starAt.y.rounded() + 0.5
        // The raven's front is lit in whole steps: up with the dawn, down to a glow that stays.
        let t = letting - Self.setting
        f[9] = t < 0 ? 0 : t < 0.08 ? 2 : t < 0.46 ? 3 : 2
        let o = f + 12
        for s in 0..<Self.slots { o[s * 4] = 0 }
        crowded = false
        func set(_ s: Int, _ piece: Int, _ x: Int, _ y: Int, _ layer: Int, _ over: Bool) {
            let p = o + s * 4
            p[0] = Float(piece + 1); p[1] = Float(x); p[2] = Float(y); p[3] = Float(layer + (over ? 4 : 0))
        }
        // Everything stands in the world and comes in past the right edge, where no light reaches.
        // Each layer goes at its own pace, its things a long way apart, no two layers in step.
        let slip = closed == .infinity ? 0 : (scroll - closed) * 0.8
        func layer(_ first: Int, _ count: Int, pace: Double, gap: Int, start: Int, depth: Int, _ pick: (Int) -> (piece: Int, top: Int, turns: Bool)) {
            let gone = Int((scroll * pace + (depth == 0 ? 0 : slip)).rounded(.down))
            let shut = closed == .infinity ? Int.max : Int((closed * pace).rounded(.down)) + columns
            func at(_ i: Int) -> Int { start + i * gap + Self.hash(i, 90 + first) % (gap / 4) }
            var i = max((gone - start) / gap - 1, 0)
            while at(i) + 60 < gone { i += 1 }
            for s in 0..<count {
                let x = at(i + s)
                guard x - gone < columns, x < shut else { break }
                let p = pick(i + s)
                if depth == 0 && x - gone > columns / 3 { crowded = true }
                set(first + s, p.piece, x - gone, p.top + Self.hash(i + s, 95 + first) % 4, depth, p.turns)
            }
        }
        layer(0, 2, pace: 0.30, gap: 330, start: 225, depth: 0) { i in
            switch i % 5 {
            case 0: (Piece.ringed, 28, false)
            case 1: (Piece.galaxy, 32, i % 2 == 0)
            case 2: (Piece.moon, 50, false)
            case 3: (Piece.seven, 32, i % 2 == 0)
            default: (Piece.smallMoon, 33, false)
            }
        }
        let tick = Int(clock * 7) & 3
        layer(2, 2, pace: 0.82, gap: 250, start: 260, depth: 1) { i in
            switch i % 4 {
            case 0: (Piece.tumble + tick, 57, false)
            case 1: (Piece.rock, 54, false)
            case 2: (Piece.tumble + (3 - tick), 31, true)
            default: (Piece.shard, 57, false)
            }
        }
        layer(4, 1, pace: 0.52, gap: 210, start: 190, depth: 1) { i in
            (i % 2 == 0 ? Piece.longDust : Piece.thinDust, i % 2 == 0 ? 52 : 34, i % 3 == 1)
        }
        if near {
            layer(7, 1, pace: 1.9, gap: 900, start: 640, depth: 2) { i in
                i % 2 == 0 ? (Piece.nearBoulder, 58, false) : (Piece.nearRock, 56, i % 4 == 1)
            }
        }
        if comet.z >= 0 { set(5, Piece.comet, Int(comet.x.rounded()), Int(comet.y.rounded()), 1, false) }
        if perch.x > 0 { set(Self.slots - 2, perch.x - 1, perch.y, perch.z, 3, false) }
    }
}

private func clamp(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max(v, a), b) }

private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = clamp((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}
