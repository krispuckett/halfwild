import Foundation
import simd

/// Pixel dolphin's simulation: a dolphin in pixel art that finds its way by sound through black
/// water while the agent works. It clicks, and each click draws for a blink what is hidden ahead
/// (PixelDolphinWorld); its fin and flukes leave two glowing sheets. Every step is a big move, a
/// different one each time; two more dolphins join it. The answer is a pearl it hears far below: it
/// dives for it, comes up fast, leaps with it, and sets it afloat in front of us. Everything here
/// is in art pixels (four of a 3x screen's), the frame's top left at 0, y down.
///
/// It swims all the time it can: `swim` is a wave it follows, the pitch of the wave the pitch of the
/// drawing, a stroke of the flukes under it, and now and then a coast. An act is a run of drawn
/// frames (`Cue`) and a path of its own (`Key`). Before a big one it levels out for a few frames,
/// so any act can follow any other.
///
/// The field:
///   0       1 once made
///   1       the dolphin's frame (IslandPixelDolphin.metal, pd_frames), -1 when it is under
///   2, 3    its body's center, whole art pixels
///   4       below this row it is under water and only a dark shape
///   5       how far the glint along its back has swung, -1 to 1 or so
///   6, 7    the grid's columns and rows
///   8-10    the first of the company: its frame, -1 when away, and its center
///   11-13   the second
///   14, 15  the forehead, for the blink a click lights it; -99 the rest of the time
///   16...   the water (PixelDolphinWorld), then the grid, row by row from the top
final class IslandPixelDolphinSim: TalkSimulation {
    static let rate: Double = 120

    /// One art pixel, points: four pixels of a 3x screen, which every phone with an island has.
    static let art: Float = 4.0 / 3.0
    static let worldAt = 16
    static let header = worldAt + PixelDolphinWorld.size

    /// A frame and how long it is held, in sixtieths of a second.
    typealias Cue = (frame: Int, ticks: Int)
    /// A place on an act's path: sixtieths in, how far ahead of its place the dolphin is and how far
    /// below, art pixels, and how fast the water goes by, 1 its usual pace.
    typealias Key = (tick: Float, ahead: Float, down: Float, pace: Float)

    // BEGIN DOLPHIN
    /// The dolphin's frames by name, the first of each run. A stroke is ten beats, 0 to 9, at seven
    /// pitches (swim: 30, 15 and 7 down, level, 7, 15 and 30 up) and three (fast, a deeper stroke: 15 down, level, 15 up); glide is 15 degrees a frame from 75 down to 75
    /// up; spin 30 degrees of roll a frame; loop 30 degrees round a frame; the company's stroke is eight.
    enum Pose {
        static let swimDown30 = 0, swimDown15 = 10, swimDown7 = 20, swim = 30, swimUp7 = 40, swimUp15 = 50
        static let swimUp30 = 60, fastDown15 = 70, fast = 80, fastUp15 = 90, glide = 100, chirp = 111
        static let glance = 114, spin = 117, leap = 129, loop = 138, stand = 150, fall = 154
        static let turn = 157, hero = 165, up = 176, give = 182, half = 187, us = 188
        static let usBlink = 189, nod = 190, laugh = 193, tilt = 195, tiltBlink = 196, puff = 197
        static let peek = 199, peekBlink = 201, call = 202, podDown20 = 204, pod = 212, podUp20 = 220
        static let podleap = 228, podroll = 233
        static let count = 239
    }
    /// Points on the dolphin a frame has, in this order.
    enum Mark: Int {
        /// The beak's tip.
        case beak
        /// What it carries, just past the beak.
        case gift
        /// The forehead, where its clicks leave.
        case melon
        /// The blowhole, breath.
        case blow
        /// The eye.
        case eye
        /// The back fin's tip.
        case fin
        /// The near flipper's tip.
        case flipper
        /// The near fluke's tip.
        case tipN
        /// The far fluke's tip.
        case tipF
        /// Where the flukes start.
        case tail
    }
    static let marks = 10
    /// Where they are, from the body's center, half art pixels, x then y down, 10 a frame.
    static let marksAt: [Int8] = [
        34,18,38,21,26,9,20,0,19,7,-6,-24,-10,12,-44,-34,-38,-42,-36,-26,34,18,38,21,26,9,20,0,19,7,-8,-24,-10,
        12,-48,-26,-44,-34,-40,-20,34,18,38,21,26,9,20,0,19,7,-8,-26,-10,12,-54,-20,-48,-28,-43,-14,32,20,36,23,
        24,11,19,2,17,9,-8,-24,-12,14,-58,-12,-52,-20,-44,-11,32,20,36,23,24,11,19,2,17,9,-2,-24,-14,12,-58,-12,
        -52,-20,-43,-14,32,20,36,23,24,11,19,2,17,9,2,-24,-12,12,-56,-16,-50,-24,-40,-21,32,20,36,23,24,11,19,2,
        17,9,4,-24,-12,10,-52,-24,-46,-32,-36,-28,32,20,36,23,24,11,19,2,17,9,2,-22,-12,10,-48,-32,-42,-40,-32,
        -33,32,20,36,23,24,11,19,2,17,9,0,-22,-12,12,-44,-36,-38,-44,-31,-33,32,20,36,23,24,11,19,2,17,9,-4,-22,
        -12,12,-44,-36,-38,-44,-33,-30,37,11,42,12,28,3,20,-4,19,3,-10,-20,-8,14,-52,-20,-46,-30,-41,-15,37,11,
        42,12,28,3,20,-4,19,3,-14,-20,-8,14,-54,-12,-50,-22,-43,-8,37,11,42,12,28,3,20,-4,19,3,-14,-22,-8,14,
        -56,-4,-52,-12,-44,-2,35,11,40,12,26,3,18,-4,17,3,-14,-24,-10,14,-60,0,-56,-8,-46,0,35,11,40,12,26,3,18,
        -4,17,3,-10,-24,-10,14,-60,2,-54,-8,-45,-4,35,13,40,14,26,5,18,-2,17,5,-6,-24,-10,16,-58,-2,-54,-10,-44,
        -9,35,13,40,14,26,5,19,-2,17,5,-4,-22,-10,14,-56,-10,-52,-18,-42,-17,35,13,40,14,26,5,18,-2,17,5,-4,-22,
        -10,14,-54,-18,-50,-28,-40,-23,35,11,40,12,26,3,18,-4,17,3,-6,-22,-10,14,-52,-26,-48,-34,-38,-26,37,11,
        42,12,28,3,20,-4,19,3,-8,-22,-8,14,-50,-26,-46,-34,-38,-22,38,5,43,6,27,-2,19,-7,19,1,-14,-20,-8,14,-54,
        -14,-50,-24,-43,-11,38,5,43,6,27,-2,18,-7,19,1,-16,-20,-6,14,-56,-6,-52,-16,-44,-3,38,5,43,6,27,-1,18,
        -7,19,1,-18,-20,-6,14,-58,2,-54,-6,-44,4,38,7,43,8,27,1,19,-5,19,3,-16,-20,-8,16,-58,10,-54,2,-43,7,38,
        6,43,7,27,1,19,-6,19,3,-12,-22,-8,16,-58,10,-52,2,-43,3,38,6,43,7,27,1,19,-6,19,3,-8,-24,-8,14,-56,4,
        -54,-4,-43,-5,38,6,43,7,27,1,19,-6,19,3,-4,-24,-8,14,-56,-4,-52,-12,-43,-13,38,7,43,7,27,1,19,-6,19,3,
        -4,-22,-8,14,-56,-12,-52,-22,-41,-19,38,7,43,8,27,1,19,-6,19,3,-6,-22,-8,14,-54,-18,-50,-26,-40,-20,38,
        7,43,8,27,1,19,-5,19,3,-10,-20,-8,16,-54,-18,-50,-26,-41,-16,38,1,43,1,27,-4,17,-9,19,-1,-16,-18,-4,16,
        -56,-8,-52,-16,-43,-5,38,1,43,1,27,-4,17,-9,19,-1,-18,-18,-6,16,-58,0,-52,-8,-44,3,38,1,43,1,27,-4,17,
        -9,19,-1,-20,-18,-6,16,-56,10,-54,2,-43,9,38,1,43,1,27,-4,18,-9,19,-1,-18,-20,-6,16,-56,14,-52,6,-42,11,
        38,3,43,3,27,-2,18,-7,19,1,-14,-20,-6,16,-56,18,-52,10,-42,9,38,3,43,3,27,-2,18,-7,19,1,-10,-22,-6,16,
        -56,12,-52,4,-43,1,38,3,43,3,27,-2,18,-7,19,1,-8,-22,-6,16,-56,4,-54,-6,-44,-7,38,3,43,3,27,-2,18,-7,19,
        1,-8,-22,-6,16,-58,-6,-54,-14,-43,-13,38,3,43,3,27,-2,18,-7,19,1,-10,-20,-6,16,-56,-12,-52,-20,-42,-14,
        38,1,43,1,27,-4,18,-9,19,-1,-14,-20,-6,14,-54,-14,-52,-22,-42,-12,38,-3,43,-3,26,-7,16,-10,19,-3,-18,
        -16,-4,16,-56,0,-52,-10,-43,1,38,-3,43,-4,26,-7,16,-10,19,-3,-20,-14,-4,16,-56,8,-52,0,-43,9,38,-3,43,
        -4,26,-7,16,-10,19,-3,-22,-14,-4,16,-54,18,-52,8,-41,15,38,-3,43,-4,26,-7,16,-11,19,-3,-20,-18,-4,16,
        -54,22,-50,14,-40,16,38,-3,43,-4,26,-7,17,-11,19,-3,-16,-20,-4,16,-54,22,-50,14,-41,12,38,-1,43,-2,26,
        -5,17,-9,19,-1,-14,-20,-4,18,-54,20,-52,10,-43,7,38,-1,43,-2,26,-5,17,-9,19,-1,-10,-20,-4,16,-56,10,-54,
        2,-44,-1,38,-1,43,-2,26,-5,17,-9,19,-1,-10,-20,-4,16,-58,2,-54,-6,-44,-7,38,-3,43,-4,26,-7,17,-11,19,-3,
        -12,-20,-4,16,-58,-6,-54,-14,-43,-10,38,-3,43,-4,26,-7,17,-11,19,-3,-16,-18,-4,16,-56,-6,-54,-14,-43,-6,
        35,-9,40,-10,23,-11,13,-14,17,-9,-22,-14,-4,16,-58,6,-54,-2,-44,6,35,-9,40,-10,23,-11,13,-14,17,-9,-24,
        -12,-4,16,-56,14,-52,6,-42,14,35,-9,40,-10,23,-11,13,-14,17,-9,-24,-12,-4,16,-54,24,-50,14,-40,20,35,-7,
        40,-9,23,-9,13,-12,17,-7,-22,-14,-4,18,-52,30,-50,22,-38,23,37,-7,42,-9,25,-9,16,-12,19,-7,-18,-16,-2,
        18,-50,30,-46,22,-38,19,37,-7,42,-9,25,-9,16,-12,19,-7,-16,-20,-2,16,-50,26,-48,16,-41,12,37,-7,42,-9,
        25,-9,16,-12,19,-7,-14,-20,-2,16,-54,18,-52,8,-43,4,37,-7,42,-9,25,-9,16,-12,19,-7,-12,-20,-2,16,-56,8,
        -54,0,-44,-2,35,-7,40,-9,23,-9,14,-12,17,-7,-16,-18,-4,16,-58,2,-56,-6,-46,-3,35,-9,40,-10,23,-11,13,
        -14,17,-9,-18,-16,-4,14,-56,0,-56,-8,-45,-1,32,-17,36,-19,20,-16,10,-16,13,-11,-24,-6,0,16,-52,22,-52,
        12,-40,18,32,-17,36,-19,20,-16,9,-16,13,-11,-24,-4,0,16,-48,30,-48,20,-36,25,32,-17,36,-20,20,-16,10,
        -16,13,-11,-26,-6,0,16,-44,36,-44,28,-32,31,32,-17,36,-20,20,-16,10,-16,13,-11,-26,-8,0,16,-42,42,-40,
        34,-31,31,32,-17,36,-20,20,-16,10,-16,13,-11,-24,-12,0,16,-42,42,-40,34,-33,28,34,-15,38,-18,22,-14,12,
        -14,15,-9,-20,-14,2,18,-42,38,-42,30,-36,24,34,-15,38,-18,22,-14,12,-14,15,-9,-18,-14,0,18,-48,32,-46,
        22,-40,17,34,-17,38,-20,22,-16,12,-16,15,-11,-18,-16,0,16,-52,22,-50,12,-43,9,32,-17,36,-20,20,-16,10,
        -16,13,-11,-20,-14,0,16,-56,16,-54,10,-44,7,32,-17,36,-19,20,-16,10,-16,13,-11,-22,-10,0,16,-56,16,-54,
        8,-43,11,37,9,42,10,28,1,20,-6,19,1,-12,-22,-8,12,-50,-24,-44,-32,-39,-17,37,9,42,10,28,1,20,-6,19,1,
        -16,-20,-8,14,-54,-12,-48,-22,-43,-7,37,11,42,12,28,3,20,-4,19,3,-16,-20,-8,16,-56,2,-52,-8,-44,4,37,11,
        42,12,28,3,20,-4,19,3,-12,-22,-8,14,-56,6,-52,-2,-42,5,35,13,40,14,26,5,18,-2,17,5,-10,-24,-10,16,-58,8,
        -54,-2,-43,1,35,12,40,14,26,5,19,-2,17,5,-4,-24,-10,14,-56,0,-52,-8,-42,-9,35,13,40,14,26,5,19,-2,17,5,
        0,-22,-12,14,-54,-12,-50,-20,-40,-20,35,13,40,14,26,5,19,-2,17,5,0,-22,-12,14,-52,-22,-46,-32,-37,-27,
        35,11,40,12,26,3,18,-4,17,3,-4,-22,-10,12,-50,-30,-44,-38,-35,-30,37,11,42,12,28,3,20,-4,19,3,-8,-20,-8,
        14,-46,-28,-42,-36,-35,-24,38,1,43,1,27,-4,17,-9,19,-1,-18,-16,-6,16,-54,-8,-50,-18,-42,-5,38,1,43,1,27,
        -4,17,-9,19,-1,-20,-14,-6,16,-56,2,-52,-6,-43,6,38,1,43,1,27,-4,17,-9,19,-1,-22,-16,-6,16,-56,14,-52,6,
        -41,14,38,1,43,1,27,-4,17,-9,19,-1,-18,-20,-6,16,-54,20,-50,12,-40,16,38,3,43,3,27,-2,18,-7,19,1,-14,
        -22,-6,16,-52,20,-50,12,-40,12,38,2,43,2,27,-2,18,-7,19,1,-8,-22,-6,16,-54,14,-50,4,-42,2,38,3,43,3,27,
        -2,18,-7,19,1,-6,-24,-6,16,-54,2,-52,-6,-43,-10,38,3,43,3,27,-2,18,-7,19,1,-6,-22,-6,16,-56,-10,-50,-20,
        -41,-18,38,3,43,3,27,-2,18,-7,19,1,-8,-20,-6,16,-54,-16,-50,-24,-40,-19,38,1,43,1,27,-4,18,-9,19,-1,-12,
        -20,-6,14,-54,-16,-50,-26,-40,-15,35,-9,40,-10,23,-11,13,-14,17,-9,-22,-12,-4,16,-56,4,-52,-4,-42,5,35,
        -9,40,-10,23,-11,13,-13,17,-9,-24,-10,-2,16,-54,16,-50,8,-40,16,35,-9,40,-10,23,-11,13,-14,17,-9,-26,
        -10,-2,16,-50,28,-48,18,-37,24,35,-9,40,-10,23,-11,13,-14,17,-9,-24,-14,-4,16,-46,32,-44,24,-35,25,37,
        -8,42,-9,25,-9,16,-12,19,-7,-18,-18,-2,16,-46,34,-42,24,-35,21,37,-8,42,-9,25,-9,16,-12,19,-7,-14,-20,
        -2,16,-48,26,-46,16,-39,12,37,-6,42,-7,25,-7,16,-10,19,-5,-10,-20,-4,18,-52,16,-50,8,-43,3,37,-7,42,-9,
        25,-9,16,-12,19,-7,-10,-20,-4,16,-56,4,-52,-6,-44,-7,37,-7,42,-9,25,-9,16,-12,19,-7,-12,-18,-2,16,-56,
        -4,-52,-12,-42,-9,35,-9,40,-10,23,-11,13,-14,17,-9,-18,-16,-4,14,-56,-4,-54,-12,-43,-5,10,35,11,40,11,
        24,14,14,9,17,16,-18,-12,-2,-16,-54,-8,-60,-9,-45,18,32,20,36,16,20,16,10,11,13,10,-22,-14,0,-30,-50,
        -24,-56,-22,-42,27,27,31,31,22,17,19,7,13,13,6,-24,-12,4,-42,-40,-36,-46,-30,-34,32,20,36,23,24,11,19,2,
        17,9,-2,-24,-12,8,-52,-28,-46,-36,-39,-25,35,11,40,12,26,3,18,-4,17,3,-8,-24,-10,10,-58,-16,-54,-24,-44,
        -16,38,1,43,1,27,-4,18,-9,19,-1,-14,-22,-8,10,-60,-2,-56,-10,-45,-5,35,-7,40,-9,23,-9,13,-12,17,-7,-20,
        -16,-6,14,-58,14,-56,6,-45,8,32,-17,36,-20,20,-16,10,-16,13,-11,-22,-12,-4,14,-54,28,-50,22,-41,19,27,
        -25,31,-28,16,-20,7,-18,13,-13,-22,-4,0,14,-42,40,-40,34,-33,29,18,-31,20,-36,9,-24,0,-19,7,-17,-24,0,2,
        12,-32,50,-30,42,-25,37,10,-35,11,-40,3,-26,-4,-19,3,-17,-22,8,6,12,-16,54,-16,54,-13,42,37,-5,42,-7,25,
        -7,16,-10,19,-5,-14,-20,-2,18,-58,8,-56,0,-44,3,37,-5,42,-7,25,-7,16,-10,19,-5,-14,-20,-4,16,-58,4,-56,
        -4,-45,1,38,1,43,1,27,-4,18,-9,19,-1,-14,-22,-6,12,-58,-2,-56,-10,-45,-4,37,6,42,6,30,-4,15,-8,13,-1,
        -14,-20,-10,14,-56,6,-54,-2,-43,2,37,6,42,6,30,-4,15,-8,10,2,-14,-20,-10,14,-56,2,-54,-6,-43,-1,37,6,42,
        6,30,-4,15,-8,13,-1,-14,-20,-10,14,-58,0,-54,-8,-43,-3,38,3,43,3,27,-2,18,-7,19,1,-12,-20,-8,10,-58,-4,
        -56,8,-45,0,38,3,43,3,26,-1,17,-5,19,5,-12,-22,-8,14,-58,-4,-54,-2,-45,-4,38,3,43,3,26,1,17,-1,18,7,-14,
        -18,-6,14,-58,-4,-56,-12,-45,-7,38,3,43,3,26,3,16,3,18,10,-14,-8,-4,12,-60,-2,-54,-18,-44,-9,38,3,43,3,
        26,5,16,8,19,-3,-16,2,-4,-14,-60,0,-54,-22,-44,-8,38,1,43,1,26,4,17,9,19,-3,-18,12,-6,-14,-58,0,-56,-20,
        -45,-8,38,1,43,1,27,4,18,9,19,1,-16,18,-8,-8,-58,0,-58,-12,-45,-4,38,1,43,1,27,3,19,7,19,5,-12,20,-4,
        -14,-56,0,-58,-2,-45,0,38,1,43,1,27,1,19,3,18,5,-10,16,-6,-14,-54,-2,-58,6,-45,3,38,1,43,1,27,-1,19,-2,
        19,-8,-3,3,-6,-12,-56,-4,-58,14,-44,5,38,1,43,1,27,-3,19,-6,18,-7,-4,-3,-8,-6,-58,-6,-56,16,-44,4,38,1,
        43,1,27,-4,19,-9,19,-5,-12,-14,-6,2,-60,-6,-56,14,-45,2,27,-25,31,-28,16,-20,7,-18,13,-13,-24,-6,6,16,
        -48,34,-44,26,-34,27,25,-25,29,-28,14,-20,5,-18,11,-13,-26,-2,6,16,-34,50,-36,40,-27,36,32,-19,36,-22,
        20,-18,10,-18,13,-13,-24,-6,4,16,-32,46,-38,38,-31,30,35,-9,40,-11,23,-11,13,-14,17,-9,-24,-10,0,18,-36,
        42,-44,34,-35,27,38,-1,43,-1,27,-6,18,-11,19,-3,-20,-16,-2,16,-44,32,-50,22,-40,17,37,9,42,10,28,1,20,
        -6,19,1,-16,-20,-6,16,-56,18,-54,4,-43,7,34,18,38,21,26,9,21,0,19,7,-10,-22,-10,16,-60,-2,-54,-12,-44,
        -5,27,25,31,29,22,15,19,5,13,11,-2,-26,-14,12,-52,-28,-46,-36,-40,-23,20,32,22,36,18,20,18,10,13,13,10,
        -24,-14,8,-34,-46,-28,-52,-25,-38,36,7,41,7,25,2,16,-3,17,5,10,-18,-10,16,-6,-52,0,-56,-7,-42,34,-11,38,
        -14,22,-10,12,-10,15,-5,-2,-20,-2,18,-34,-42,-26,-48,-27,-34,24,-27,26,-32,15,-20,6,-16,13,-13,-10,-20,
        6,16,-50,-22,-44,-30,-38,-17,6,-36,6,-41,2,-25,-3,-17,5,-17,-18,-12,10,10,-56,4,-52,-4,-42,4,-14,-34,
        -16,-38,-12,-22,-12,-12,-7,-15,-22,0,10,4,-48,32,-44,24,-34,25,-28,-24,-32,-27,-20,-15,-15,-6,-13,-13,
        -18,10,8,-4,-24,50,-22,42,-15,38,-36,-7,-41,-7,-25,-2,-16,3,-17,-5,-10,18,2,-8,4,56,4,56,7,42,-34,11,
        -38,14,-22,10,-12,10,-15,5,2,20,-4,-10,30,48,30,42,27,34,-24,27,-26,32,-15,20,-6,16,-13,13,10,20,-12,-8,
        46,26,48,24,38,17,-6,36,-6,41,-2,25,3,17,-5,17,18,12,-16,-2,52,0,54,-2,42,-4,14,34,16,38,12,22,12,12,7,
        15,22,0,-16,4,44,-26,48,-28,34,-25,28,24,32,27,20,15,15,6,13,13,18,-10,-14,12,20,-44,26,-46,15,-38,16,
        -33,18,-38,6,-26,-2,-21,5,-19,-22,4,8,2,-42,34,-38,26,-27,31,16,-33,18,-38,6,-26,-2,-20,5,-19,-22,4,10,
        8,-40,34,-36,26,-26,30,14,-33,16,-38,4,-26,-4,-20,3,-19,-22,4,4,6,-36,42,-34,36,-26,33,16,-33,18,-38,6,
        -26,-2,-20,5,-19,-22,4,8,8,-36,40,-34,32,-24,33,25,-27,28,-30,15,-22,6,-19,7,-17,-22,-2,-8,-6,-30,50,
        -22,48,-23,37,35,-10,40,-11,25,-10,16,-11,15,-11,-16,-8,-6,-14,-50,32,-40,36,-38,24,38,0,43,0,27,-4,18,
        -8,19,-5,-14,-16,2,-8,-58,10,-54,14,-44,7,38,0,43,0,27,-4,18,-9,19,-1,-14,-18,-4,14,-60,4,-58,-8,-46,-2,
        35,3,40,4,24,-1,15,-6,15,3,-16,-12,-8,18,-60,10,-60,-10,-47,0,37,8,42,8,30,-2,14,-5,13,1,-16,-14,-10,14,
        -56,8,-58,-10,-44,-1,29,8,34,8,22,-2,9,-6,9,1,-18,-18,-16,12,-54,2,-52,-14,-40,-6,29,8,34,8,22,-2,9,-6,
        9,1,-16,-20,-16,12,-48,-2,-38,-18,-32,-8,35,8,40,8,28,-2,12,-5,11,1,-18,-18,-14,14,-44,-4,-28,-18,-30,
        -8,35,3,41,3,24,-2,15,-7,15,3,-18,-16,-8,16,-50,-2,-36,-16,-36,-7,38,0,43,1,27,-4,18,-9,19,-1,-14,-20,
        -2,12,-60,0,-50,-12,-43,-4,10,-35,11,-40,3,-26,-4,-18,3,-17,-24,6,8,12,-26,52,-24,46,-17,41,18,-31,20,
        -36,9,-24,0,-19,7,-17,-24,6,6,14,-16,56,-20,50,-14,42,25,-27,29,-30,14,-22,4,-19,11,-15,-24,4,12,14,-12,
        56,-22,50,-15,41,30,-19,34,-22,18,-18,7,-18,11,-13,-26,2,6,18,-12,54,-22,52,-18,41,35,-11,40,-12,23,-13,
        13,-16,17,-11,-26,0,4,18,-12,52,-24,50,-19,39,36,-3,41,-3,25,-8,15,-13,17,-5,-28,-6,0,18,-22,48,-32,44,
        -27,34,37,7,42,8,28,-1,20,-8,19,-1,-22,-14,-4,18,-36,40,-44,30,-35,24,34,16,38,19,26,7,20,-2,19,5,-16,
        -20,-8,18,-56,18,-56,4,-44,6,27,25,31,29,22,14,19,5,13,11,-6,-24,-14,16,-58,-16,-52,-26,-44,-16,20,32,
        23,36,18,20,17,10,13,13,6,-24,-14,4,-40,-42,-34,-50,-30,-35,10,35,12,40,11,24,14,14,9,17,16,-20,-14,0,
        -18,-54,-12,-60,-13,-44,8,-7,9,-12,1,2,-6,10,1,11,-10,33,-6,20,0,18,0,18,0,18,18,-19,20,-24,9,-12,0,-7,
        7,-5,-16,16,14,16,0,18,0,18,0,18,25,-33,29,-36,14,-28,4,-25,11,-21,-20,4,12,8,0,18,0,18,0,18,32,-29,36,
        -32,20,-28,9,-28,13,-23,-20,2,10,8,0,18,0,18,0,18,35,-17,40,-19,23,-19,13,-22,17,-17,-22,4,6,14,0,18,0,
        18,0,18,40,-5,45,-5,29,-10,19,-15,21,-7,-20,6,6,16,0,18,0,18,0,18,41,5,46,6,32,-3,24,-10,23,-3,-20,6,4,
        18,0,18,0,18,0,18,40,14,44,17,32,5,26,-4,25,3,-20,6,0,18,0,18,0,18,0,18,41,5,46,6,32,-3,24,-10,23,-3,
        -20,4,2,18,0,18,0,18,0,18,40,-5,45,-5,29,-10,19,-15,21,-7,-20,4,4,18,0,18,0,18,0,18,40,-5,45,-5,29,-10,
        19,-15,19,-5,-20,4,4,18,0,18,0,18,0,18,39,-2,44,-2,32,-12,16,-15,15,-9,-20,2,-12,16,0,18,0,18,0,18,33,
        -2,38,-2,26,-12,12,-15,13,-9,-20,0,-12,16,0,18,0,18,0,18,33,-2,38,-2,26,-12,12,-15,8,-6,-20,0,-12,16,0,
        18,0,18,0,18,33,0,38,0,26,-10,12,-13,13,-7,-20,0,-12,16,0,18,0,18,0,18,37,4,42,4,30,-6,15,-12,15,-5,-18,
        0,-12,16,0,18,0,18,0,18,37,10,42,10,30,0,15,-6,10,3,-18,4,-12,16,0,18,0,18,0,18,35,-6,40,-6,28,-16,12,
        -15,13,-9,-20,0,-12,16,0,18,0,18,0,18,35,-10,40,-10,28,-20,12,-19,13,-13,-20,-2,-12,16,0,18,0,18,0,18,
        33,-6,38,-6,26,-16,12,-15,13,-11,-20,0,-12,16,0,18,0,18,0,18,33,-6,38,-6,26,-16,12,-15,8,-6,-20,0,-12,
        16,0,18,0,18,0,18,35,-15,40,-17,23,-17,13,-20,17,-15,-22,6,6,16,0,18,0,18,0,18,35,-15,40,-17,23,-17,13,
        -20,15,-11,-22,6,6,16,0,18,0,18,0,18,40,5,45,5,29,0,19,-5,21,3,-20,14,10,18,0,18,0,18,0,18,42,13,47,13,
        31,8,21,3,23,11,-16,16,-16,18,0,18,0,18,0,18,42,13,47,13,31,8,21,3,21,13,-16,16,-16,18,0,18,0,18,0,18,
        35,-15,40,-17,23,-17,13,-20,17,-15,-22,6,6,16,0,18,0,18,0,18,32,-25,36,-28,20,-24,9,-24,13,-19,-20,4,10,
        12,0,18,0,18,0,18,21,8,26,10,16,3,11,-2,10,4,-8,-14,-6,8,-32,-16,-28,-22,-25,-12,21,8,26,10,16,3,11,-2,
        10,4,-8,-14,-6,8,-34,-10,-32,-14,-28,-6,21,8,26,9,16,3,11,-2,10,4,-8,-14,-6,8,-36,-4,-34,-8,-29,-2,21,
        10,26,11,16,5,11,0,10,6,-6,-14,-6,10,-36,0,-34,-4,-28,-2,21,10,26,11,16,5,12,0,10,6,-2,-14,-6,10,-34,-4,
        -32,-8,-26,-8,21,10,26,11,16,5,12,0,10,6,0,-14,-6,8,-32,-12,-30,-16,-24,-15,21,10,26,11,16,5,12,0,10,6,
        -2,-12,-6,8,-30,-18,-28,-22,-22,-18,21,8,26,10,16,3,11,-2,10,4,-4,-14,-6,8,-30,-20,-26,-24,-22,-18,24,1,
        29,1,17,-3,11,-6,12,0,-10,-10,-2,10,-32,-6,-32,-10,-26,-3,24,0,29,1,17,-3,11,-6,12,0,-12,-10,-2,10,-34,
        2,-32,-2,-27,4,24,0,29,1,17,-3,11,-6,12,0,-10,-12,-2,10,-34,10,-32,4,-26,8,24,0,29,1,17,-3,11,-6,12,0,
        -8,-14,-2,10,-34,10,-32,6,-25,6,24,2,29,3,17,0,12,-4,12,2,-6,-12,-2,10,-34,8,-30,2,-26,2,24,2,29,3,17,0,
        12,-4,12,2,-4,-12,-4,10,-34,0,-32,-4,-27,-5,24,2,29,3,17,0,11,-4,12,2,-4,-12,-4,10,-34,-6,-32,-12,-26,
        -9,24,0,29,1,17,-3,11,-6,12,0,-6,-12,-2,8,-34,-10,-32,-14,-25,-9,21,-7,26,-8,14,-7,7,-8,10,-4,-14,-6,-2,
        10,-34,8,-32,2,-26,7,21,-7,26,-8,14,-7,7,-8,10,-4,-14,-6,0,10,-32,14,-30,10,-24,13,21,-7,26,-8,14,-7,7,
        -8,10,-4,-16,-6,0,10,-30,20,-28,18,-22,17,21,-7,26,-9,14,-7,8,-9,10,-4,-14,-10,-2,10,-28,20,-26,16,-22,
        15,21,-7,26,-9,14,-7,8,-9,10,-4,-12,-12,-2,10,-30,18,-30,12,-25,9,21,-7,26,-9,14,-7,8,-9,10,-4,-10,-12,
        -2,10,-34,10,-32,4,-28,3,21,-7,26,-9,14,-7,8,-9,10,-4,-10,-10,-2,10,-36,4,-34,0,-29,-1,21,-7,26,-8,14,
        -7,8,-8,10,-4,-12,-8,-2,10,-34,2,-34,-2,-28,1,14,-17,18,-21,8,-14,2,-12,6,-8,-16,-2,2,8,-22,28,-22,24,
        -17,22,21,-10,25,-13,13,-10,7,-10,10,-6,-14,-2,2,8,-22,28,-22,28,-18,20,24,-2,29,-2,17,-5,11,-8,12,-2,
        -12,-10,-2,8,-28,20,-28,20,-23,12,21,11,25,13,16,5,12,0,10,6,-8,-12,-6,8,-36,0,-34,-4,-28,-1,14,18,17,
        22,12,11,11,5,8,10,2,-14,-8,4,-28,-24,-24,-28,-21,-20,24,4,29,5,17,0,12,-4,12,2,-6,-12,-4,6,-36,-2,-34,
        0,-27,-1,24,4,29,5,17,2,11,-1,12,6,-8,-8,-4,8,-36,4,-34,-6,-27,-1,24,4,29,5,16,4,10,5,12,6,-10,4,-2,-10,
        -34,6,-36,-8,-27,-1,24,4,29,5,16,5,11,7,13,2,-8,12,-2,-6,-34,0,-36,-2,-27,-1,24,4,29,5,17,3,12,4,13,-3,
        -6,6,-2,-10,-34,-6,-36,4,-27,-1,24,4,29,5,17,1,12,-2,14,-2,-2,-3,-2,-4,-36,-8,-34,6,-27,-1,
    ]
    static func mark(_ m: Mark, _ frame: Int) -> SIMD2<Float> {
        let i = (min(max(frame, 0), Pose.count - 1) * marks + m.rawValue) * 2
        return SIMD2(Float(marksAt[i]), Float(marksAt[i + 1])) * 0.5
    }
    /// Head and shoulders out of the water, the water is this far below the body's center.
    static let water: Float = 9
    /// How far each frame goes above and below the body's center, art pixels.
    static let reach: [SIMD2<Float>] = [
        [-21, 11], [-17, 11], [-14, 11], [-12, 12], [-12, 12], [-13, 12], [-16, 12], [-20, 12], [-22, 12], [-22, 12], [-15, 8], [-11, 8],
        [-11, 8], [-12, 8], [-12, 7], [-12, 8], [-11, 8], [-14, 8], [-17, 7], [-17, 7], [-12, 7], [-10, 7], [-10, 7], [-10, 8],
        [-11, 8], [-12, 8], [-12, 8], [-11, 8], [-13, 8], [-13, 8], [-9, 8], [-9, 8], [-9, 8], [-10, 8], [-10, 9], [-11, 8],
        [-11, 8], [-11, 8], [-10, 8], [-11, 7], [-8, 8], [-7, 8], [-8, 9], [-9, 11], [-10, 11], [-10, 10], [-10, 8], [-10, 8],
        [-10, 8], [-9, 8], [-8, 8], [-8, 8], [-8, 12], [-7, 15], [-9, 15], [-10, 13], [-10, 9], [-10, 8], [-9, 8], [-8, 7],
        [-10, 11], [-10, 15], [-10, 18], [-10, 21], [-10, 21], [-9, 19], [-9, 16], [-10, 11], [-10, 8], [-10, 8], [-16, 7], [-11, 7],
        [-10, 8], [-11, 8], [-12, 8], [-12, 8], [-11, 8], [-16, 8], [-19, 7], [-18, 7], [-9, 8], [-8, 8], [-8, 8], [-10, 10],
        [-11, 10], [-11, 8], [-12, 8], [-11, 8], [-12, 8], [-13, 7], [-8, 8], [-8, 10], [-8, 14], [-8, 16], [-9, 17], [-10, 13],
        [-10, 9], [-10, 8], [-9, 8], [-8, 7], [-30, 19], [-28, 16], [-23, 15], [-18, 12], [-12, 7], [-11, 6], [-8, 7], [-10, 14],
        [-13, 20], [-18, 25], [-19, 27], [-10, 9], [-10, 8], [-11, 6], [-10, 7], [-10, 7], [-10, 7], [-10, 5], [-11, 7], [-9, 8],
        [-9, 6], [-11, 5], [-10, 6], [-6, 9], [-7, 10], [-8, 8], [-6, 7], [-5, 8], [-7, 7], [-13, 17], [-13, 25], [-11, 23],
        [-8, 21], [-8, 16], [-10, 9], [-11, 11], [-18, 14], [-26, 16], [-28, 8], [-24, 9], [-16, 8], [-19, 7], [-17, 16], [-14, 25],
        [-8, 28], [-9, 24], [-8, 16], [-7, 19], [-14, 17], [-23, 14], [-19, 17], [-19, 17], [-19, 21], [-19, 20], [-13, 25], [-7, 18],
        [-8, 9], [-9, 7], [-6, 9], [-7, 7], [-9, 7], [-10, 7], [-9, 7], [-8, 8], [-10, 6], [-19, 26], [-18, 28], [-14, 28],
        [-11, 27], [-9, 26], [-7, 24], [-7, 20], [-10, 10], [-13, 14], [-25, 16], [-30, 19], [-5, 11], [-12, 11], [-17, 11], [-16, 11],
        [-12, 11], [-8, 11], [-6, 11], [-5, 11], [-6, 11], [-8, 11], [-8, 11], [-9, 11], [-9, 11], [-9, 11], [-9, 11], [-8, 11],
        [-5, 11], [-9, 11], [-11, 11], [-10, 11], [-10, 11], [-11, 11], [-11, 11], [-3, 11], [1, 11], [1, 11], [-12, 11], [-16, 11],
        [-11, 4], [-7, 4], [-7, 4], [-7, 5], [-7, 5], [-8, 5], [-11, 5], [-12, 4], [-5, 5], [-5, 5], [-6, 5], [-7, 5],
        [-6, 5], [-6, 5], [-6, 5], [-7, 4], [-4, 5], [-4, 7], [-4, 10], [-5, 10], [-6, 9], [-6, 5], [-5, 5], [-4, 5],
        [-8, 14], [-5, 14], [-5, 10], [-6, 5], [-14, 8], [-6, 3], [-4, 5], [-5, 3], [-3, 6], [-5, 3], [-4, 5],
    ]
    // END DOLPHIN

    /// One act: its frames, its path, the pitch it starts and ends on, degrees, and where in the
    /// stroke it swims on from.
    struct Move {
        let cues: [Cue]
        let path: [Key]
        var from: Float = 0
        var to: Float = 0
        var beat: Float = 0
        /// How far up the camera goes to find the surface, and from when to when.
        var rise: Float = 0
        var up: SIMD2<Float> = .zero
        var back: SIMD2<Float> = .zero
        let ticks: Float
        init(_ cues: [Cue], _ path: [Key], from: Float = 0, to: Float = 0, beat: Float = 0, rise: Float = 0, up: SIMD2<Float> = .zero, back: SIMD2<Float> = .zero) {
            self.cues = cues; self.path = path; self.from = from; self.to = to; self.beat = beat
            self.rise = rise; self.up = up; self.back = back
            ticks = Float(cues.reduce(0) { $0 + $1.ticks })
        }
    }

    /// Two turns about its own length, the first slow, the second a whirl: the wake winds up behind.
    static let corkscrew = Move(
        [(Pose.spin, 3), (Pose.spin + 1, 4), (Pose.spin + 2, 4), (Pose.spin + 3, 3), (Pose.spin + 4, 3), (Pose.spin + 5, 3), (Pose.spin + 6, 3), (Pose.spin + 7, 3),
         (Pose.spin + 8, 2), (Pose.spin + 9, 2), (Pose.spin + 10, 2), (Pose.spin + 11, 2), (Pose.spin, 2), (Pose.spin + 1, 2), (Pose.spin + 2, 2), (Pose.spin + 3, 2),
         (Pose.spin + 4, 2), (Pose.spin + 5, 2), (Pose.spin + 6, 3), (Pose.spin + 7, 3), (Pose.spin + 8, 3), (Pose.spin + 9, 3), (Pose.spin + 10, 3), (Pose.spin + 11, 4)],
        [(0, 0, 0, 1), (8, -5, 2, 0.9), (20, 5, -4, 1.4), (34, 13, 3, 1.75), (48, 12, -3, 1.6), (63, 3, 0, 1.1), (70, 0, 0, 1)],
        beat: 2)
    /// Digs down, throws itself out of the water, hangs over it, and goes back in nose first.
    static let leap = Move(
        [(Pose.swimDown15 + 8, 3), (Pose.swimDown30 + 9, 4), (Pose.loop, 3), (Pose.loop + 1, 3), (Pose.leap, 4), (Pose.leap + 1, 4), (Pose.leap + 2, 5), (Pose.leap + 3, 7),
         (Pose.leap + 4, 11), (Pose.leap + 5, 6), (Pose.leap + 6, 5), (Pose.leap + 7, 4), (Pose.leap + 8, 6), (Pose.swimDown30 + 8, 4), (Pose.swimDown15 + 9, 3)],
        [(0, 0, 0, 1), (6, -6, 6, 0.9), (12, -6, 5, 1.1), (18, -3, -1, 1.3), (30, 3, -9, 1.2), (40, 7, -10, 1.1), (52, 11, -5, 1.2), (63, 10, 5, 1.3), (72, 0, 3, 1)],
        from: -15, to: -15, beat: 0, rise: 38, up: SIMD2(4, 24), back: SIMD2(46, 74))
    /// Carves round toward us, down and up again, its flukes throwing the water off in a curtain.
    static let turn = Move(
        [(Pose.turn, 4), (Pose.turn + 1, 5), (Pose.turn + 2, 5), (Pose.turn + 3, 7), (Pose.turn + 4, 6), (Pose.turn + 5, 5), (Pose.turn + 6, 4), (Pose.turn + 7, 4)],
        [(0, 0, 0, 1), (7, 6, -9, 1.2), (17, 9, 6, 1.0), (24, 3, 9, 0.8), (32, -6, -3, 1.0), (40, 3, -8, 1.7), (48, 5, -2, 1.5)],
        beat: 7)
    /// Up on its tail, half out of the water, walking on its flukes; then it lets itself fall.
    static let stand = Move(
        [(Pose.loop + 1, 4), (Pose.glide + 8, 4), (Pose.stand + 1, 4), (Pose.stand + 2, 4), (Pose.stand + 3, 4), (Pose.stand, 4), (Pose.stand + 1, 4), (Pose.stand + 2, 4), (Pose.stand + 3, 4),
         (Pose.stand, 4), (Pose.stand + 1, 4), (Pose.stand + 2, 5), (Pose.fall, 6), (Pose.fall + 1, 6), (Pose.fall + 2, 6), (Pose.swim + 7, 3)],
        [(0, -2, 6, 1), (8, 0, 2, 0.8), (14, 1, -1, 0.5), (50, 7, -1, 0.35), (60, 9, 0, 0.7), (70, 4, 5, 1.2), (78, 0, 2, 1)],
        from: 15, beat: 7, rise: 40, up: SIMD2(0, 16), back: SIMD2(52, 80))
    /// Once round, close, after its own echo.
    static let loop = Move(
        [(Pose.loop, 3), (Pose.loop + 1, 3), (Pose.loop + 2, 3), (Pose.loop + 3, 3), (Pose.loop + 4, 3), (Pose.loop + 5, 3), (Pose.loop + 6, 4), (Pose.loop + 7, 4), (Pose.loop + 8, 3),
         (Pose.loop + 9, 3), (Pose.loop + 10, 3), (Pose.loop + 11, 3), (Pose.loop, 3), (Pose.swimUp15, 3)],
        [(0, 0, 6, 1), (6, 8, 6, 1), (12, 10, 0, 0.8), (20, 3, -6, 0.5), (28, -7, -4, 0.5), (36, -8, 3, 0.8), (44, 0, 6, 1.3), (54, 5, 0, 1.4), (64, 0, 0, 1)],
        to: 15, beat: 0)
    /// Small things it does of its own accord.
    static let glance = Move([(Pose.glance, 11), (Pose.glance + 1, 8), (Pose.glance, 9), (Pose.glance + 2, 7)],
                             [(0, 0, 0, 1), (12, 3, 1, 0.9), (36, 0, 0, 1)], beat: 2)
    static let chirp = Move([(Pose.chirp, 3), (Pose.chirp + 1, 4), (Pose.chirp + 2, 4), (Pose.chirp + 1, 3), (Pose.chirp + 2, 5), (Pose.chirp, 3)],
                            [(0, 0, 0, 1), (22, 2, 0, 1)], beat: 2)
    static let flip = Move([(Pose.spin, 2), (Pose.spin + 1, 2), (Pose.spin + 2, 2), (Pose.spin + 3, 2), (Pose.spin + 4, 2), (Pose.spin + 5, 2), (Pose.spin + 6, 2), (Pose.spin + 7, 2),
                            (Pose.spin + 8, 2), (Pose.spin + 9, 2), (Pose.spin + 10, 2), (Pose.spin + 11, 3)],
                           [(0, 0, 0, 1), (12, 6, -2, 1.4), (25, 0, 0, 1)], beat: 2)

    /// The ending, sixtieths of a second from the answer.
    static let endCues: [Cue] = [
        (Pose.chirp, 3), (Pose.chirp + 1, 5), (Pose.chirp + 2, 4),
        (Pose.leap + 6, 3), (Pose.leap + 7, 3), (Pose.leap + 8, 3), (Pose.swimDown30 + 9, 3), (Pose.loop, 4), (Pose.loop + 1, 4), (Pose.loop + 2, 3),
        (Pose.hero, 4), (Pose.hero + 1, 4), (Pose.hero + 2, 4), (Pose.hero + 3, 5), (Pose.hero + 4, 6), (Pose.hero + 5, 7),
        (Pose.hero + 6, 6), (Pose.hero + 7, 5), (Pose.hero + 8, 17), (Pose.hero + 9, 4), (Pose.hero + 10, 4), (-1, 6),
        (Pose.up, 3), (Pose.up + 1, 3), (Pose.up + 2, 4), (Pose.up + 3, 3), (Pose.up + 4, 3), (Pose.up + 5, 3), (Pose.give, 3), (Pose.give + 1, 6), (Pose.give + 2, 4),
        (Pose.half, 3), (Pose.us, 3), (Pose.nod, 2), (Pose.nod + 2, 6), (Pose.nod, 3), (Pose.us, 26),
    ]
    /// Where its center is in the frame, by tick (tick, column, row). The first is where it was.
    static let endPath: [SIMD3<Float>] = [
        SIMD3(12, 85, 47), SIMD3(19, 84, 51), SIMD3(24, 78, 55), SIMD3(28, 70, 57), SIMD3(32, 61, 59), SIMD3(36, 52, 62), SIMD3(42, 54, 55), SIMD3(48, 58, 48), SIMD3(56, 65, 41),
        SIMD3(66, 78, 38), SIMD3(72, 86, 40), SIMD3(78, 94, 43), SIMD3(94, 99, 46), SIMD3(98, 102, 59), SIMD3(102, 104, 69), SIMD3(107, 62, 54), SIMD3(112, 62, 54),
    ]
    /// How fast the water goes by, art pixels a second, by tick (tick, speed); before the first it
    /// comes from its own pace.
    static let endPace: [SIMD2<Float>] = [SIMD2(10, 86), SIMD2(24, 150), SIMD2(34, 120), SIMD2(42, 0), SIMD2(90, 0), SIMD2(97, 170), SIMD2(106, 230), SIMD2(114, 0)]
    static let takeAt: Float = 25, breachAt: Float = 38, bowAt: Float = 36, bowEnd: Float = 95, underAt: Float = 101, giveAt: Float = 133, stillAt: Float = 156
    /// Where the pearl comes to rest, the row the water is on then, and the row it is on for the leap.
    static let pearlColumn: Float = 93, waterRow: Float = 60, leapRow: Float = 63
    /// The bow it draws is one clean curve: its top's column and row, how far its foot is to the left
    /// and how far down. How much of it is drawn, by tick (tick, column): it keeps behind the flukes.
    static let bowTop = SIMD2<Float>(83, 34), bowReach = SIMD2<Float>(43, 32)
    static let bowDrawn: [SIMD2<Float>] = [SIMD2(36, 40), SIMD2(44, 41.5), SIMD2(50, 45), SIMD2(56, 51), SIMD2(64, 58), SIMD2(72, 62), SIMD2(78, 68), SIMD2(94, 73), SIMD2(98, 84)]

    /// What it does with the pearl afloat, for as long as it is left there.
    static let afloat: [Cue] = [
        (Pose.us, 74), (Pose.usBlink, 6), (Pose.us, 40),
        (Pose.half, 5), (Pose.give + 3, 40), (Pose.give + 4, 6), (Pose.give + 3, 30), (Pose.give, 14), (Pose.give + 3, 10), (Pose.half, 5), (Pose.tilt, 45), (Pose.tiltBlink, 6), (Pose.tilt, 20), (Pose.us, 60),
        (Pose.laugh, 5), (Pose.laugh + 1, 6), (Pose.laugh, 5), (Pose.laugh + 1, 6), (Pose.laugh, 5), (Pose.us, 90), (Pose.usBlink, 6), (Pose.us, 50),
        (Pose.half, 5), (Pose.puff, 8), (Pose.puff + 1, 14), (Pose.puff, 10), (Pose.half, 5), (Pose.us, 90),
        (Pose.half, 4), (Pose.up + 5, 5), (Pose.peek, 6), (Pose.peek + 1, 50), (Pose.peekBlink, 6), (Pose.peek + 1, 24), (Pose.peek, 5), (Pose.up + 5, 5), (Pose.half, 4), (Pose.us, 80),
    ]
    static let afloatTicks = afloat.reduce(0) { $0 + $1.ticks }

    // MARK: State

    enum Act { case swim, coast, glance, chirp, flip, corkscrew, leap, turn, stand, loop }

    private let columns: Int, rows: Int
    private let world: PixelDolphinWorld
    private let cells: UnsafeMutablePointer<Float>
    private var storage: [Float]
    private var dirty = true

    private var clock: Float = 0
    private var warm: Float = 0
    private var act = Act.swim
    /// Sixtieths since the act began, and how long a coast lasts.
    private var tick: Float = 0, coastFor: Float = 0
    private var waiting = 0, steps: Float = 0, bigCount = 0
    /// The big act it is levelling out for, and for how long.
    private var next: Act?
    private var readying: Float = 0
    private var haste: Float = 1
    private var smallAt: Float = 1.15, smallCount = 0
    /// Strokes left before it coasts.
    private var strokes: Float = 5, coasts = 0

    /// Where in the wave it is, 0 to 1, how high the wave is, and how much of it counts just now.
    private var wave: Float = 0.62, height: Float = 5, waves = 0, calm: Float = 0
    /// Where in the stroke the flukes are, 0 to 10.
    private var beat: Float = 0
    private var notch = 0, notchAt: Float = -1
    /// The pitch drawn, degrees, up above 0.
    private var tilt: Float = 0
    private var pos = SIMD2<Float>(-34, 52), shown = SIMD2<Float>(-34, 52), speed = SIMD2<Float>(0, 0)
    private var frame = Pose.fast
    private var pace: Float = 60, surge: Float = 0
    private var camera = SIMD2<Double>(0, 0)
    private var roll: Float = 0, wind: Float = 0, curtain: Float = 0
    private var swimmer = PixelDolphinWorld.Swimmer()
    private var pulse: Float = 0, shine: Float = 0
    private var splashed = 0

    // The ending.
    private var ending: Float = -1
    private var leaving: [Cue] = [], leavingTicks = 0, leavingWhole = false
    private var leftFrom = SIMD2<Float>.zero, leftSpeed = SIMD2<Float>.zero, leftCamera = SIMD2<Double>.zero, leftPace: Float = 80
    private var lastFrame = -1
    private var bobbing: Float = 0, nudge: Float = 0

    // The company.
    private struct Friend {
        var here: Float = 0, at = SIMD2<Float>(-40, 50), shown = SIMD2<Float>(-40, 50), frame = -1, beat: Float = 0
        /// 0 swimming, 1 a leap, 2 a roll; sixtieths since it began (below 0 while it waits its turn).
        var act = 0, tick: Float = 0
        var lane: Float = -1, tilt: Float = 0
    }
    private var friends = (Friend(), Friend())

    // The message bar (TalkSimulation): your voice is the glowing wake off its flukes.
    var talk: TalkCues?
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Art pixels a second, always the same, so a word is as long whenever you say it.
    private static let talkingSpeed: Float = 84
    /// Since it was told to leave.
    private var going: Float = 0
    /// Where it holds in the message bar.
    private var home: Float { (Float(columns) * Self.talkingAt).rounded() }

    convenience init(size: SIMD2<Float>) { self.init(size: size, columns: 300, floats: 16384) }

    /// In the message bar, swimming in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: size, columns: 640, floats: 65536)
        talk = TalkCues()
        world.voice = TalkTrail()
        pace = Self.talkingSpeed
    }

    private init(size: SIMD2<Float>, columns most: Int, floats: Int) {
        columns = min(max(Int((size.x / Self.art).rounded(.up)), 8), most)
        // The island's field is at most 16384 floats, so a bigger frame than its own gives up rows.
        rows = min(max(Int((size.y / Self.art).rounded(.up)), 8), (floats - Self.header) / columns)
        world = PixelDolphinWorld(columns: columns, rows: rows)
        cells = .allocate(capacity: columns * rows)
        cells.initialize(repeating: 0, count: columns * rows)
        storage = [Float](repeating: 0, count: Self.header + columns * rows)
        leaving.reserveCapacity(16)
        friends.0.lane = -1; friends.1.lane = 1
        friends.1.beat = 4
        friends.1.at = SIMD2(-40, 60)
    }

    deinit { cells.deallocate() }

    /// Everything here is laid out for the island's 153 by 69; a bigger frame keeps it at its foot
    /// and in its middle.
    private var shift: SIMD2<Float> { SIMD2(Float((columns - 153) / 2), Float(rows - 69)) }

    // MARK: Helpers

    @inline(__always) private func clamp(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max(v, a), b) }
    @inline(__always) private static func smooth(_ a: Float, _ b: Float, _ t: Float) -> Float {
        let x = min(max((t - a) / (b - a), 0), 1)
        return x * x * (3 - 2 * x)
    }
    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }
    /// The frame a run of cues shows `t` sixtieths in; its last one after the end.
    private static func cue(_ cues: [Cue], at t: Float) -> Int {
        var left = Int(t + 0.01)
        for c in cues {
            if left < c.ticks { return c.frame }
            left -= c.ticks
        }
        return cues[cues.count - 1].frame
    }
    /// The path at `t` sixtieths, through every key without stopping at any.
    private static func along(_ p: [Key], at t: Float) -> SIMD3<Float> {
        func v(_ i: Int) -> SIMD3<Float> { SIMD3(p[i].ahead, p[i].down, p[i].pace) }
        guard t > p[0].tick else { return v(0) }
        for i in 1..<p.count where t < p[i].tick {
            let h = p[i].tick - p[i - 1].tick, u = (t - p[i - 1].tick) / h
            let a = v(i - 1), b = v(i)
            let m0 = i > 1 ? (b - v(i - 2)) / (p[i].tick - p[i - 2].tick) * h : (b - a) * 0.5
            let m1 = i + 1 < p.count ? (v(i + 1) - a) / (p[i + 1].tick - p[i - 1].tick) * h : SIMD3<Float>.zero
            let u2 = u * u, u3 = u2 * u
            return a * (2 * u3 - 3 * u2 + 1) + m0 * (u3 - 2 * u2 + u) + b * (3 * u2 - 2 * u3) + m1 * (u3 - u2)
        }
        return v(p.count - 1)
    }

    private func move(of a: Act) -> Move? {
        switch a {
        case .swim, .coast: nil
        case .glance: Self.glance
        case .chirp: Self.chirp
        case .flip: Self.flip
        case .corkscrew: Self.corkscrew
        case .leap: Self.leap
        case .turn: Self.turn
        case .stand: Self.stand
        case .loop: Self.loop
        }
    }
    private var big: Bool { act == .corkscrew || act == .leap || act == .turn || act == .stand || act == .loop }

    /// The pitches of a stroke's drawings, in their order.
    private static let pitches: [Float] = [-30, -15, -7, 0, 7, 15, 30]
    private static let leapPitches: [Float] = [45, 60, 45, 28, 10, -8, -25, -45, -62]
    private static let heroPitches: [Float] = [74, 64, 54, 42, 28, 10, -6, -22, -42, -60, -75]

    /// Shows a frame, never sooner than two pictures of the screen's sixty after the last, so none
    /// goes by too quick to see.
    private func show(_ next: Int) {
        guard next != frame, clock - frameAt > 0.029 else { return }
        frame = next
        frameAt = clock
    }
    private var frameAt: Float = -1

    /// How a frame's body points, degrees, up above 0.
    private static func pitch(_ f: Int) -> Float {
        switch f {
        case 0..<70: return pitches[f / 10]
        case 70..<100: return Float((f - 70) / 10 - 1) * 15
        case 100..<111: return Float(f - 105) * 15
        case Pose.leap..<Pose.loop: return leapPitches[f - Pose.leap]
        case Pose.loop..<Pose.stand: return Float(f - Pose.loop) * 30
        case Pose.stand..<Pose.fall: return 65
        case Pose.fall..<Pose.turn: return Float(Pose.turn - 1 - f) * 28
        case Pose.hero..<Pose.up: return heroPitches[f - Pose.hero]
        default: return 0
        }
    }

    // MARK: Stepping

    func step(dt: Float, life: IslandLife) {
        clock += dt
        pulse = max(pulse - dt, 0)
        warm = 1 - exp(-clock / 7)
        if life.steps > steps {
            if life.landed < 0 { waiting = min(waiting + Int(life.steps - steps), 3) }
            steps = life.steps
        }
        roll = 0; wind = 0; curtain = 0
        if life.landed >= 0 {
            if ending < 0 { answer() }
            end(dt: dt, tick: life.landed * 60)
        } else {
            search(dt: dt)
        }
        keepCompany(dt: dt)
        tellWater(dt: dt)
        dirty = true
    }

    // MARK: The search

    private static let order: [Act] = [.corkscrew, .leap, .turn, .stand, .loop]

    private func begin(_ a: Act) {
        act = a
        tick = 0
        splashed = 0
        haste = 1
        if a == .corkscrew || a == .leap || a == .turn || a == .stand || a == .loop {
            bigCount += 1
            haste = waiting > 0 ? 1.35 : 1 + 0.12 * min(warm, 1)
            smallAt = clock + 1.6
            if a == .loop { world.click() }
        }
    }

    /// The first five in a set order; after that each round of five goes in one of its own, never
    /// the same one twice running.
    private func nextBig() -> Act {
        let n = bigCount
        guard n >= 5 else { return Self.order[n] }
        let round = n / 5, by = [1, 2, 3, 4][Self.hash(round, 7) % 4], first = Self.hash(round, 5) % 5
        let pick = Self.order[(first + n % 5 * by) % 5]
        guard n % 5 == 0 else { return pick }
        let before = round - 1
        let last = before == 0 ? Self.order[4] : Self.order[(Self.hash(before, 5) % 5 + 4 * [1, 2, 3, 4][Self.hash(before, 7) % 4]) % 5]
        return pick == last ? Self.order[(first + 1) % 5] : pick
    }

    private func search(dt: Float) {
        tick += dt * 60 * (move(of: act) == nil ? 1 : haste)
        choose(dt: dt)

        // How fast it goes: up with the time spent, near its top by twenty seconds.
        var cruise = 74 + 52 * warm
        let opening = 1 - Self.smooth(0.5, 1.3, clock)
        cruise *= 1 + 0.9 * opening

        // The wave it swims along.
        let rate = 0.50 + 0.26 * warm
        let w0 = wave
        wave += dt * rate
        if wave >= 1 { wave -= 1; waves += 1 }
        if w0 < 0.25 && wave >= 0.25 { height = 4.6 + Float(Self.hash(waves, 3) % 100) * 0.032 }
        if w0 < 0.75 && wave >= 0.75 { height = 4.6 + Float(Self.hash(waves, 4) % 100) * 0.032 }
        let level: Float = move(of: act) != nil || next != nil ? 0 : 1
        calm += (level - calm) * (1 - exp(-dt * (level > 0 ? 5 : 14)))
        let a = 2 * Float.pi * wave
        let swing = height * calm
        var target = SIMD2<Float>(82 + 5 * sin(clock * 0.83) + 3 * sin(clock * 1.9 + 1), 50 + swing * sin(a))
        let climb = -swing * rate * 2 * .pi * cos(a)

        var firm: Float = 16
        if let m = move(of: act) {
            let k = Self.along(m.path, at: tick)
            target.x += k.x; target.y += k.y
            let quicker = k.z - 1
            cruise *= 1 + quicker
            show(Self.cue(m.cues, at: tick))
            tilt = Self.pitch(frame)
            firm = 26
            perform(m)
        } else {
            swim(dt: dt, climb: climb)
        }
        // Each stroke throws it forward a little, and it falls back between.
        let push: Float = act == .swim ? 1.8 * sin(beat / 10 * 2 * .pi + 0.6) : act == .coast ? -1.5 : 0
        surge += (push - surge) * (1 - exp(-dt * 12))
        target.x += surge
        // The opening: in from the left at full speed.
        if clock < 1.4 {
            let u = 1 - pow(1 - min(clock / 1.15, 1), 2.6)
            target.x = -16 + (target.x + 16) * u
            firm = 40
        }
        target += shift
        target.y = fit(target.y, frame)
        let was = pos
        pos.x += (target.x - pos.x) * (1 - exp(-dt * (firm > 30 ? firm : firm * 0.6)))
        pos.y += (target.y - pos.y) * (1 - exp(-dt * firm))
        if let talk {
            crossBar(dt, across: 4 * sin(clock * 0.83) * min(max(clock - 0.85, 0), 1) + surge, leaving: talk.leaving)
            cruise = Self.talkingSpeed
        }
        speed = (pos - was) / max(dt, 0.0001)
        place()

        pace += (cruise - pace) * (1 - exp(-dt * 9))
        camera.x += Double(pace * dt)
        var rise: Float = 0
        if let m = move(of: act), m.rise > 0 {
            rise = m.rise * (Self.smooth(m.up.x, m.up.y, tick) - Self.smooth(m.back.x, m.back.y, tick))
        }
        camera.y += (Double(-rise - shift.y) - camera.y) * Double(1 - exp(-dt * 20))
    }

    /// In the message bar: in from the left as the bar opens, a place to hold, and off to the right
    /// when the talking is over.
    private func crossBar(_ dt: Float, across: Float, leaving: Bool) {
        if leaving {
            going += dt
            pos.x = shown.x + drift + (90 + 1500 * going) * dt
        } else {
            let u = min(clock / 0.85, 1), to = home + across
            pos.x = u < 1 ? -34 + (home + 34) * (1 - pow(1 - u, 3)) : shown.x + drift + (to - shown.x - drift) * (1 - exp(-dt * 5))
        }
        drift = pos.x - (abs(pos.x - shown.x) > 0.62 ? pos.x.rounded() : shown.x)
    }
    /// How far it is from the whole art pixel it's drawn on.
    private var drift: Float = 0

    /// Ends an act that has run its length and picks the next.
    private func choose(dt: Float) {
        if let m = move(of: act), tick >= m.ticks {
            notch = Self.pitches.firstIndex(of: m.to) ?? 3
            notchAt = clock
            beat = m.beat
            wave = act == .leap ? 0.12 : act == .loop ? 0.42 : act == .stand ? 0.2 : 0.55
            act = .swim
            strokes = 3 + Float(Self.hash(bigCount + smallCount, 8) % 3)
        }
        if big { return }
        if waiting > 0 && next == nil && clock > 0.75 {
            waiting -= 1
            next = nextBig()
            readying = 0
        }
        if let n = next, let m = move(of: n) {
            readying += dt * 60
            // A small act gives way; a stroke levels out first.
            if act != .swim && act != .coast { if readying > 6 { act = .swim; beat = 2 } }
            if readying > 3 && abs(tilt - m.from) < 9 && act == .swim || readying > 13 {
                next = nil
                begin(n)
            }
            return
        }
        if act == .swim && clock > smallAt && abs(tilt) < 9 && calm > 0.8 {
            smallCount += 1
            // The first look comes early, before the first step can.
            let pick = smallCount == 1 ? 0 : Self.hash(smallCount, 12) % 4
            smallAt = clock + 1.9 + Float(Self.hash(smallCount, 13) % 100) * 0.014
            begin(pick == 0 ? .glance : pick == 1 ? .chirp : pick == 2 && warm > 0.3 ? .flip : .chirp)
            smallAt = max(smallAt, clock + 1.9)
            if act == .chirp { world.click() }
        }
    }

    /// The main gait: a stroke of the flukes at the pitch of its way, and now and then a coast.
    private func swim(dt: Float, climb: Float) {
        let from = next.flatMap { move(of: $0)?.from } ?? 0
        let way = next != nil ? from : atan2(climb, 44) * 57.3 * 1.15
        if act == .coast {
            // Held still from nose to tail, the pitch still following the way.
            let k = Int((clamp(way, -45, 45) / 15).rounded())
            if clock - notchAt > 0.049 && Float(k * 15) != tilt {
                tilt += Float(k * 15) > tilt ? 15 : -15
                tilt = (tilt / 15).rounded() * 15
                notchAt = clock
            }
            show(Pose.glide + 5 + Int(tilt / 15))
            if tick >= coastFor || next != nil && tick > 3 {
                act = .swim
                beat = 3
                notch = Self.nearest(tilt)
                strokes = 3 + Float(Self.hash(coasts, 9) % 3)
            }
            return
        }
        // A stroke in half a second at first, quicker as it goes on, harder on the way up.
        let rate = (2.05 + 0.95 * warm + (clock < 1 ? 1.1 : 0)) * (1 + clamp(climb * 0.006, -0.12, 0.18))
        let before = beat
        beat += dt * 10 * min(rate, 3)
        if beat >= 10 { beat -= 10 }
        strokes -= dt * rate
        // The pitch changes only as the stroke's pose does, so no pose is ever cut short.
        let want = Self.nearest(way)
        if want != notch && Int(beat) != Int(before) && clock - notchAt > (next != nil ? 0.03 : 0.049) {
            let half = abs(Self.pitches[notch + (want > notch ? 1 : -1)] - Self.pitches[notch]) * 0.5
            if abs(way - Self.pitches[notch]) > half + (next != nil ? 0 : 1.5) {
                notch += want > notch ? 1 : -1
                notchAt = clock
            }
        }
        let hard = clock < 1.1 || pace > 104
        tilt = Self.pitches[notch]
        if hard && (notch == 1 || notch == 5 || notch == 3) {
            show((notch == 1 ? Pose.fastDown15 : notch == 3 ? Pose.fast : Pose.fastUp15) + Int(beat))
        } else {
            show(notch * 10 + Int(beat))
        }
        // With its flukes level on the way through, over the top or into a dive, it may coast.
        if strokes <= 0 && before < 2.5 && beat >= 2.5 && next == nil && clock > 2.6 && wave > 0.62 {
            coasts += 1
            act = .coast
            tick = 0
            coastFor = (26 + Float(Self.hash(coasts, 6) % 12)) * (1 - 0.35 * min(warm, 1))
            tilt = (tilt / 15).rounded() * 15
        }
    }
    private static func nearest(_ a: Float) -> Int {
        var best = 0
        for i in 1..<7 where abs(a - pitches[i]) < abs(a - pitches[best]) { best = i }
        return best
    }

    /// What an act does to the water.
    private func perform(_ m: Move) {
        let surface = PixelDolphinWorld.surface(Float(camera.y))
        switch act {
        case .corkscrew, .flip:
            roll = Float(frame - Pose.spin) * .pi / 6 + .pi / 2
            wind = Self.smooth(0, 10, tick) - Self.smooth(m.ticks - 12, m.ticks, tick)
        case .turn:
            curtain = Self.smooth(9, 14, tick) - Self.smooth(30, 38, tick)
        case .leap:
            if splashed == 0 && tick > 21 { splashed = 1; world.splash(at: SIMD2(shown.x + 6, surface), toward: SIMD2(26, -64), count: 15, spread: 24) }
            if splashed == 1 && tick > 29 { splashed = 2; world.splash(at: SIMD2(shown.x - 14, surface), toward: SIMD2(20, -40), count: 8, spread: 16) }
            if splashed == 2 && tick > 54 { splashed = 3; world.splash(at: SIMD2(shown.x + 14, surface), toward: SIMD2(14, -44), count: 9, spread: 26) }
        case .stand:
            if splashed == 0 && tick > 9 { splashed = 1; world.splash(at: SIMD2(shown.x + 4, surface), toward: SIMD2(4, -44), count: 12, spread: 26) }
            if tick > 14 && tick < 50 && Int(tick / 5) > splashed {
                splashed = Int(tick / 5)
                let t = Self.mark(.tail, frame)
                world.splash(at: SIMD2(shown.x + t.x, surface), toward: SIMD2(-10, -30), count: 3, spread: 22)
            }
            if tick > 62 && splashed < 100 { splashed = 100; world.splash(at: SIMD2(shown.x + 2, surface), toward: SIMD2(6, -58), count: 18, spread: 44) }
        case .loop:
            if splashed == 0 && tick > 12 { splashed = 1; world.reply(from: SIMD2(146, 46) + shift, to: beak, warm: false) }
        default: break
        }
    }

    private var beak: SIMD2<Float> { shown + Self.mark(.beak, frame) }

    /// The nearest row to `y` the body can be on with frame `f` clear of the frame's foot, and no
    /// more than a tail's tip up in the island's black.
    private func fit(_ y: Float, _ f: Int) -> Float {
        guard f >= 0 else { return y }
        let r = Self.reach[f], low = Float(rows) - 41 - r.x, high = Float(rows) - 2 - r.y
        return low > high ? (low + high) / 2 : min(max(y, low), high)
    }

    /// The dolphin on whole art pixels. It moves a pixel only once it is most of one away, so a slow
    /// drift never flickers between two.
    private func place() {
        if abs(pos.x - shown.x) > 0.62 { shown.x = pos.x.rounded() }
        if abs(pos.y - shown.y) > 0.62 { shown.y = pos.y.rounded() }
    }

    // MARK: The ending

    /// The answer has come: works out how to leave what it was doing.
    private func answer() {
        ending = 0
        next = nil
        nudge = 0
        leftFrom = pos; leftSpeed = SIMD2(clamp(speed.x, -90, 90), clamp(speed.y, -90, 90)); leftCamera = camera; leftPace = pace
        leaving.removeAll(keepingCapacity: true)
        leavingWhole = false
        func down(from a: Float) {
            // Drawn stiff, a notch every other frame, until it is level.
            var k = Int((a / 15).rounded())
            while abs(k) > 0 { leaving.append((Pose.glide + 5 + min(k, 5), 2)); k += k > 0 ? -1 : 1 }
        }
        switch frame {
        case Pose.spin..<Pose.leap:
            // On round, or back, whichever is the shorter.
            var k = frame - Pose.spin
            while k != 0 && k != 12 { leaving.append((Pose.spin + k, 2)); k += k < 6 ? -1 : 1 }
        case Pose.leap..<(Pose.leap + 6):
            var k = frame - Pose.leap
            while k < 6 { leaving.append((Pose.leap + k, 2)); k += 1 }
        case Pose.loop..<(Pose.loop + 4):
            down(from: min(Self.pitch(frame), 60))
        case (Pose.loop + 4)..<Pose.stand:
            // The rest of the loop is the way down.
            leavingWhole = true
            let left = Pose.loop + 12 - frame, total = 24
            for k in 0..<left { leaving.append((frame + k, total * (k + 1) / left - total * k / left)) }
        case Pose.stand..<Pose.fall: down(from: 60)
        case Pose.fall..<Pose.turn:
            for k in frame..<Pose.turn { leaving.append((k, 3)) }
        case Pose.turn..<Pose.hero:
            var k = frame
            if k <= Pose.turn + 2 { while k > Pose.turn { leaving.append((k, 2)); k -= 1 } } else { while k < Pose.hero { leaving.append((k, 2)); k += 1 } }
        default: down(from: Self.pitch(frame))
        }
        leavingTicks = leaving.reduce(0) { $0 + $1.ticks }
        // How far the water will have gone by when it gets there, so the pearl lies in its way.
        var far: Float = 0
        for i in 0..<Int(Self.takeAt * 2) { far += endSpeed(Float(i) * 0.5) / 120 }
        let there = path(Self.takeAt) + Self.mark(.gift, Pose.loop)
        world.hide(at: SIMD2(there.x + far, there.y + endDepth(Self.takeAt) - Float(camera.y)))
    }

    private func endSpeed(_ t: Float) -> Float {
        var last = SIMD2<Float>(0, leftPace)
        for k in Self.endPace {
            if t < k.x { return last.y + (k.y - last.y) * Self.smooth(last.x, k.x, t) }
            last = k
        }
        return last.y
    }
    /// How far down the camera is: after the pearl, then up through the surface.
    private func endDepth(_ t: Float) -> Float {
        let from = Float(leftCamera.y), deep = 5 - shift.y, high = PixelDolphinWorld.sea - Self.leapRow - shift.y
        return from + (deep - from) * Self.smooth(0, 20, t) + (high - deep) * Self.smooth(24, 42, t) + (Self.leapRow - Self.waterRow) * Self.smooth(113, 126, t)
    }
    /// Where its center is, through every key without stopping, from where and how it was going.
    private func path(_ t: Float) -> SIMD2<Float> {
        let k = Self.endPath, n = k.count
        func at(_ i: Int) -> SIMD2<Float> { i < 0 ? leftFrom : SIMD2(k[i].y, k[i].z) + shift }
        func when(_ i: Int) -> Float { i < 0 ? 0 : k[i].x }
        guard t < k[n - 1].x else { return at(n - 1) }
        var i = 0
        while t >= k[i].x { i += 1 }
        let h = when(i) - when(i - 1), u = (t - when(i - 1)) / h, a = at(i - 1), b = at(i)
        let m0 = i == 0 ? leftSpeed / 60 * h * 0.6 : (b - at(i - 2)) / (when(i) - when(i - 2)) * h
        let m1 = i == n - 1 ? .zero : (at(i + 1) - a) / (when(i + 1) - when(i - 1)) * h
        let u2 = u * u, u3 = u2 * u
        let p0 = a * (2 * u3 - 3 * u2 + 1), p1 = b * (3 * u2 - 2 * u3)
        return p0 + m0 * (u3 - 2 * u2 + u) + p1 + m1 * (u3 - u2)
    }

    private func end(dt: Float, tick t: Float) {
        let was = ending
        ending = max(t, was)
        func now(_ at: Float) -> Bool { was < at && ending >= at }
        let e = ending
        if e < Float(leavingTicks) { show(Self.cue(leaving, at: e)) }
        else if leavingWhole && e < 24 { show(Pose.loop + 11) }
        else if e < Self.stillAt + 26 { show(Self.cue(Self.endCues, at: e)) }
        else {
            // Afloat, for as long as it takes.
            let q = e - Self.stillAt - 26
            show(Self.cue(Self.afloat, at: q.truncatingRemainder(dividingBy: Float(Self.afloatTicks))))
        }
        if frame == Pose.puff + 1 && lastFrame != frame {
            world.splash(at: shown + Self.mark(.blow, frame), toward: SIMD2(-6, -26), count: 5, spread: 10)
        }
        lastFrame = frame
        if frame >= 0 { tilt = Self.pitch(frame) }
        pos = path(e)
        camera.y = Double(endDepth(e))
        // Out of the water it stands nine rows up from it.
        if e >= 107 { pos.y = PixelDolphinWorld.surface(Float(camera.y)) - Self.water }
        // It keeps inside the frame till it is over the pearl, giving way a little at a time.
        nudge += ((e < 18 ? fit(pos.y, frame) - pos.y : 0) - nudge) * (1 - exp(-dt * 24))
        pos.y += nudge
        // Once it has been still a while it rides the water, a pixel up and down.
        bobbing = e > 200 ? sin((e - 200) / 60 * 1.9) : 0
        pos.y += bobbing * 0.99
        shown = SIMD2(pos.x.rounded(), pos.y.rounded())
        let gait = endSpeed(e)
        pace = gait
        camera.x += Double(gait * dt)

        if now(2) { world.click() }
        if now(Self.takeAt - 9) { world.reply(from: world.pearlPlace, to: beak, warm: true) }
        let water = PixelDolphinWorld.surface(Float(camera.y))
        if now(Self.breachAt) { world.splash(at: SIMD2(shown.x + 5, water), toward: SIMD2(16, -72), count: 16, spread: 26) }
        if now(Self.breachAt + 14) { world.splash(at: SIMD2(shown.x - 9, water), toward: SIMD2(8, -34), count: 7, spread: 14) }
        if now(Self.bowAt) { world.startBow() }
        if now(Self.bowEnd) { world.letBowGo() }
        if now(96) { world.splash(at: SIMD2(shown.x + 9, water), toward: SIMD2(4, -24), count: 3, spread: 14) }
        if e >= Self.takeAt && e < Self.giveAt { world.carry(at: gift(e)) }
        if now(Self.giveAt) { world.float(at: Self.pearlColumn + shift.x, from: shown.x + Self.mark(.gift, frame).x) }
        if now(109) { world.ring(at: shown.x + 3, strong: 1) }
    }

    /// The far end of the bow at `t`.
    private func bow(_ t: Float) -> SIMD2<Float> {
        var last = Self.bowDrawn[0], x = Self.bowDrawn[Self.bowDrawn.count - 1].y
        for k in Self.bowDrawn {
            if t < k.x { x = k.x > last.x ? last.y + (k.y - last.y) * (t - last.x) / (k.x - last.x) : k.y; break }
            last = k
        }
        let u = (x - Self.bowTop.x) / Self.bowReach.x
        return SIMD2(x, Self.bowTop.y + (1 - max(1 - u * u, 0).squareRoot()) * Self.bowReach.y) + shift
    }
    /// Where it holds the pearl. While it is under, the pearl's light is seen going by on its own.
    private func gift(_ t: Float) -> SIMD2<Float> {
        if frame >= 0 { return shown + Self.mark(.gift, frame) }
        let a = path(Self.underAt - 0.5) + Self.mark(.gift, Pose.hero + 10), b = path(107) + Self.mark(.gift, Pose.up)
        let u = Self.smooth(Self.underAt - 1, 107, t)
        return SIMD2(a.x + (b.x - a.x) * u, min(a.y + (b.y - a.y) * u + 6 * sin(u * .pi), Float(rows) - 4))
    }

    // MARK: Its company

    private static let friendLeap: [Cue] = [(Pose.podUp20 + 2, 4), (Pose.podleap, 7), (Pose.podleap + 1, 8), (Pose.podleap + 2, 9), (Pose.podleap + 3, 8), (Pose.podleap + 4, 9), (Pose.podDown20 + 3, 4)]
    private static let friendLeapPath: [Key] = [(0, 0, 0, 1), (6, -2, 3, 1), (16, 2, -10, 1), (26, 6, -15, 1), (36, 8, -11, 1), (46, 7, 2, 1), (56, 0, 0, 1)]
    private static let friendRoll: [Cue] = [(Pose.podroll, 4), (Pose.podroll + 1, 4), (Pose.podroll + 2, 4), (Pose.podroll + 3, 4), (Pose.podroll + 4, 4), (Pose.podroll + 5, 4)]

    private func keepCompany(dt: Float) {
        swim(&friends.0, 0, dt, on: bigCount >= 2 && ending < 0)
        swim(&friends.1, 1, dt, on: bigCount >= 3 && ending < 0)
    }

    private func swim(_ f: inout Friend, _ k: Int, _ dt: Float, on: Bool) {
        f.here += ((on ? 1 : 0) - f.here) * (1 - exp(-dt * (on ? 2.4 : 5)))
        if !on && f.here < 0.04 { f.frame = -1; f.at = SIMD2(-40, k == 0 ? 50 : 60) + shift; f.shown = f.at; return }
        // It takes up what the first one does, a moment later.
        f.tick += dt * 60
        if big && tick < 2 && f.act == 0 {
            if act == .leap || act == .stand { f.act = 1; f.tick = k == 0 ? -10 : -20 }
            if act == .corkscrew || act == .loop { f.act = 2; f.tick = k == 0 ? -10 : -18 }
        }
        let side: Float = k == 0 ? -1 : 1
        // They swim in time for a while, then change places.
        let round = clock * 0.17 + Float(k) * 0.5
        let far = 0.5 + 0.5 * sin(round * 2 * .pi)
        let away = 1 - f.here
        let t = clock * (2.3 + 0.8 * warm) - Float(k) * 0.9
        var target = SIMD2<Float>((k == 0 ? 25 : 18) + (f.act == 1 ? (k == 0 ? 8 : -4) : 10 * far) - away * 74, (k == 0 ? 42 : 60) + 2.4 * sin(t))
        if ending >= 0 { target.y += side * 16 * away }
        target += shift
        target.y -= (Float(camera.y) + shift.y) * 0.0
        f.beat += dt * 8 * min(2.5 + 0.95 * warm, 4)
        if f.beat >= 8 { f.beat -= 8 }
        let climb = -2.4 * cos(t) * (2.3 + 0.8 * warm)
        if f.act > 0 && f.tick >= 0 {
            let cues = f.act == 1 ? Self.friendLeap : Self.friendRoll
            var total: Float = 0
            for c in cues { total += Float(c.ticks) }
            f.frame = Self.cue(cues, at: f.tick)
            if f.act == 1 {
                let q = Self.along(Self.friendLeapPath, at: f.tick)
                target.x += q.x
                target.y = 59 + shift.y + q.y
            }
            if f.tick >= total { f.act = 0; f.beat = 0 }
        } else {
            let want: Float = climb > 3.6 || (ending >= 0 && k == 0) ? 1 : k == 1 && (climb < -3.6 || ending >= 0) ? -1 : 0
            if f.beat < 0.5 || f.beat > 4 && f.beat < 4.5 { f.tilt = want }
            f.frame = (f.tilt > 0 ? Pose.podUp20 : f.tilt < 0 ? Pose.podDown20 : Pose.pod) + Int(f.beat)
        }
        let r = Self.reach[f.frame]
        target.y = clamp(target.y, Float(rows) - 38 - r.x, Float(rows) - 2 - r.y)
        f.at += (target - f.at) * (1 - exp(-dt * (f.act == 1 ? 22 : 9)))
        if abs(f.at.x - f.shown.x) > 0.62 { f.shown.x = f.at.x.rounded() }
        if abs(f.at.y - f.shown.y) > 0.62 { f.shown.y = f.at.y.rounded() }
    }

    // MARK: The water

    private func tellWater(dt: Float) {
        var s = PixelDolphinWorld.Swimmer()
        let f = max(frame, 0)
        let a = tilt * .pi / 180
        s.beak = shown + Self.mark(.beak, f)
        s.fin = shown + Self.mark(.fin, f)
        s.fluke = shown + (Self.mark(.tipN, f) + Self.mark(.tipF, f)) * 0.5
        s.along = SIMD2(cos(a), -sin(a))
        s.aim = s.along
        s.roll = roll; s.wind = wind; s.curtain = curtain
        s.wake = min(0.55 + pace / 160, 1.4)
        // Out of the water, and whipping round to leave it, it draws nothing.
        if ending < 0, let m = move(of: act), m.rise > 0, tick > (act == .stand ? 0 : 6), tick < m.ticks - 5 { s.wake = 0 }
        if ending >= 0 {
            s.aim = simd_normalize(world.pearlPlace - s.beak)
            if ending > 30 { s.wake = 0 }
            if frame < 0 { s.beak.y = 200; s.fin.y = 200; s.fluke.y = 200 }
            s.bow = bow(ending)
        }
        if frame >= Pose.up && ending >= 0 { s.wake = 0 }
        s.crowded = friends.0.frame >= 0 ? friends.0.here : 0
        if friends.0.frame >= 0 && friends.1.frame < 0 { s.friend = friends.0.shown + Self.mark(.tail, friends.0.frame) }
        if talk != nil { s.wake = 0 }
        swimmer = s
        world.step(dt: dt, look: camera, swimmer: s, thinking: min(warm, 1), searching: ending < 0)
        if let talk { world.hear(talk.voice, row: 51 + shift.y + (shown.y - 51 - shift.y) * 0.4, at: shown.x - 15) }
        if world.clicked { pulse = 0.075 }
        // The glint slides along its back with the stroke.
        let sway = act == .swim ? 0.16 * sin(beat / 10 * 2 * .pi) : 0
        shine += (sway - shine) * (1 - exp(-dt * 14))
    }

    // MARK: The field

    var field: [Float] {
        if dirty {
            dirty = false
            write()
        }
        return storage
    }

    private func write() {
        world.clear(cells)
        world.paint(cells, swimmer: swimmer)
        let surface = PixelDolphinWorld.surface(Float(camera.y))
        let melon = shown + Self.mark(.melon, max(frame, 0))
        storage.withUnsafeMutableBufferPointer { p in
            let f = p.baseAddress!
            f[0] = 1
            f[1] = Float(frame); f[2] = shown.x; f[3] = shown.y
            f[4] = ending > Self.breachAt ? surface : 999
            f[5] = shine
            f[6] = Float(columns); f[7] = Float(rows)
            f[8] = Float(friends.0.frame); f[9] = friends.0.shown.x; f[10] = friends.0.shown.y
            f[11] = Float(friends.1.frame); f[12] = friends.1.shown.x; f[13] = friends.1.shown.y
            f[14] = pulse > 0 && frame >= 0 ? melon.x.rounded() : -99
            f[15] = melon.y.rounded()
            world.write(f + Self.worldAt)
            (f + Self.header).update(from: cells, count: columns * rows)
        }
    }

    /// With Reduce Motion, in the message bar: gliding, a look at us, your voice behind it.
    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let s = IslandPixelDolphinSim(talkingIn: size)
        s.frame = Pose.glance + 1
        s.pos = SIMD2(s.home, 51 + s.shift.y)
        s.shown = s.pos
        s.world.voice = .level(voice, row: s.pos.y, from: 12, to: Int(s.home) - 17)
        s.swimmer.beak = s.beak
        s.write()
        return s.storage
    }

    /// The end pose, for Reduce Motion: up beside its pearl, looking at us.
    static func settled(size: SIMD2<Float>) -> [Float] {
        let s = IslandPixelDolphinSim(size: size)
        s.ending = 1000
        s.frame = Pose.us
        s.pos = SIMD2(62, 51) + s.shift
        s.shown = s.pos
        s.camera = SIMD2(0, Double(PixelDolphinWorld.sea - waterRow - s.shift.y))
        s.world.settle(look: s.camera, pearl: pearlColumn + s.shift.x)
        s.swimmer.beak = s.beak
        s.swimmer.fin = s.shown + mark(.fin, Pose.us)
        s.swimmer.fluke = SIMD2(-99, 200)
        s.write()
        return s.storage
    }
}

/// The dolphin's world: a dark drawn by listening. It clicks, the clicks run ahead as tight arcs,
/// and each arc draws for a blink the line of what is hidden there: an arch, a sunken bell, a
/// turtle, an anchor. Then it is black again. The water glows only where the dolphin touches it: two
/// thin sheets come off the fin and the flukes, twist, and break into droplets. The sea has a
/// surface, shown by nothing but the glints near something bright. The answer is a pearl it hears
/// in a shell far down, fetches, and sets afloat.
///
/// Everything lives in the water's own art pixels and stays where it was made; the camera goes by
/// over it a whole pixel at a time, so nothing shimmers. The wake, drops, glints, the bow and the
/// pearl are painted here into the scene's grid as flat colors; the clicks and the pieces go into
/// the field as places, and the shader (dw_echo) works out what is heard.
///
/// A painted cell: 256 and up behind the dolphin, 512 and up in front. What is left over is the
/// hue times 8 plus the step (dw_spark).
///
/// In the field, `size` floats:
///   0       how fast a click runs, art pixels a second
///   1       the row the surface is on, 999 when it is far above
///   2, 3    the pearl's middle; 4 how strongly it lights the dolphin, 0 to 3
///   5       the last click of the search (9999999 while it goes on): those after it hear only the
///           pearl's shell, and what the earlier ones drew goes out by itself
///   6       the beak's column; 7 is 1 on the step a click leaves it
///   8...    six clicks, eight floats each: its middle, how far out it has run (0 for none), the
///           way it was sent, its number, its strength (0, or 1 for a hard one), and its kind: 0 a
///           click, 1 an echo coming back, 2 the pearl's
///   56...   five pieces, four floats each: the drawing plus 1 (0 for none), its top left corner,
///           then 1 when turned over, plus 2 for the pearl's shell, plus 4 times its drawings
final class PixelDolphinWorld {
    static let size = 76
    private static let clicksAt = 8, clickMost = 6, piecesAt = 56, pieceMost = 5
    static let behind: Float = 256, front: Float = 512
    /// The surface's row in the water. The camera at rest looks well under it.
    static let sea: Float = 22

    /// What the swimming tells the water each step, in the frame's art pixels.
    struct Swimmer {
        var beak = SIMD2<Float>(0, 0), fin = SIMD2<Float>(0, 0), fluke = SIMD2<Float>(0, 0)
        /// The way it goes, length 1, and the way it points its clicks.
        var along = SIMD2<Float>(1, 0), aim = SIMD2<Float>(1, 0)
        /// How far it has rolled, radians, and how much that winds the wake, 0 to 1.
        var roll: Float = 0, wind: Float = 0
        /// How wide the wake opens: 1 swimming, more at speed, 0 when it hardly moves.
        var wake: Float = 1
        /// A curtain of light thrown off the flukes, 0 to 1.
        var curtain: Float = 0
        /// Where the bow is drawn from.
        var bow = SIMD2<Float>(0, 0)
        /// The flukes of the first that joins it, further back, while it is the only one; off the frame
        /// the rest of the time.
        var friend = SIMD2<Float>(-99, 0)
        /// How much company there is, 0 to 1: the wake is shorter then, to leave them room.
        var crowded: Float = 0
    }

    /// What is out there: its first drawing, how many it has, its width and height, and where it
    /// belongs (0 the sea floor, 1 open water). The last one holds the answer.
    private static let things: [SIMD8<Int32>] = [
        SIMD8(0, 1, 56, 36, 0, 0, 0, 0),  // arch
        SIMD8(1, 1, 27, 33, 0, 0, 0, 0),  // stack
        SIMD8(2, 1, 36, 27, 0, 0, 0, 0),  // staghorn
        SIMD8(3, 1, 29, 28, 0, 0, 0, 0),  // fan
        SIMD8(4, 1, 33, 31, 0, 0, 0, 0),  // bell
        SIMD8(5, 1, 27, 31, 0, 0, 0, 0),  // anchor
        SIMD8(6, 1, 58, 31, 0, 0, 0, 0),  // ribs
        SIMD8(7, 1, 29, 29, 0, 0, 0, 0),  // wheel
        SIMD8(8, 4, 37, 27, 1, 0, 0, 0),  // turtle
        SIMD8(12, 3, 19, 31, 1, 0, 0, 0),  // jelly
        SIMD8(15, 4, 43, 29, 1, 0, 0, 0),  // manta
        SIMD8(19, 2, 20, 23, 1, 0, 0, 0),  // angelfish
        SIMD8(21, 2, 43, 24, 1, 0, 0, 0),  // school
        SIMD8(23, 1, 15, 27, 1, 0, 0, 0),  // seahorse
        SIMD8(24, 1, 29, 22, 1, 0, 0, 0),  // nautilus
        SIMD8(25, 2, 33, 25, 0, 0, 0, 0),  // octopus
        SIMD8(27, 1, 27, 20, 0, 0, 0, 0),  // shell
    ]
    /// The order they come in: the big ones apart, a creature after a thing.
    private static let order = [0, 8, 5, 11, 2, 15, 7, 10, 3, 12, 6, 9, 4, 14, 1, 13]

    // MARK: State

    private struct Wet {
        var x: Float = 0, y: Float = 0, vx: Float = 0, vy: Float = 0
        var nx: Float = 0, ny: Float = 1
        var wide: Float = 0, twist: Float = 0, born: Float = -99, life: Float = 1
        /// How far along the wake it is, and how it faces us, -1 to 1.
        var along: Float = 0, face: Float = 0, curtain: Float = 0
    }
    private struct Drop {
        var x: Float = 0, y: Float = 0, vx: Float = 0, vy: Float = 0
        var age: Float = 9, life: Float = 0
        var hue: Int32 = 0
        /// 0 a mote in the water, 1 a drop in the air, 2 one that leaves no ripple.
        var air: Int32 = 0
    }
    private struct Ring { var x: Float = 0, age: Float = 9, strong: Float = 0 }
    private struct Click {
        var x: Float = 0, y: Float = 0, r: Float = 0, ax: Float = 1, ay: Float = 0
        var number: Int32 = 0, power: Int32 = 0, kind: Int32 = 0, reach: Float = 0
    }
    private struct Thing { var kind: Int32 = -1, x: Int32 = 0, y: Int32 = 0, flip: Int32 = 0 }

    private let columns: Int, rows: Int
    private static let long = 128, strands = 3, dropMost = 96, bowMost = 176, ringMost = 6
    private let wet: UnsafeMutablePointer<Wet>
    private let drops: UnsafeMutablePointer<Drop>
    private let bow: UnsafeMutablePointer<Wet>
    private let rings: UnsafeMutablePointer<Ring>
    private let clicks: UnsafeMutablePointer<Click>
    private let shown: UnsafeMutablePointer<Thing>
    private let touched: UnsafeMutablePointer<Int32>
    private let lastRun: UnsafeMutablePointer<Int>
    private var touchedCount = 0
    private let touchMost: Int
    private var serial = 0, head = 0, nextDrop = 0, nextRing = 0, nextClick = 0, count: Int32 = 0
    private var run: Float = 0
    private var last = Swimmer(), started = false
    private var clock: Float = 0, toClick: Float = 0.25
    /// True on the step a click leaves the dolphin.
    private(set) var clicked = false
    private var camera = SIMD2<Int>(0, 0)
    private var nextThing = 0, nextPlace = 178
    private var heard: Float = 9_999_999
    /// The bow over the last leap: how many points it has, and how long since it was let go.
    private var bowSoft = SIMD2<Float>(0, 0)
    private var bowCount = 0, bowing = false, bowAge: Float = -1
    /// The pearl: 0 none yet, 1 in its shell, 2 carried, 3 afloat.
    private(set) var pearl = 0
    private var pearlAt = SIMD2<Float>(0, 0), pearlAge: Float = 0, shellAge: Float = 0, found: Float = -1

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        // The message bar's frame is wider, and your voice may fill the lower half of it.
        touchMost = columns > 300 ? columns * 48 : max(5200, columns * 34)
        wet = .allocate(capacity: Self.long * Self.strands); wet.initialize(repeating: Wet(), count: Self.long * Self.strands)
        drops = .allocate(capacity: Self.dropMost); drops.initialize(repeating: Drop(), count: Self.dropMost)
        bow = .allocate(capacity: Self.bowMost); bow.initialize(repeating: Wet(), count: Self.bowMost)
        rings = .allocate(capacity: Self.ringMost); rings.initialize(repeating: Ring(), count: Self.ringMost)
        clicks = .allocate(capacity: Self.clickMost); clicks.initialize(repeating: Click(), count: Self.clickMost)
        shown = .allocate(capacity: Self.pieceMost); shown.initialize(repeating: Thing(), count: Self.pieceMost)
        touched = .allocate(capacity: touchMost); touched.initialize(repeating: 0, count: touchMost)
        lastRun = .allocate(capacity: Self.strands); lastRun.initialize(repeating: .min, count: Self.strands)
    }

    deinit {
        wet.deallocate(); drops.deallocate(); bow.deallocate(); rings.deallocate()
        clicks.deallocate(); shown.deallocate(); touched.deallocate(); lastRun.deallocate()
    }

    @inline(__always)
    private static func hash(_ i: Int, _ salt: Int) -> Int {
        var h = UInt32(truncatingIfNeeded: i &* 73_856_093 ^ salt &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Int((h ^ (h >> 16)) & 0xffff)
    }

    // MARK: What the swimming asks for

    /// The surface's row in the frame, for a camera this far down.
    static func surface(_ camera: Float) -> Float { sea - camera }

    /// How fast a click runs through the water, art pixels a second.
    static let speed: Float = 260

    /// A click out of its turn: a hard one is brighter and restarts the rhythm.
    func click(hard: Bool = true) { toClick = 0; hardNext = hard }
    private var hardNext = false

    /// An echo comes back from a place in the frame to the beak.
    func reply(from at: SIMD2<Float>, to beak: SIMD2<Float>, warm: Bool) {
        let d = beak - at, l = max(simd_length(d), 1)
        send(Click(x: (at.x + Float(camera.x)).rounded(), y: (at.y + Float(camera.y)).rounded(), r: 3, ax: d.x / l, ay: d.y / l,
                   number: 0, power: 0, kind: warm ? 2 : 1, reach: l - 3))
    }

    /// Drops thrown into the air (or a burst of motes under the surface) from a place in the frame.
    func splash(at: SIMD2<Float>, toward v: SIMD2<Float>, count n: Int, spread: Float) {
        for i in 0..<n {
            let a = Float(Self.hash(nextDrop + i, 21) % 200) / 100 - 1, b = Float(Self.hash(nextDrop + i, 22) % 100) / 100
            drop(x: at.x + Float(camera.x) + a * 2, y: at.y + Float(camera.y), vx: v.x + a * spread, vy: v.y * (0.45 + 0.75 * b),
                 life: 1.3, hue: b > 0.6 ? 0 : 1, air: true)
        }
        if n > 5 { ring(at: at.x, strong: 1) }
    }

    /// A pair of short ripples going out from a column of the frame, on the surface.
    func ring(at x: Float, strong: Float) {
        rings[nextRing] = Ring(x: x + Float(camera.x), age: 0, strong: strong)
        nextRing = (nextRing + 1) % Self.ringMost
    }

    /// The answer's pearl lies in its shell at a place in the frame, unseen until it is heard.
    func hide(at: SIMD2<Float>) {
        guard pearl == 0 else { return }
        pearl = 1; pearlAge = 0; shellAge = 0
        pearlAt = SIMD2((at.x + Float(camera.x)).rounded(), (at.y + Float(camera.y)).rounded())
    }
    /// It is at the beak; call it each step while it is carried.
    func carry(at: SIMD2<Float>) {
        if pearl != 2 { pearl = 2; pearlAge = 0 }
        pearlAt = SIMD2(at.x + Float(camera.x), at.y + Float(camera.y))
    }
    /// It is set down on the water at a column of the frame.
    func float(at x: Float, from start: Float? = nil) {
        guard pearl != 3 else { return }
        pearl = 3; pearlAge = 0
        push = (start ?? x) - x
        pearlAt = SIMD2((x + Float(camera.x)).rounded(), Self.sea - 1)
        ring(at: x + push, strong: 1.4)
    }
    /// How far it still has to drift to its place, from the nudge it was let go with.
    private var push: Float = 0
    /// Where the pearl is in the frame.
    var pearlPlace: SIMD2<Float> {
        let left = pearl == 3 ? push * exp(-pearlAge * 11) : 0
        return pearlAt - SIMD2(Float(camera.x) - left, Float(camera.y))
    }

    /// The great leap's wake is drawn after it as a bow in the hour's colors, from here until it is
    /// let go; then it comes apart from its first end.
    func startBow() { bowing = true; bowCount = 0; bowAge = -1; bowShed = 0 }
    func letBowGo() { if bowing { bowing = false; bowAge = 0 } }

    // MARK: Stepping

    private func send(_ c: Click) {
        clicks[nextClick] = c
        nextClick = (nextClick + 1) % Self.clickMost
    }

    private func drop(x: Float, y: Float, vx: Float, vy: Float, life: Float, hue: Int, air: Bool, quiet: Bool = false) {
        drops[nextDrop] = Drop(x: x, y: y, vx: vx, vy: vy, age: 0, life: life, hue: Int32(hue), air: air ? (quiet ? 2 : 1) : 0)
        nextDrop = (nextDrop + 1) % Self.dropMost
    }

    /// One step. `look` is the camera's place in the water, art pixels; `thinking` 0 to 1 is how
    /// long the search has gone on; `searching` is false from the answer on.
    func step(dt: Float, look: SIMD2<Double>, swimmer s: Swimmer, thinking: Float, searching: Bool) {
        clock += dt
        camera = SIMD2(Int(look.x.rounded(.down)), Int(look.y.rounded(.down)))
        let cx = Float(camera.x), cy = Float(camera.y)
        if !started { last = s; started = true }

        stepClicks(dt, s, cx, cy, thinking, searching)
        stepThings(searching)
        stepWake(dt, s, look, cx, cy)
        stepDrops(dt)
        for i in 0..<Self.ringMost { rings[i].age += dt }
        stepBow(dt, s, cx, cy)
        pearlAge += dt
        shellAge += dt
        last = s
    }

    private func stepClicks(_ dt: Float, _ s: Swimmer, _ cx: Float, _ cy: Float, _ thinking: Float, _ searching: Bool) {
        clicked = false
        for i in 0..<Self.clickMost where clicks[i].r > 0 {
            clicks[i].r += Self.speed * (clicks[i].kind > 0 ? 0.62 : 1) * dt
            if clicks[i].r > clicks[i].reach { clicks[i].r = 0 }
        }
        // The pearl wakes when a click first gets to it, or by itself if none has in time.
        if pearl == 1 {
            if found >= 0 { found += dt } else if shellAge > 0.36 { found = 0 } else {
                for i in 0..<Self.clickMost where clicks[i].r > 0 && clicks[i].kind == 0 && Float(clicks[i].number) > heard {
                    let to = pearlAt - SIMD2(clicks[i].x, clicks[i].y), far = simd_length(to)
                    if clicks[i].r > far && simd_dot(to, SIMD2(clicks[i].ax, clicks[i].ay)) > far * 0.3 { found = 0 }
                }
            }
        }
        toClick -= dt
        let under = s.beak.y > Self.sea - cy + 1
        if toClick <= 0 && under && (searching || hardNext) {
            count += 1
            send(Click(x: (s.beak.x + cx).rounded(), y: (s.beak.y + cy).rounded(), r: 2, ax: s.aim.x, ay: s.aim.y,
                       number: count, power: hardNext ? 1 : 0, kind: 0, reach: 290))
            hardNext = false
            clicked = true
            // Its rhythm: slower at first, then closer and closer, with a longer breath now and then.
            let gap = 0.66 - 0.26 * thinking
            toClick = (gap + (count % 4 == 0 ? 0.22 : 0))
        }
    }

    private func stepThings(_ searching: Bool) {
        if searching { heard = 9_999_999 } else if heard > 9_000_000 { heard = Float(count) }
        for i in 0..<Self.pieceMost where shown[i].kind >= 0 {
            if Int(shown[i].x) + Int(Self.things[Int(shown[i].kind)][2]) < camera.x { shown[i].kind = -1 }
        }
        guard searching, nextPlace - camera.x < columns + 6 else { return }
        for i in 0..<Self.pieceMost where shown[i].kind < 0 {
            // Every one of them once, in an order that keeps the big ones apart, before any again.
            let kind = Self.order[nextThing % Self.order.count], t = Self.things[kind]
            let h = Self.hash(nextThing, 31)
            // The floor's stand on the frame's last rows; the swimmers keep above or below the middle.
            let y = t[4] == 0 ? rows - 1 - Int(t[3]) : h % 2 == 0 ? 33 + h / 2 % 4 : rows - 4 - Int(t[3]) - h / 2 % 3
            shown[i] = Thing(kind: Int32(kind), x: Int32(nextPlace), y: Int32(y), flip: t[4] == 1 ? 0 : Int32(h >> 5 & 1))
            nextPlace += Int(t[2]) + 34 + (h >> 7) % 34
            nextThing += 1
            return
        }
    }

    private func stepWake(_ dt: Float, _ s: Swimmer, _ look: SIMD2<Double>, _ cx: Float, _ cy: Float) {
        // How far the body went through the water since the last step.
        let here = SIMD2(s.beak.x + Float(look.x), s.beak.y + Float(look.y))
        run += min(max(simd_dot(here - lastBeak, heading), 0), 6)
        lastBeak = here
        let surface = Self.sea - cy
        serial += 1
        head = serial % Self.long
        // The way it goes, without each stroke's own swing.
        let k0 = 1 - exp(-dt * 16)
        heading += (s.along - heading) * k0
        let l = max(simd_length(heading), 0.05)
        let side = SIMD2(-heading.y, heading.x) / l
        let middle = s.fluke
        for k in 2..<Self.strands {
            // A friend's wake is one dim thread.
            let q0 = s.friend, i = k - 2
            var q = q0
            if q0.x > -20 {
                // It follows a moment behind, as the first one's does.
                let world = SIMD2(q0.x + Float(look.x), q0.y + Float(look.y))
                let near = simd_distance(softFriend[i], world) < 12
                softFriend[i] = near ? softFriend[i] + (world - softFriend[i]) * (1 - exp(-dt * 14)) : world
                q = SIMD2(softFriend[i].x - Float(look.x), softFriend[i].y - Float(look.y))
            }
            var w = Wet()
            if q.x > -20 && q.y > surface + 1 {
                w.x = q.x + cx; w.y = q.y + cy; w.born = clock; w.life = 0.24; w.along = run; w.wide = 0
            }
            wet[k * Self.long + head] = w
        }
        for k in 0..<2 {
            let own = k == 0 ? s.fin : s.fluke
            let turn = s.roll + (k == 0 ? Float.pi : 0)
            let wound = middle + side * (cos(turn) * 6.5)
            var p = own + (wound - own) * s.wind
            var w = Wet()
            let wetNow = p.y > surface + 1 && s.wake > 0.02
            // The water takes a moment to follow, which rounds off each stroke. It starts again
            // from where it is after the air.
            let world = SIMD2(p.x + Float(look.x), p.y + Float(look.y))
            let soft = k == 0 ? softFin : softFluke
            let next = wasWet[k] == 1 ? soft + (world - soft) * (1 - exp(-dt * 24)) : world
            if k == 0 { softFin = next } else { softFluke = next }
            wasWet[k] = wetNow ? 1 : 0
            p = SIMD2(next.x - Float(look.x), next.y - Float(look.y))
            if wetNow {
                let before = k == 0 ? last.fin : last.fluke
                // What the stroke throws sideways, and a little outward of its own.
                let flung = SIMD2(p.x - before.x, p.y - before.y) / max(dt, 0.001)
                let across = min(max(simd_dot(flung, side), -70), 70)
                let out: Float = k == 0 ? -3 : 3
                w.x = p.x + cx; w.y = p.y + cy
                let push = (across * 0.05 + out) * (1 - s.wind) + cos(turn) * 9 * s.wind
                w.vx = side.x * push; w.vy = side.y * push
                w.nx = side.x; w.ny = side.y
                w.wide = (k == 0 ? 3.4 : 5.6) * s.wake * (1 - 0.4 * s.wind) * min((p.y - surface) / 9, 1)
                w.twist = run * 0.115 + (k == 0 ? 1.9 : 0)
                w.born = clock
                w.life = (k == 0 ? 0.50 - 0.20 * s.crowded : 0.66 - 0.14 * s.crowded) * (1 + 0.35 * s.wind) * (1 - 0.18 * s.curtain)
                w.along = run
                w.face = s.wind > 0.05 ? sin(turn) * s.wind : 0
                w.curtain = k == 1 ? s.curtain : 0
                if w.curtain > 0 { w.vx += -s.along.x * 14 * w.curtain; w.vy += -s.along.y * 14 * w.curtain + 10 * w.curtain }
            }
            wet[k * Self.long + head] = w
        }
        // Where a run of the wake has burnt down, the droplet it was drawn around is left.
        for k in 0..<2 {
            if burnt[k] < serial - Self.long + 1 { burnt[k] = serial - Self.long + 1 }
            while burnt[k] < serial {
                let w = wet[k * Self.long + burnt[k] % Self.long], age = clock - w.born
                if age < w.life * 0.80 { break }
                burnt[k] += 1
                let i = Int(w.along) / Self.run
                if w.born < 0 || age > w.life || i <= lastRun[k] { continue }
                lastRun[k] = i
                let h = Self.hash(i, 40 + k), gone = Self.slid(age)
                drop(x: w.x + w.vx * gone, y: w.y + w.vy * gone, vx: 0, vy: Float(h % 100) * 0.14 - 7, life: 0.45 + Float(h >> 7 & 63) * 0.012,
                     hue: h % 3 == 0 ? 1 : 2 + k, air: false)
            }
        }
    }
    /// How far something let go in the water gets in this long, as a share of its first speed.
    @inline(__always)
    private static func slid(_ age: Float) -> Float { (1 - exp(-4.5 * age)) / 4.5 }
    private var burnt = SIMD2<Int>(0, 0)
    private var softFin = SIMD2<Float>(0, 0), softFluke = SIMD2<Float>(0, 0), wasWet = SIMD2<Int32>(0, 0)
    private var softFriend = [SIMD2<Float>](repeating: SIMD2(-999, 0), count: 2)
    private var lastBeak = SIMD2<Float>(0, 0), heading = SIMD2<Float>(1, 0)
    /// The wake comes apart in runs this long, each around its own droplet.
    private static let run = 8

    private func stepDrops(_ dt: Float) {
        for i in 0..<Self.dropMost where drops[i].age < drops[i].life {
            drops[i].age += dt
            drops[i].x += drops[i].vx * dt
            drops[i].y += drops[i].vy * dt
            if drops[i].air > 0 {
                // Slower than a real drop falls, so it hangs where it can be seen.
                drops[i].vy += 150 * dt
                if drops[i].y >= Self.sea {
                    if drops[i].vy > 0 {
                        drops[i].age = 9
                        if i % 4 == 0 && drops[i].air == 1 { ring(at: drops[i].x - Float(camera.x), strong: 0.5) }
                    }
                }
            } else {
                drops[i].vx *= 1 - 3 * dt; drops[i].vy *= 1 - 3 * dt
            }
        }
    }

    private func stepBow(_ dt: Float, _ s: Swimmer, _ cx: Float, _ cy: Float) {
        if bowing && bowCount < Self.bowMost {
            // It follows the body's own line, without the last flick of the flukes.
            let p = bowCount == 0 ? SIMD2(s.bow.x + cx, s.bow.y + cy) : bowSoft + (SIMD2(s.bow.x + cx, s.bow.y + cy) - bowSoft) * (1 - exp(-dt * 60))
            bowSoft = p
            let far = bowCount == 0 ? 9 : simd_distance(p, SIMD2(bow[bowCount - 1].x, bow[bowCount - 1].y))
            if far >= 0.9 {
                // About a point for every pixel of the way, so a fast stretch has no gaps.
                let n = bowCount == 0 ? 1 : min(Int((far / 1.2).rounded(.up)), 6)
                let from = bowCount == 0 ? p : SIMD2(bow[bowCount - 1].x, bow[bowCount - 1].y)
                for j in 1...n where bowCount < Self.bowMost {
                    let q = from + (p - from) * (Float(j) / Float(n))
                    var w = Wet()
                    w.x = q.x; w.y = q.y; // Its rows lie on the inside of the bend.
                    let d = p - from, l = max(simd_length(d), 0.01)
                    let n = bowCount == 0 ? SIMD2(-s.along.y, s.along.x) : SIMD2(-d.y, d.x) / l
                    let was = bowCount == 0 ? n : SIMD2(bow[bowCount - 1].nx, bow[bowCount - 1].ny)
                    let mixed = was + (n - was) * 0.2
                    w.nx = mixed.x; w.ny = mixed.y
                    w.along = Float(bowCount)
                    w.born = clock
                    bow[bowCount] = w
                    bowCount += 1
                }
            }
        }
        // Drops fall from it all the while, from where it is oldest first.
        if bowCount > 0 && bowGone < bowCount {
            let i = bowShed * Self.run + 2 + Self.hash(bowShed, 61) % 4
            if i < bowCount && (clock - bow[i].born > 0.50 || bowAge >= 0 && bowGone >= i - 14) {
                let w = bow[i], h = Self.hash(bowShed, 62)
                drop(x: w.x + w.nx * 2, y: w.y + w.ny * 2, vx: Float(h >> 4 & 7) - 2, vy: bowAge >= 0 ? 34 + Float(h >> 7 & 15) : Float(h >> 7 & 7) - 2, life: bowAge >= 0 ? 0.34 : 0.55, hue: 1 + h % 3, air: w.y < Self.sea, quiet: true)
                bowShed += 1
            }
        }
        if bowAge >= 0 {
            bowAge += dt
            if bowGone > bowCount { bowAge = -1; bowCount = 0 }
        }
    }
    /// How many of its runs have let their drop go.
    private var bowShed = 0
    /// How many of the bow's points have gone since it was let go.
    private var bowGone: Int { bowAge < 0 ? 0 : max(Int(bowAge * 480) - 4, 0) }

    // MARK: Painting

    @inline(__always)
    private func dot(_ f: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ layer: Float, _ hue: Int, _ step: Int, over: Bool = true) {
        // Nothing of its own stands on the frame's edges, and toward the sides it goes down in steps.
        let edge = min(min(x, columns - 1 - x) / 2, rows - 2 - y)
        guard edge >= 1, y >= 1, touchedCount < touchMost else { return }
        let s = min(step, edge)
        let i = y * columns + x
        if !over && f[i] > 0 { return }
        f[i] = layer + Float(hue * 8 + s)
        touched[touchedCount] = Int32(i)
        touchedCount += 1
    }

    /// Clears what it painted last time. First of all.
    func clear(_ f: UnsafeMutablePointer<Float>) {
        for n in 0..<touchedCount { f[Int(touched[n])] = 0 }
        touchedCount = 0
    }

    /// Paints everything into the grid, from the back to the front.
    func paint(_ f: UnsafeMutablePointer<Float>, swimmer s: Swimmer) {
        let surface = Int(Self.sea) - camera.y
        if bowCount > 1 { paintBow(f) }
        if let voice { paintVoice(f, voice) }
        for k in stride(from: Self.strands - 1, through: 0, by: -1) { paintWake(f, k) }
        paintDrops(f)
        if surface > 27 && surface < rows - 1 { paintSurface(f, surface, s) }
        if pearl > 0 { paintPearl(f, surface) }
    }

    private func paintWake(_ f: UnsafeMutablePointer<Float>, _ k: Int) {
        let cx = Float(camera.x), cy = Float(camera.y)
        var before = -1, px0: Float = 0, py0: Float = 0
        for j in 1...Self.long {
            let i = k * Self.long + (head + j) % Self.long
            var w = wet[i]
            let age = clock - w.born
            guard w.born >= 0, age < w.life * 0.99 else { before = -1; continue }
            let gone = Self.slid(age)
            w.x += w.vx * gone; w.y += w.vy * gone
            let lx = px0, ly = py0
            px0 = w.x; py0 = w.y
            defer { before = i }
            let t = age / w.life
            // It comes apart: a run shortens around its droplet in whole pixels.
            if t > 0.42 && w.curtain <= 0.05 {
                let r = Int(w.along), at = r % Self.run, i = r / Self.run
                let seed = 2 + Self.hash(i, 40 + k) % 4
                if abs(at - seed) > Int((0.99 - t) / 0.57 * 5.6) { continue }
            }
            // The sheet twists as it trails: now its face to us, now its back.
            let c = cos(w.twist + age * 2.4)
            let open = t < 0.30 ? 0.35 + t * 2.17 : t < 0.5 ? 1 : max(1 - (t - 0.5) * 1.7, 0.2)
            // Each fold is a leaf: thin at its ends, full in the middle, swelling to both sides.
            var across = w.wide * open * c * (0.55 + 0.45 * abs(c))
            let toward = c >= 0
            if w.curtain > 0.05 { across = w.curtain * (3 + 7.5 * min(t * 3.2, 1)) }
            let n = max(Int(abs(across) + 0.5), 1)
            // A curtain hangs in folds, its hem scalloped, a dark line where two folds meet.
            let hung = w.curtain > 0.05, fold = abs(sin(w.along * .pi / 11)), pleat = hung && fold < 0.17
            // One side of each fold is in its own shade, and it goes out as it ages.
            let shade = (hung && sin(w.along * .pi / 5.5) > 0 ? 1 : 0) + (t > 0.72 ? 2 : t > 0.5 ? 1 : 0)
            // The curtain runs back up into its top edge as it goes out, a fold at a time.
            let left = hung ? max(1 - max(t - 0.36, 0) * (1.9 + 0.5 * sin(w.along * .pi / 5.5)), 0) : 1
            if hung && left < 0.02 { continue }
            let reach = hung ? max(Int(Float(n) * left * (0.35 + 0.65 * fold.squareRoot())), 1) : n
            let sign: Float = across < 0 ? -1 : 1
            let swell = hung ? 0 : -(Float(n - 1) * 0.4).rounded() * sign
            let far = w.face < -0.35
            let lift = far ? -2 : k > 1 ? -3 : 0
            var steps = 1
            var px: Float = 0, py: Float = 0
            if before >= 0 {
                px = lx - w.x; py = ly - w.y
                let d = max(abs(px), abs(py))
                if d > 7 { px = 0; py = 0 } else { steps = max(Int(d.rounded(.up)), 1) }
            }
            for q in 0..<steps {
                let u = Float(q) / Float(steps)
                let x = w.x + px * u - cx, y = w.y + py * u - cy
                for m in stride(from: n - 1, through: 0, by: -1) {
                    if hung && (m > reach || pleat && m > reach / 3) { continue }
                    let o = Float(m) * sign + swell
                    // The colors change a little later on each row, so no band ends in a straight cut.
                    let tm = t - Float(min(m, 4)) * 0.028
                    var band = k > 1 ? 3 : tm < 0.10 ? 0 : tm < 0.36 ? 1 : tm < 0.62 ? 2 : tm < 0.82 ? 3 : 4
                    let level = tm < 0.36 ? 6 : tm < 0.55 ? 5 : tm < 0.74 ? 4 : 3
                    var step = m == 0 ? level : m == n - 1 && n > 2 ? level - 1 : level - (toward ? 2 : 3)
                    band = min(m == 0 ? band : toward ? band + 1 : band + 2, 4)
                    if hung {
                        // The curtain's colors lie along it, the same as the bow's will.
                        let q = Float(m) / Float(reach)
                        band = m == 0 ? 0 : q < 0.24 ? 1 : q < 0.58 ? 2 : q < 0.84 ? 3 : 4
                        step = (m == 0 ? 6 : q < 0.30 ? 5 : q < 0.58 ? 4 : 3) - shade
                    }
                    // It hangs back a little toward its hem.
                    let lean = hung ? -Float(m * m) * 0.022 : 0
                    dot(f, Int((x + lean + w.nx * o).rounded()), Int((y + w.ny * o).rounded()), w.face > 0.35 ? Self.front : Self.behind, band, max(step + lift, 1))
                    // Where the rows spread apart, the pixel under is filled as well.
                    if m > 0 && n > 2 { dot(f, Int((x + lean + w.nx * o).rounded()), Int((y + w.ny * o).rounded()) + 1, Self.behind, band, max(step + lift, 1), over: false) }
                }
            }
        }
    }

    /// The voice in the message bar, laid along the water; nil in the island.
    var voice: TalkTrail?
    /// How far it reaches over and under its middle at its loudest, and how long one swell of it is.
    private static let voiceReach: Float = 14, voiceTurn: Float = 31

    /// What's being said, as the flukes leave column `x` of the frame behind.
    func hear(_ said: Float, row: Float, at x: Float) {
        voiceFront = x
        voice?.lay(said, row: row, to: Int(x) + camera.x)
    }
    private var voiceFront: Float?

    /// Your voice as the wake: the light off the fin and the flukes, two swells that weave through
    /// each other, each with a thin sheet of itself trailing inside it. They swing as far as you were
    /// loud and lie close in a silence. A word keeps its shape, goes down through the water's
    /// colors, and at the end comes apart in droplets.
    private func paintVoice(_ f: UnsafeMutablePointer<Float>, _ voice: TalkTrail) {
        let last = (0..<columns).last { voice.at($0 + camera.x) != nil } ?? 0
        let front = max(voiceFront ?? Float(last), 1)
        for k in 0..<2 {
            var before: Int?
            for x in 0..<columns {
                guard let laid = voice.soft(x + camera.x) else { before = nil; continue }
                let column = x + camera.x, away = front - Float(x), t = min(max(away / front, 0), 1)
                let wide = 1.4 + laid.said * min(max(away / 8, 0), 1) * Self.voiceReach
                let turn = Float(column) * 2 * .pi / Self.voiceTurn + (k == 0 ? 2.2 : 0)
                let swing = sin(turn) * wide, y = Int((laid.row + swing).rounded())
                let was = before ?? y
                before = y
                // It comes apart: a run shortens round its droplet in whole pixels.
                if t > 0.5 {
                    let run = column / Self.run, at = column % Self.run, seed = 2 + Self.hash(run, 40 + k) % 4
                    if abs(at - seed) > Int((1 - t) / 0.5 * 5.6 + 0.6) { continue }
                }
                let band = min((t < 0.10 ? 0 : t < 0.34 ? 1 : t < 0.60 ? 2 : t < 0.82 ? 3 : 4) + (k == 0 ? 1 : 0), 4)
                let level = (t < 0.34 ? 6 : t < 0.60 ? 5 : t < 0.82 ? 4 : 3) - (k == 0 ? 1 : 0)
                // The sheet hangs toward the middle, fullest where the swell turns.
                let inward = swing > 0 ? -1 : 1, deep = Int((abs(swing) * 0.62 * (1 - 0.5 * t)).rounded())
                if deep > 0 {
                    for m in stride(from: deep, through: 1, by: -1) {
                        let q = Float(m) / Float(deep)
                        dot(f, x, y + m * inward, Self.behind, min(band + (q < 0.4 ? 1 : 2), 4), max(level - (q < 0.4 ? 2 : q < 0.75 ? 3 : 4), 1), over: k == 1)
                    }
                }
                // Where it climbs fast it is drawn up the column, so it never has a gap.
                let a = was < y ? was + 1 : y, b = was > y ? was - 1 : y
                for v in min(a, b)...max(a, b) { dot(f, x, v, Self.behind, band, level) }
            }
        }
    }

    private func paintDrops(_ f: UnsafeMutablePointer<Float>) {
        for i in 0..<Self.dropMost where drops[i].age < drops[i].life {
            let d = drops[i], t = d.age / d.life
            let x = Int(d.x.rounded()) - camera.x, y = Int(d.y.rounded()) - camera.y
            let level = t < 0.2 ? 6 : t < 0.5 ? 5 : t < 0.75 ? 4 : t < 0.9 ? 3 : 2
            if d.air > 0 {
                // A drop is two pixels tall while it moves, one where it hangs.
                let hang = abs(d.vy) < 26
                dot(f, x, y, Self.behind, Int(d.hue), level + (hang ? 1 : 0))
                if i % 3 == 0 { dot(f, x + 1, y, Self.behind, Int(d.hue), level) }
                if !hang { dot(f, x, y - (d.vy > 0 ? 1 : -1), Self.behind, min(Int(d.hue) + 1, 4), level - 2) }
            } else {
                dot(f, x, y, Self.behind, Int(d.hue), level)
                if t < 0.55 {
                    dot(f, x + 1, y, Self.behind, Int(d.hue), level - 1)
                    if i % 2 == 0 { dot(f, x, y + 1, Self.behind, Int(d.hue), level - 1); dot(f, x + 1, y + 1, Self.behind, min(Int(d.hue) + 1, 4), level - 2) }
                }
            }
        }
    }

    /// The bow: water light, one thin line the whole way with a leaf of sheet that opens and shuts
    /// under it, the hour's colors one after another from the flukes back. Its first part comes
    /// apart while the last is still being drawn: runs shorten around their droplets, as the wake's do.
    private func paintBow(_ f: UnsafeMutablePointer<Float>) {
        let gone = bowGone
        guard gone < bowCount else { return }
        for i in gone..<bowCount {
            let w = bow[i], back = bowCount - 1 - i, age = clock - w.born
            let t = max((age - 0.62) / 0.75, bowAge >= 0 ? 1 - Float(i - gone) / 26 : 0)
            if t > 0 {
                let at = i % Self.run, seed = 2 + Self.hash(i / Self.run, 61) % 4
                if abs(at - seed) > Int((1 - t) * 5.6 + 0.4) { continue }
            }
            let c = sin(Float(i) * 0.125 + 0.6 + age * 0.7)
            let open = min(Float(i) / 9, Float(back) / 7, 1) * (t > 0.35 ? 0.4 : 1)
            let n = 1 + Int((abs(c) * 2.9 * open).rounded())
            let hue = back < 7 ? 0 : back < 22 ? 1 : back < 40 ? 2 : back < 58 ? 3 : 4
            let level = back < 22 ? 6 : 5
            for m in stride(from: n - 1, through: 0, by: -1) {
                // The colors change a little later on each row, so none ends in a straight cut.
                let band = min((back + m * 3 < 7 ? 0 : back + m * 3 < 22 ? 1 : back + m * 3 < 40 ? 2 : back + m * 3 < 58 ? 3 : 4) + (m > 0 && c < 0 ? 1 : 0), 4)
                let x = Int((w.x - Float(camera.x) + w.nx * Float(m)).rounded()), y = Int((w.y - Float(camera.y) + w.ny * Float(m)).rounded())
                dot(f, x, y, Self.behind, m == 0 ? hue : band, m == 0 ? level : m == n - 1 && n > 2 ? level - 1 : level - 2)
                if m > 0 { dot(f, x, y + 1, Self.behind, band, level - 2, over: false) }
            }
        }
    }

    /// The surface: short glints, only near the dolphin where it breaks the water and near the pearl.
    private func paintSurface(_ f: UnsafeMutablePointer<Float>, _ surface: Int, _ s: Swimmer) {
        let nearBody = min(min(abs(s.beak.y - Float(surface)), abs(s.fluke.y - Float(surface))), abs(s.fin.y - Float(surface)))
        let bodyX = abs(s.beak.y - Float(surface)) < 14 ? s.beak.x - 8 : abs(s.fin.y - Float(surface)) < 12 ? s.fin.x : s.fluke.x
        let bodyLight = nearBody < 14 ? 1 - nearBody / 20 : 0
        let place = pearlPlace
        for row in 0..<4 {
            let cell = 13 + row * 3
            var i = (camera.x) / cell - 1
            let line = surface + row * 2
            while i * cell < camera.x + columns {
                defer { i += 1 }
                let h = Self.hash(i, 70 + row)
                if h % 5 == 0 { continue }
                let y = line + (h >> 11) % 3 / 2 + (h >> 4) % 2
                let x = i * cell + (h >> 3) % (cell - 4) - camera.x
                // Each opens and closes on its own slow count.
                let turn = (clock * (0.7 + Float(h >> 6 & 7) * 0.05) + Float(h >> 9) * 0.07).truncatingRemainder(dividingBy: 1)
                let open = turn < 0.12 ? 1 : turn < 0.24 ? 2 : turn < 0.56 ? 4 - row / 2 : turn < 0.68 ? 2 : turn < 0.80 ? 1 : 0
                if open == 0 { continue }
                let byBody = bodyLight * (1 - abs(Float(x) - bodyX) / 26)
                let byPearl = pearl == 3 ? min(pearlAge * 5, 1) * (1 - abs(Float(x) - place.x) / 24) : pearl == 2 && place.y > Float(surface) - 26 ? 0.6 * (1 - abs(Float(x) - place.x) / 20) : 0
                let most = max(byBody, byPearl)
                let level = Int(most * 6.2) - row / 2
                if level < 1 { continue }
                let warm = byPearl > byBody
                for m in 0..<open { dot(f, x - open / 2 + m, y, Self.behind, warm ? (level > 3 ? 7 : 8) : (level > 3 ? 1 : 3), min(level, 5) - (m == 0 || m == open - 1 ? 1 : 0), over: false) }
            }
        }
        for i in 0..<Self.ringMost where rings[i].age < 0.75 {
            let r = rings[i], out = 2 + r.age * 30 * (0.6 + 0.4 * r.strong)
            let level = Int((1 - r.age / 0.75) * 5 * min(r.strong, 1) + 0.9)
            if level < 1 { continue }
            let wide = r.strong < 0.8 ? 2 : r.age < 0.12 ? 2 : r.age < 0.45 ? 4 : 3
            // As it widens it comes down toward us, the way a round ripple lies on the water.
            for side in stride(from: -1, through: 1, by: 2) {
                let x = Int((r.x - Float(camera.x) + out * Float(side)).rounded())
                for m in 0..<wide { dot(f, x + m * side, surface + Int(out / 8) + (m > 1 ? 1 : 0), Self.behind, m == 0 ? 0 : 1, level - (m > 1 ? 1 : 0), over: false) }
            }
        }
    }

    /// The pearl: a round of gold with a white heart, a dim breath of light round it, and afloat the
    /// broken path of its light on the water.
    private func paintPearl(_ f: UnsafeMutablePointer<Float>, _ surface: Int) {
        let p = pearlPlace
        // It bobs a pixel, slowly, once it is afloat.
        let bob = pearl == 3 && pearlAge > 1.0 ? Int((sin((pearlAge - 1.0) * 1.9) * 0.99).rounded()) : 0
        let x = Int(p.x.rounded()), y = Int(p.y.rounded()) + bob - (pearl == 3 ? 1 : 0)
        // In its shell it wakes as the click reaches it.
        let wake = pearl == 1 ? found : 9
        let level = wake < 0 ? 0 : wake < 0.05 ? 1 : wake < 0.12 ? 2 : 3
        if level == 0 { return }
        let layer = Self.front
        let breath = pearl == 3 ? (sin(pearlAge * 2.2 + 1) > 0 ? 1 : 0) : 0
        for j in -4...4 {
            for i in -4...4 {
                let r2 = i * i + j * j
                if r2 <= 1 || (abs(i) <= 1 && abs(j) <= 1) {
                    dot(f, x + i, y + j, layer, i + j > 1 || level == 1 ? 7 : 0, level == 1 ? 4 : level == 2 ? 6 : i + j > 1 ? 6 : 7)
                } else if r2 <= 5 {
                    if level > 1 { dot(f, x + i, y + j, layer, i + j >= 2 ? 8 : 7, level == 2 ? 4 : i + j >= 2 ? 4 : i + j <= -2 ? 6 : 5) }
                } else if r2 <= 10 + breath * 3 && level > 2 {
                    dot(f, x + i, y + j, Self.behind, 8, 1, over: false)
                }
            }
        }
        if pearl == 3 {
            let t = pearlAge
            for row in 0..<5 {
                if t < 0.05 + Float(row) * 0.05 { break }
                let yy = surface + 2 + row * 2
                let wide = [5, 3, 4, 2, 2][row], sway = Int((sin(clock * 1.7 + Float(row) * 1.9) * 1.2).rounded())
                for m in 0..<wide { dot(f, x - wide / 2 + m + sway, yy, Self.behind, row < 2 ? 7 : 8, [5, 4, 4, 3, 2][row] - (m == 0 || m == wide - 1 ? 1 : 0), over: false) }
            }
        }
    }

    // MARK: The field

    /// Writes its own part of the field.
    func write(_ f: UnsafeMutablePointer<Float>) {
        let cx = Float(camera.x), cy = Float(camera.y)
        let surface = Self.sea - cy, p = pearlPlace
        f[0] = Self.speed
        f[1] = surface > 20 ? surface : 999
        f[2] = p.x.rounded(); f[3] = p.y.rounded()
        f[4] = pearl == 0 ? 0 : pearl == 1 ? (found > 0.12 ? 1 : 0) : 3
        f[5] = heard
        f[6] = last.beak.x.rounded(); f[7] = clicked ? 1 : 0
        for i in 0..<Self.clickMost {
            let c = clicks[i], o = Self.clicksAt + i * 8
            f[o] = c.x - cx; f[o + 1] = c.y - cy; f[o + 2] = c.r
            f[o + 3] = c.ax; f[o + 4] = c.ay
            f[o + 5] = Float(c.number); f[o + 6] = Float(c.power); f[o + 7] = Float(c.kind)
        }
        for i in 0..<Self.pieceMost {
            let o = Self.piecesAt + i * 4
            var t = shown[i]
            // The pearl's shell takes the last slot; it stays under water, and goes with the dark.
            var holds: Float = 0
            if i == Self.pieceMost - 1 && pearl > 0 {
                holds = 2
                let k = Self.things.count - 1
                t = Thing(kind: Int32(k), x: Int32(pearlHome.x) - 13, y: Int32(pearlHome.y) - 10, flip: 0)
            }
            if t.kind < 0 { f[o] = 0; continue }
            let k = Self.things[Int(t.kind)]
            f[o] = Float(k[0] + 1); f[o + 1] = Float(Int(t.x) - camera.x); f[o + 2] = Float(Int(t.y) - camera.y)
            f[o + 3] = Float(t.flip) + holds + Float(k[1]) * 4
        }
    }
    private var pearlHome: SIMD2<Float> { if pearl == 1 { home = pearlAt }; return home }
    private var home = SIMD2<Float>(0, 0)

    /// The still for Reduce Motion: the pearl afloat in front of it, the water quiet.
    func settle(look: SIMD2<Double>, pearl x: Float) {
        camera = SIMD2(Int(look.x), Int(look.y))
        clock = 3
        heard = 0
        float(at: x)
        pearlAge = 1
        for i in 0..<Self.ringMost { rings[i].age = 9 }
    }
}
