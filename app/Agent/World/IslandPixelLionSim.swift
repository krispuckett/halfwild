import Foundation
import simd

/// Pixel lion's simulation: a big male lion running over open grassland at night while the agent
/// works, for the joy of it. His mane is the only light. It streams back in long locks, and at
/// its trailing edge it comes apart into single pixels that lift, drift and go out behind him.
/// Every step is one large easy thing: the mane flares and lets a cloud go, he makes a long high
/// bound, he turns his head to look, he clears a fallen trunk. The answer brings him down to a
/// walk and a stop; he sits, everything afloat comes to hang round him and glows together once,
/// and he looks out one way and then the other. Everything here is in art pixels (four of a 3x
/// screen's), the frame's top left at 0, so what the shader draws stays on one grid.
///
/// He is drawn in three layers, body, mane and head, each with its own run of frames (IslandPixelLion.metal,
/// ln_frames). The ground moves only when the body's drawing does, by as much as the planted paws
/// go back in it (`advance`), so no paw slides. When no paw is down the ground may go as far as it
/// likes: that is how he covers more of it the longer the agent thinks. His stride opens out, and
/// its beat stays unhurried.
///
/// The field:
///   0      1 once made
///   1-3    the frames of the body, the mane and the head
///   4, 5   the ground under his middle, art pixels, whole
///   6, 7   the grid's columns and rows
///   8      the art pixel, points
///   9      how lit he is, 0 to 1: up as he comes in
///   10, 11 the middle of his skull, where the mane and the head go
///   12-25  the light's own (PixelLionLight.write)
///   26...  the grid, row by row from the top (PixelLionLight.paint)
final class IslandPixelLionSim: TalkSimulation {
    static let rate: Double = 120

    /// One art pixel, points: four pixels of a 3x screen, which every phone with an island has.
    static let art: Float = 4.0 / 3.0
    static let lightAt = 12
    static let gridAt = lightAt + PixelLionLight.size

    // BEGIN POINTS
    /// The lion's frames by name, the first of each run. Mane and head count from their own start.
    enum Body {
        static let run = 0, leap = 24, vault = 45, stopA = 59, stopB = 82, sit = 104, rest = 122, flick = 125
    }
    enum Mane {
        static let run = 0, leap = 24, flare = 45, stopA = 68, stopB = 91, sit = 113, ahead = 126, lift = 134
        static let turn = 135, part = 136, three = 137, near = 145, us = 146, past = 154, back = 155
    }
    enum Head {
        static let run = 0, runHalf = 1, runShut = 2, high = 3, highHalf = 4, highShut = 5, e = 6, t = 7
        static let tq = 8, q = 9, qHalf = 10, qShut = 11, qr = 12, qrHalf = 13, qrShut = 14, qf = 15
        static let f = 16, fHalf = 17, fShut = 18, fl = 19, ql = 20, qlHalf = 21, qlShut = 22
    }
    /// Where the manes and the heads start in the shader's list.
    static let manes = 130, heads = 293
    /// Ground pixels that pass under the lion as each body frame comes in: move the world by this and no paw slides.
    static let advance: [Int8] = [
        4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,4,
        3,3,3,3,3,3,3,3,5,5,5,5,5,5,5,5,5,5,5,5,5,3,3,5,
        5,5,5,5,5,5,5,5,5,5,5,4,4,4,4,3,3,3,3,3,3,2,2,2,
        2,2,1,1,1,1,1,0,0,0,4,4,4,4,4,4,3,3,3,3,2,2,2,2,
        2,1,1,1,1,1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
        0,0,0,0,0,0,0,0,0,0,
    ]
    /// Where the skull's middle sits, from the ground under the lion's middle (art pixels, y down; the paws' last row is -1). Mane and head both stand here.
    static let neck: [Int8] = [
        20,-24,20,-24,20,-24,20,-24,21,-24,21,-24,21,-25,22,-25,22,-25,22,-25,23,-25,23,-25,23,-24,23,-24,22,-24,22,-24,
        22,-24,21,-23,21,-23,21,-23,20,-23,20,-23,20,-23,20,-23,20,-22,20,-20,20,-20,20,-21,20,-22,21,-24,22,-25,22,-26,
        23,-27,23,-28,23,-28,23,-28,23,-28,23,-27,23,-27,23,-27,23,-26,23,-26,23,-25,23,-25,23,-25,21,-26,22,-27,22,-28,
        22,-28,23,-28,23,-28,23,-28,23,-27,23,-27,23,-26,23,-25,23,-24,22,-24,22,-24,22,-24,22,-24,22,-24,22,-24,21,-24,
        21,-23,20,-23,20,-24,20,-24,19,-24,19,-24,19,-24,18,-25,18,-25,17,-25,17,-25,17,-25,16,-25,16,-25,16,-25,16,-25,
        16,-25,15,-26,20,-24,20,-24,20,-24,20,-24,21,-24,21,-24,21,-24,21,-24,21,-24,21,-24,20,-24,20,-24,19,-24,19,-24,
        18,-24,17,-24,17,-24,16,-25,16,-25,16,-25,16,-25,15,-26,15,-26,15,-26,15,-26,14,-26,13,-27,13,-27,12,-27,11,-27,
        11,-28,10,-28,10,-28,9,-28,9,-29,9,-29,9,-29,9,-28,9,-28,9,-28,9,-28,9,-28,9,-28,9,-28,9,-28,9,-28,
        9,-28,9,-28,
    ]
    /// Sixteen locks' tips for every mane frame, from the skull, the furthest streaming first: pixels leave here.
    static let locks: [Int8] = [
        -36,-6,-33,-9,-27,-9,-25,-10,-22,-3,-24,-7,-22,3,-19,-8,-16,3,-18,-4,-17,7,-15,-9,-13,0,-16,1,-11,6,-10,9,
        -36,-6,-33,-9,-28,-9,-25,-9,-23,-2,-24,-6,-22,3,-19,-8,-16,3,-18,-3,-17,7,-16,-9,-13,1,-16,2,-11,7,-11,10,
        -37,-5,-34,-8,-28,-8,-26,-9,-24,-2,-25,-5,-23,3,-19,-7,-16,4,-18,-3,-17,7,-16,-8,-13,1,-16,3,-11,7,-11,10,
        -37,-4,-35,-7,-28,-7,-27,-8,-26,-1,-25,-4,-24,4,-19,-7,-18,5,-18,-2,-17,8,-16,-8,-14,2,-16,3,-11,8,-11,10,
        -38,-2,-35,-6,-28,-7,-28,-8,-28,1,-26,-2,-26,5,-19,-6,-19,6,-18,-1,-19,8,-16,-7,-16,3,-16,4,-12,9,-11,11,
        -38,0,-36,-5,-28,-6,-28,-7,-29,2,-26,-1,-28,6,-19,-6,-21,7,-18,-1,-20,9,-16,-7,-18,4,-16,4,-13,10,-12,12,
        -39,1,-36,-3,-28,-5,-28,-6,-30,3,-26,0,-29,7,-19,-5,-22,7,-18,0,-21,10,-16,-6,-19,5,-16,5,-14,11,-13,13,
        -39,3,-36,-2,-28,-4,-28,-5,-31,4,-26,1,-29,8,-19,-5,-23,8,-18,0,-22,11,-16,-6,-20,6,-16,5,-15,11,-14,13,
        -38,4,-36,-1,-28,-4,-28,-5,-31,5,-26,1,-29,8,-19,-5,-23,9,-18,0,-22,12,-16,-6,-20,6,-16,5,-15,12,-14,14,
        -38,4,-35,-1,-28,-4,-28,-5,-31,5,-26,1,-29,9,-19,-5,-23,9,-18,0,-22,12,-16,-6,-20,6,-16,5,-15,12,-14,14,
        -38,4,-35,-2,-28,-5,-28,-5,-31,5,-26,1,-29,9,-19,-5,-23,9,-18,0,-21,12,-16,-6,-20,6,-16,5,-15,12,-14,14,
        -38,4,-35,-2,-28,-5,-28,-6,-31,4,-26,0,-29,9,-19,-6,-23,8,-18,-1,-21,12,-16,-6,-20,5,-16,4,-15,12,-14,14,
        -38,4,-35,-3,-28,-6,-28,-7,-31,4,-26,-1,-29,9,-19,-6,-23,8,-18,-2,-21,12,-16,-7,-20,5,-16,4,-15,11,-14,14,
        -38,3,-35,-4,-28,-7,-28,-7,-31,3,-26,-2,-29,9,-19,-7,-23,7,-18,-2,-22,12,-16,-7,-20,4,-16,3,-16,11,-14,14,
        -38,2,-35,-5,-28,-8,-28,-8,-31,1,-27,-3,-29,8,-19,-8,-23,7,-18,-3,-22,11,-16,-8,-21,3,-16,2,-16,10,-15,14,
        -38,1,-35,-7,-28,-9,-28,-9,-31,0,-27,-4,-30,7,-19,-8,-23,6,-18,-4,-22,11,-16,-8,-21,2,-16,2,-16,10,-15,13,
        -38,-1,-35,-8,-27,-9,-27,-9,-30,-1,-26,-6,-29,6,-18,-9,-22,5,-18,-5,-21,10,-16,-9,-20,1,-16,1,-15,9,-14,12,
        -37,-3,-34,-9,-27,-9,-26,-10,-28,-3,-25,-7,-27,4,-18,-9,-21,3,-18,-5,-20,8,-15,-9,-18,0,-16,1,-13,8,-12,11,
        -37,-5,-33,-9,-27,-9,-25,-10,-26,-4,-25,-8,-25,3,-18,-9,-19,2,-18,-5,-18,7,-15,-9,-16,0,-16,0,-12,7,-11,10,
        -36,-6,-33,-10,-27,-10,-25,-10,-24,-5,-24,-8,-23,2,-18,-9,-17,2,-18,-6,-17,6,-15,-9,-14,-1,-16,0,-11,6,-11,9,
        -36,-7,-32,-10,-27,-10,-24,-10,-23,-5,-23,-8,-22,2,-18,-9,-16,2,-18,-6,-17,6,-15,-9,-13,-1,-16,0,-10,6,-10,9,
        -36,-7,-32,-10,-27,-10,-24,-10,-22,-5,-23,-8,-22,1,-18,-9,-16,2,-18,-6,-17,6,-15,-9,-13,-1,-16,0,-10,6,-10,9,
        -36,-7,-32,-10,-27,-10,-24,-10,-22,-4,-23,-8,-22,2,-18,-9,-16,2,-18,-5,-17,6,-15,-9,-13,-1,-16,0,-10,6,-10,9,
        -36,-7,-32,-9,-27,-9,-25,-10,-22,-4,-24,-8,-22,2,-18,-9,-16,2,-18,-5,-17,6,-15,-9,-13,0,-16,1,-10,6,-10,9,
        -37,-6,-34,-9,-28,-9,-26,-9,-24,-2,-25,-6,-23,3,-19,-8,-17,4,-18,-4,-17,7,-16,-9,-13,1,-16,2,-11,7,-11,10,
        -38,-4,-35,-8,-29,-9,-27,-9,-27,-1,-26,-5,-25,4,-19,-8,-18,4,-19,-3,-18,8,-16,-8,-15,2,-16,2,-11,8,-11,11,
        -39,-3,-36,-8,-29,-8,-28,-9,-29,0,-27,-4,-27,5,-20,-7,-20,5,-19,-2,-19,9,-17,-8,-17,3,-16,3,-12,8,-11,11,
        -40,-2,-37,-7,-29,-7,-29,-8,-30,0,-28,-3,-29,5,-20,-7,-22,6,-19,-2,-21,9,-17,-8,-19,3,-16,3,-14,9,-13,11,
        -40,-2,-38,-6,-30,-7,-30,-7,-32,1,-28,-2,-30,5,-20,-6,-23,6,-19,-1,-22,9,-17,-7,-20,4,-17,4,-15,10,-14,12,
        -41,-1,-38,-5,-30,-6,-31,-7,-34,2,-29,-1,-32,6,-21,-6,-25,7,-19,-1,-24,10,-17,-7,-22,5,-17,4,-17,11,-16,13,
        -41,0,-38,-4,-30,-6,-31,-6,-34,2,-29,0,-31,6,-21,-6,-25,7,-19,0,-23,10,-18,-7,-22,5,-17,5,-17,11,-16,13,
        -41,0,-38,-4,-30,-5,-31,-6,-33,3,-29,0,-31,6,-21,-5,-24,8,-19,0,-23,10,-18,-6,-22,6,-17,5,-17,11,-15,13,
        -41,0,-38,-4,-30,-5,-31,-6,-33,3,-29,1,-31,6,-21,-5,-24,8,-19,0,-23,10,-18,-6,-22,6,-17,5,-16,11,-15,13,
        -41,0,-38,-4,-31,-5,-31,-6,-33,3,-29,0,-31,6,-21,-5,-24,8,-19,0,-23,10,-18,-6,-22,6,-17,5,-16,11,-15,13,
        -41,0,-38,-4,-31,-5,-31,-6,-33,3,-29,0,-31,6,-21,-5,-24,7,-19,0,-23,10,-18,-6,-22,5,-17,5,-16,11,-15,13,
        -41,0,-38,-5,-31,-6,-31,-7,-33,2,-29,-1,-31,6,-21,-6,-24,7,-19,-1,-23,10,-18,-7,-22,5,-17,5,-17,11,-15,13,
        -40,-1,-38,-5,-30,-6,-31,-7,-33,2,-29,-1,-31,6,-21,-6,-24,7,-19,-1,-23,10,-18,-7,-22,4,-17,4,-17,11,-15,13,
        -40,-1,-38,-6,-30,-7,-31,-7,-33,1,-28,-2,-31,6,-21,-7,-24,7,-19,-2,-23,10,-18,-7,-22,4,-17,4,-17,10,-15,13,
        -40,0,-38,-5,-30,-7,-30,-7,-33,2,-28,-2,-31,6,-20,-7,-24,7,-19,-2,-23,10,-17,-7,-22,4,-17,4,-17,11,-15,13,
        -40,1,-38,-5,-30,-7,-30,-7,-33,2,-28,-2,-30,7,-20,-7,-24,7,-19,-2,-23,10,-17,-7,-21,4,-17,4,-16,11,-15,13,
        -40,1,-37,-5,-30,-7,-30,-7,-33,2,-28,-1,-30,7,-20,-7,-24,7,-19,-2,-22,11,-17,-7,-21,4,-17,4,-16,11,-15,14,
        -39,2,-37,-4,-29,-6,-29,-7,-32,3,-28,-1,-30,8,-20,-7,-24,8,-19,-2,-22,11,-17,-7,-21,5,-16,4,-16,11,-15,14,
        -39,3,-36,-4,-29,-6,-29,-7,-32,3,-27,-1,-30,8,-20,-7,-23,8,-19,-2,-22,11,-17,-7,-21,5,-16,4,-16,11,-15,14,
        -38,3,-36,-3,-29,-6,-29,-7,-31,3,-27,-1,-29,8,-19,-7,-23,8,-18,-2,-22,12,-16,-7,-21,5,-16,4,-16,11,-14,14,
        -38,4,-36,-3,-28,-6,-28,-7,-31,3,-27,-1,-29,9,-19,-6,-23,8,-18,-1,-22,12,-16,-7,-20,5,-16,4,-16,11,-14,14,
        -39,2,-37,-3,-29,-5,-29,-6,-31,4,-27,1,-30,7,-20,-5,-23,8,-18,0,-22,11,-17,-6,-20,6,-16,5,-15,11,-14,13,
        -40,3,-37,-2,-29,-5,-30,-6,-32,4,-27,1,-30,8,-20,-5,-23,9,-19,0,-22,12,-17,-6,-21,6,-16,6,-16,12,-14,14,
        -40,3,-38,-3,-30,-5,-30,-6,-33,5,-28,1,-30,9,-20,-6,-24,10,-19,0,-22,13,-17,-7,-21,7,-16,6,-16,13,-14,15,
        -42,3,-39,-4,-31,-6,-31,-8,-34,5,-30,0,-31,10,-21,-7,-24,10,-20,-1,-22,14,-18,-8,-22,7,-17,6,-16,14,-14,17,
        -44,2,-41,-7,-33,-8,-33,-9,-36,4,-31,-1,-32,11,-22,-9,-25,11,-21,-2,-23,16,-19,-9,-23,7,-18,6,-16,16,-14,18,
        -45,1,-42,-9,-34,-9,-33,-10,-38,3,-33,-4,-33,12,-22,-10,-26,12,-22,-3,-23,17,-19,-9,-25,7,-19,6,-16,17,-13,20,
        -47,-1,-43,-10,-34,-10,-32,-10,-39,2,-34,-6,-35,12,-21,-10,-27,12,-22,-5,-23,18,-18,-10,-26,6,-20,6,-16,18,-13,21,
        -47,-3,-42,-10,-33,-10,-31,-10,-40,0,-34,-7,-35,12,-20,-10,-28,11,-22,-6,-24,18,-17,-10,-26,5,-20,5,-17,18,-13,21,
        -47,-4,-41,-10,-32,-10,-30,-10,-39,-2,-33,-8,-36,10,-19,-10,-29,10,-22,-7,-25,17,-17,-10,-26,4,-20,4,-18,16,-14,20,
        -46,-6,-40,-10,-31,-10,-29,-10,-39,-4,-32,-9,-36,9,-19,-10,-29,8,-21,-8,-26,16,-16,-10,-26,2,-20,2,-19,15,-15,19,
        -45,-7,-39,-10,-30,-10,-28,-10,-38,-5,-31,-9,-35,7,-18,-10,-28,6,-21,-8,-26,14,-16,-10,-25,1,-20,1,-19,13,-16,17,
        -44,-8,-38,-10,-29,-10,-28,-10,-36,-6,-30,-9,-34,5,-18,-10,-27,4,-20,-8,-25,12,-15,-10,-24,-1,-19,1,-18,11,-16,15,
        -42,-9,-37,-10,-29,-10,-27,-10,-34,-7,-29,-9,-32,3,-18,-10,-25,3,-20,-8,-24,10,-15,-10,-22,-1,-19,0,-16,9,-15,13,
        -41,-9,-36,-10,-29,-10,-26,-10,-31,-7,-28,-9,-30,2,-18,-10,-23,2,-19,-8,-22,8,-15,-10,-19,-1,-18,0,-14,8,-13,12,
        -40,-9,-35,-10,-28,-10,-26,-10,-29,-7,-27,-9,-28,1,-18,-10,-21,2,-19,-7,-20,7,-15,-10,-17,-1,-18,0,-13,7,-12,11,
        -39,-9,-35,-10,-28,-10,-26,-10,-28,-6,-26,-9,-26,1,-19,-10,-19,2,-19,-6,-19,7,-16,-10,-16,-1,-17,1,-12,7,-12,10,
        -38,-8,-34,-10,-29,-10,-26,-10,-27,-5,-26,-8,-25,2,-19,-9,-18,3,-19,-6,-18,7,-16,-10,-15,0,-17,1,-12,7,-11,10,
        -38,-8,-35,-10,-29,-10,-27,-10,-26,-4,-26,-8,-24,2,-19,-9,-18,3,-19,-5,-18,7,-16,-9,-14,0,-17,2,-11,7,-11,10,
        -38,-7,-35,-9,-29,-9,-27,-10,-26,-3,-26,-7,-24,3,-20,-9,-17,3,-19,-4,-18,7,-16,-9,-14,1,-17,2,-11,7,-11,10,
        -38,-6,-35,-9,-29,-9,-27,-9,-26,-2,-26,-6,-24,3,-20,-8,-18,4,-19,-3,-18,7,-17,-9,-14,1,-17,3,-11,8,-11,10,
        -38,-5,-36,-8,-29,-8,-28,-9,-27,-1,-26,-4,-25,4,-20,-7,-19,5,-19,-2,-18,8,-17,-8,-16,2,-16,4,-11,8,-11,11,
        -39,-3,-36,-7,-29,-7,-28,-8,-28,0,-27,-3,-27,4,-20,-6,-20,5,-19,-1,-19,8,-17,-7,-17,3,-16,4,-12,9,-11,11,
        -39,-1,-36,-5,-29,-6,-28,-7,-29,1,-27,-1,-28,5,-20,-6,-21,6,-18,-1,-20,9,-17,-7,-18,4,-16,5,-13,10,-12,12,
        -38,3,-35,-4,-28,-7,-28,-7,-31,3,-26,-2,-29,9,-19,-7,-23,7,-18,-2,-22,12,-16,-7,-20,4,-16,3,-16,11,-14,14,
        -38,2,-35,-5,-28,-8,-28,-8,-31,1,-27,-3,-29,8,-19,-8,-23,7,-18,-3,-22,11,-16,-8,-21,3,-16,2,-16,10,-15,14,
        -38,1,-35,-7,-28,-9,-28,-9,-32,0,-27,-4,-30,7,-19,-8,-23,6,-18,-4,-22,11,-16,-8,-21,2,-16,2,-16,10,-15,13,
        -38,0,-35,-8,-27,-9,-28,-9,-32,-1,-26,-5,-30,6,-18,-9,-24,5,-18,-5,-23,10,-15,-9,-21,1,-16,1,-16,9,-15,13,
        -38,-2,-35,-8,-27,-9,-27,-9,-31,-2,-26,-6,-30,5,-18,-9,-24,4,-18,-5,-23,9,-15,-9,-21,1,-16,1,-16,9,-15,12,
        -38,-2,-35,-9,-27,-9,-27,-9,-31,-3,-26,-6,-30,5,-18,-9,-23,4,-18,-5,-23,9,-15,-9,-20,1,-16,1,-16,8,-15,12,
        -38,-3,-34,-9,-27,-9,-27,-9,-31,-3,-26,-6,-30,5,-18,-9,-23,4,-18,-5,-22,9,-15,-9,-20,1,-16,1,-16,9,-15,12,
        -38,-2,-34,-8,-27,-9,-27,-9,-31,-2,-26,-5,-29,5,-18,-9,-23,5,-18,-4,-22,10,-15,-9,-20,2,-16,1,-16,9,-15,12,
        -37,-1,-34,-7,-27,-8,-27,-9,-31,0,-26,-4,-29,6,-18,-8,-23,6,-18,-3,-22,10,-15,-8,-20,3,-16,2,-16,10,-15,13,
        -37,1,-34,-5,-27,-7,-27,-8,-30,2,-26,-2,-29,8,-18,-7,-22,7,-17,-2,-21,11,-15,-8,-20,4,-15,4,-15,11,-14,14,
        -36,4,-34,-3,-26,-6,-27,-6,-30,4,-25,0,-28,9,-18,-6,-22,9,-17,-1,-21,13,-15,-7,-19,6,-15,5,-14,12,-13,15,
        -35,6,-33,0,-26,-4,-26,-4,-28,6,-24,3,-27,11,-18,-5,-21,10,-17,1,-20,14,-15,-6,-18,8,-14,6,-14,13,-13,15,
        -34,8,-31,2,-25,-2,-25,-2,-27,8,-23,4,-26,12,-17,-3,-19,12,-16,2,-19,14,-14,-5,-17,9,-13,7,-13,14,-12,16,
        -32,9,-30,4,-24,0,-24,0,-26,9,-22,6,-24,13,-16,-2,-18,12,-15,3,-18,15,-14,-4,-16,9,-13,7,-12,14,-11,16,
        -31,10,-29,4,-23,0,-23,0,-25,10,-21,6,-23,13,-16,-2,-17,13,-15,3,-17,15,-13,-3,-15,10,-12,8,-11,15,-10,16,
        -30,10,-29,4,-23,0,-23,0,-24,10,-20,6,-23,13,-16,-2,-17,13,-15,3,-16,15,-13,-3,-15,10,-12,7,-11,15,-10,17,
        -30,9,-28,3,-23,-1,-23,-1,-24,9,-20,5,-22,13,-16,-3,-17,12,-15,2,-16,15,-13,-4,-15,9,-12,7,-11,14,-10,16,
        -30,9,-28,3,-23,-2,-23,-2,-24,9,-20,5,-22,13,-16,-4,-17,12,-15,2,-16,15,-13,-5,-15,9,-12,7,-11,14,-10,16,
        -30,8,-28,2,-23,-3,-23,-3,-24,8,-21,4,-22,13,-16,-4,-17,12,-15,1,-16,15,-13,-5,-15,9,-13,6,-11,14,-10,16,
        -30,8,-28,2,-23,-3,-22,-3,-24,8,-20,4,-22,13,-16,-4,-17,12,-15,1,-16,15,-13,-5,-15,9,-13,6,-11,14,-10,16,
        -29,9,-28,3,-23,-2,-22,-2,-23,9,-20,4,-22,13,-16,-4,-17,12,-15,1,-16,16,-13,-5,-15,9,-12,6,-11,14,-10,17,
        -29,10,-27,4,-23,-2,-22,-1,-23,10,-20,5,-21,14,-16,-3,-16,13,-15,2,-15,16,-13,-4,-14,9,-12,7,-10,15,-9,17,
        -28,11,-27,4,-22,-1,-22,-1,-23,10,-19,5,-21,15,-15,-3,-16,13,-15,2,-15,16,-13,-4,-14,10,-12,7,-10,15,-9,17,
        -37,-6,-33,-9,-28,-9,-26,-9,-24,-2,-25,-6,-23,3,-19,-8,-16,3,-18,-4,-17,7,-16,-9,-13,1,-16,2,-11,7,-11,10,
        -37,-5,-34,-8,-28,-8,-27,-9,-26,-2,-25,-5,-24,4,-19,-8,-18,4,-18,-3,-17,8,-16,-8,-15,2,-16,3,-11,8,-11,10,
        -38,-3,-35,-7,-28,-8,-27,-8,-27,0,-26,-4,-26,4,-19,-7,-19,5,-18,-2,-19,8,-16,-8,-16,3,-16,3,-12,8,-11,11,
        -38,-2,-36,-6,-28,-7,-28,-8,-29,1,-26,-2,-27,5,-19,-6,-21,6,-18,-1,-20,9,-16,-7,-18,4,-16,4,-13,9,-12,11,
        -39,0,-36,-5,-28,-6,-28,-7,-30,2,-27,-1,-29,6,-19,-6,-22,7,-18,-1,-21,10,-16,-7,-19,5,-16,4,-14,10,-14,12,
        -39,2,-36,-3,-28,-5,-28,-5,-31,4,-27,1,-30,8,-19,-5,-23,9,-18,0,-22,11,-16,-6,-20,6,-15,5,-16,12,-15,14,
        -38,4,-35,-1,-27,-4,-28,-4,-31,5,-26,2,-29,9,-19,-5,-22,9,-18,1,-22,12,-16,-6,-20,7,-15,5,-15,12,-14,14,
        -37,6,-34,1,-27,-2,-27,-3,-30,7,-25,3,-28,10,-18,-4,-22,10,-17,1,-21,13,-15,-5,-19,8,-15,6,-14,13,-14,15,
        -36,8,-33,2,-26,-1,-26,-2,-29,8,-24,4,-27,12,-18,-3,-21,11,-17,2,-20,14,-15,-4,-18,8,-14,7,-14,14,-13,16,
        -35,9,-32,4,-25,0,-25,-1,-28,9,-23,5,-26,13,-17,-3,-20,12,-16,2,-19,15,-14,-4,-17,9,-13,7,-13,14,-12,16,
        -33,11,-31,5,-24,0,-24,0,-26,10,-22,6,-25,14,-17,-2,-19,12,-16,3,-18,15,-14,-3,-17,9,-13,7,-12,14,-11,17,
        -32,12,-30,5,-23,1,-24,1,-26,11,-22,6,-24,14,-16,-2,-18,13,-15,3,-18,16,-13,-3,-16,10,-12,7,-11,15,-11,17,
        -31,12,-29,6,-23,1,-23,1,-25,11,-21,6,-23,15,-16,-2,-18,13,-15,3,-17,16,-13,-3,-15,10,-12,7,-11,15,-10,17,
        -30,12,-28,5,-22,0,-23,0,-24,11,-21,6,-23,14,-16,-2,-17,13,-15,3,-16,16,-13,-3,-15,10,-12,7,-11,15,-10,17,
        -30,10,-28,4,-23,-1,-23,-1,-24,10,-21,5,-22,14,-16,-3,-17,12,-15,2,-16,15,-13,-4,-15,9,-12,7,-11,14,-10,16,
        -30,9,-29,2,-23,-2,-23,-3,-24,8,-21,4,-23,13,-16,-4,-17,12,-15,1,-16,15,-13,-5,-16,8,-13,6,-11,14,-10,16,
        -30,7,-29,0,-24,-4,-23,-4,-25,7,-21,2,-23,12,-16,-5,-18,11,-15,0,-17,14,-13,-6,-16,7,-13,6,-11,13,-10,16,
        -30,6,-29,-1,-24,-5,-23,-5,-25,6,-21,1,-23,11,-16,-6,-18,10,-16,0,-17,14,-13,-6,-16,7,-13,5,-12,13,-11,16,
        -30,6,-28,-2,-24,-6,-23,-6,-25,6,-21,1,-23,11,-16,-6,-18,10,-16,-1,-17,14,-13,-7,-16,7,-13,5,-12,13,-11,16,
        -30,6,-28,-1,-24,-5,-23,-5,-25,6,-21,1,-23,11,-16,-6,-18,10,-16,0,-16,14,-13,-7,-16,7,-13,5,-12,13,-10,16,
        -30,7,-28,0,-24,-5,-23,-5,-24,7,-21,2,-22,12,-16,-5,-17,11,-15,0,-16,15,-13,-6,-16,7,-13,5,-11,13,-10,16,
        -30,8,-28,1,-23,-4,-23,-4,-24,8,-21,3,-22,13,-16,-5,-17,11,-15,0,-16,15,-13,-6,-15,8,-13,6,-11,14,-10,16,
        -29,10,-28,2,-23,-3,-22,-3,-24,9,-20,4,-22,14,-16,-5,-17,12,-15,1,-16,16,-13,-5,-15,8,-13,6,-11,14,-10,17,
        -29,9,-28,1,-24,-4,-23,-4,-24,8,-21,3,-22,13,-16,-5,-17,12,-15,0,-16,15,-13,-6,-15,8,-13,6,-11,14,-10,17,
        -30,9,-29,1,-24,-4,-23,-4,-24,8,-21,3,-22,13,-16,-5,-17,12,-16,0,-16,15,-13,-6,-16,8,-13,5,-11,14,-10,16,
        -30,9,-29,1,-24,-4,-23,-4,-25,8,-21,3,-23,13,-17,-5,-18,12,-16,0,-16,16,-14,-6,-16,8,-13,6,-11,14,-10,17,
        -30,10,-29,3,-24,-3,-24,-2,-25,9,-21,4,-22,14,-17,-4,-17,12,-16,1,-16,16,-14,-5,-16,9,-13,6,-11,14,-10,17,
        -30,12,-29,5,-24,-1,-23,-1,-24,11,-21,6,-22,15,-17,-3,-17,13,-16,2,-16,17,-14,-4,-15,10,-13,7,-11,15,-10,17,
        -29,13,-28,6,-24,0,-23,1,-24,12,-20,7,-21,16,-16,-2,-16,14,-15,3,-15,17,-13,-3,-15,11,-13,7,-10,16,-9,18,
        -29,14,-28,7,-23,1,-23,2,-23,13,-20,8,-21,17,-16,-1,-16,15,-15,3,-15,18,-13,-3,-15,11,-12,8,-10,16,-9,18,
        -29,13,-28,7,-24,1,-23,1,-23,12,-20,7,-21,16,-16,-2,-16,15,-15,3,-15,17,-13,-3,-15,11,-12,8,-10,16,-9,18,
        -30,12,-29,6,-24,0,-23,0,-24,11,-21,7,-22,16,-17,-2,-17,14,-15,3,-16,17,-14,-4,-15,11,-13,7,-11,15,-10,18,
        -30,12,-29,5,-24,-1,-24,0,-24,11,-21,6,-22,15,-17,-3,-17,14,-16,2,-16,17,-14,-4,-15,10,-13,7,-11,15,-10,17,
        -30,12,-29,5,-24,0,-23,0,-24,11,-21,6,-22,15,-17,-2,-17,14,-16,2,-16,17,-14,-4,-15,10,-13,7,-11,15,-10,18,
        -30,13,-28,6,-24,0,-23,1,-24,12,-21,7,-22,16,-16,-2,-17,14,-15,3,-15,17,-14,-3,-15,11,-13,7,-10,16,-10,18,
        -29,14,-27,8,-23,1,-22,2,-23,13,-20,8,-21,17,-16,-1,-16,15,-15,3,-15,18,-13,-3,-14,11,-12,8,-10,16,-9,18,
        -29,14,-28,7,-23,1,-23,2,-23,13,-20,8,-21,17,-16,-2,-16,15,-15,3,-15,18,-13,-3,-15,11,-12,8,-10,16,-9,18,
        -29,14,-28,6,-24,0,-23,1,-23,12,-21,7,-21,17,-16,-2,-16,14,-15,3,-15,18,-14,-3,-15,11,-13,7,-10,16,-9,18,
        -29,13,-28,6,-24,-1,-23,0,-24,11,-21,6,-22,16,-17,-3,-17,14,-16,2,-15,17,-14,-4,-15,10,-13,7,-11,15,-10,18,
        -30,12,-29,5,-24,-1,-23,0,-24,11,-21,6,-22,16,-17,-3,-17,14,-16,2,-16,17,-14,-4,-15,10,-13,7,-11,15,-10,18,
        -30,12,-29,6,-24,0,-23,0,-24,12,-21,7,-22,16,-17,-2,-17,14,-16,3,-16,17,-14,-4,-15,11,-13,7,-11,16,-10,18,
        -30,13,-28,7,-24,1,-23,1,-24,12,-21,7,-22,16,-16,-2,-16,15,-15,3,-15,18,-14,-3,-15,11,-13,8,-10,16,-10,18,
        -29,14,-28,7,-23,1,-23,2,-23,13,-20,8,-21,17,-16,-1,-16,15,-15,3,-15,18,-13,-3,-14,11,-12,8,-10,16,-9,18,
        -29,15,-28,8,-23,14,-21,17,-23,3,-15,18,-20,9,-16,16,-9,19,-17,-4,-10,17,-14,13,-14,12,-15,-6,-14,-6,-11,14,
        -28,14,-27,8,-20,17,-22,13,-22,2,-14,18,-19,8,-15,15,-9,18,-17,-3,-14,13,-9,16,-14,12,-14,-6,-9,15,-8,15,
        -27,13,-25,7,-19,16,-21,12,-20,2,-14,17,-18,9,-15,14,-18,8,-19,2,-8,18,-14,13,-14,12,-16,-3,-9,16,-13,11,
        -25,13,-23,6,-18,15,-20,12,-18,9,-13,17,-19,2,-19,2,-14,14,-17,7,-14,13,-14,12,-16,-3,-8,17,-9,15,-15,5,
        -25,13,-24,6,-18,15,-20,11,-18,8,-13,17,-19,1,-19,2,-14,14,-17,7,-14,13,-14,12,-16,-4,-8,17,-9,15,-15,4,
        -25,12,-24,5,-19,15,-20,11,-19,8,-13,16,-19,0,-19,1,-14,13,-17,6,-14,13,-15,12,-16,-4,-8,17,-9,15,-16,4,
        -26,11,-24,5,-19,15,-21,10,-19,8,-14,16,-20,0,-19,1,-15,13,-18,6,-15,13,-15,11,-16,-4,-8,17,-9,15,-16,4,
        -26,11,-25,5,-19,14,-21,10,-19,8,-14,16,-20,0,-19,1,-15,13,-18,6,-15,13,-15,11,-17,-4,-9,17,-9,15,-16,4,
        -26,11,-25,5,-19,14,-21,10,-19,8,-14,16,-20,0,-19,1,-15,13,-18,6,-15,13,-15,12,-17,-4,-9,17,-9,15,-16,4,
        -26,12,-24,6,-19,15,-20,11,-19,8,-14,16,-19,1,-19,1,-14,13,-17,7,-14,13,-15,12,-16,-4,-8,17,-9,15,-16,4,
        -25,12,-24,6,-19,15,-20,11,-18,9,-13,17,-19,1,-19,2,-14,14,-17,7,-14,13,-14,12,-16,-3,-8,17,-9,15,-16,4,
        -18,9,-18,2,-14,13,-13,12,-16,4,-16,-4,-14,10,-9,15,14,3,-15,-1,-8,14,13,-3,12,7,11,9,-11,-7,13,0,
        -17,9,16,9,17,1,-18,1,-14,13,16,4,-17,4,13,10,-14,10,-12,13,11,13,-15,-4,14,-4,-16,-2,15,-2,-9,15,
        -17,9,16,9,17,1,-18,1,-14,13,16,4,-17,4,13,10,-14,10,-12,12,11,12,-15,-5,14,-5,-16,-2,15,-2,-9,14,
        -18,8,17,8,17,1,-18,1,-14,13,16,4,-17,4,13,10,-14,10,-13,12,12,12,-15,-5,14,-5,-16,-2,15,-2,-9,14,
        -18,8,17,8,17,0,-18,0,-15,13,17,4,-18,4,14,10,-15,10,-13,12,12,12,-15,-5,14,-5,-16,-3,15,-3,-10,14,
        -18,8,17,8,17,0,-18,0,-15,13,17,3,-18,3,14,10,-15,10,-13,12,12,12,-15,-5,14,-5,-16,-3,15,-3,-10,14,
        -18,8,17,8,17,1,-18,1,-15,13,17,4,-18,4,14,10,-15,10,-13,12,12,12,-15,-5,14,-5,-16,-3,15,-3,-10,14,
        -18,8,17,8,17,1,-18,1,-14,13,17,4,-18,4,14,10,-15,10,-13,12,12,12,-15,-5,14,-5,-16,-2,15,-2,-9,14,
        -17,9,16,9,17,1,-18,1,-14,13,16,4,-17,4,13,10,-14,10,-12,12,11,12,-15,-4,14,-4,-16,-2,15,-2,-9,14,
        -14,13,-9,15,-15,3,-14,-3,-13,7,-12,9,-14,0,2,15,-11,-7,-14,1,-12,-5,10,-7,-9,11,-12,-4,-12,7,-8,12,
        -14,13,-9,15,4,14,10,-6,11,-4,12,4,-11,-5,12,-1,-12,-4,3,14,7,11,-1,14,8,-8,-1,14,-12,-1,1,14,
        -14,13,-9,14,4,14,10,-6,11,-4,12,4,-11,-5,12,-1,-12,-4,3,14,7,11,-1,14,8,-8,-1,14,-12,-1,1,14,
        -14,13,-9,14,4,14,10,-7,11,-5,12,4,-11,-5,12,-1,-12,-5,3,14,7,11,-1,14,8,-8,-1,14,-12,-1,1,14,
        -15,13,-10,14,4,14,10,-7,11,-5,12,4,-11,-6,12,-1,-12,-5,3,14,8,11,-2,14,8,-8,-1,14,-13,-1,0,14,
        -15,13,-10,14,4,14,10,-7,11,-5,12,4,-11,-6,12,-1,-12,-5,4,14,8,11,-2,14,8,-8,-2,14,-13,-1,0,14,
        -15,13,-10,14,4,14,10,-7,11,-5,12,4,-11,-6,12,-1,-12,-5,3,14,8,11,-2,14,8,-8,-1,14,-13,-1,0,14,
        -14,13,-9,14,4,15,10,-7,11,-5,12,4,-11,-6,12,-1,-12,-5,3,14,7,11,-2,14,8,-8,-1,14,-13,-1,1,14,
        -14,13,-9,14,4,14,10,-6,11,-4,12,4,-11,-5,12,-1,-12,-4,3,14,7,11,-1,14,8,-8,-1,14,-12,-1,1,14,
    ]
    // END POINTS

    // MARK: Where things sit

    /// Where he runs, and where he sits, from the left; and how far into the frame he starts.
    private static let homeX: Float = 88, seatX = 74, startX: Float = -24
    /// The row under his paws, from the bottom.
    private static let under = 1

    private let columns: Int
    private let rows: Int
    private var storage: [Float]
    private var dirty = true
    private let light: PixelLionLight
    var field: [Float] {
        if dirty {
            storage.withUnsafeMutableBufferPointer { b in
                light.paint(b.baseAddress! + Self.gridAt)
                light.write(b.baseAddress! + Self.lightAt)
            }
            dirty = false
        }
        return storage
    }

    // MARK: The performance

    /// What he does with a step.
    enum Act { case flare, bound, look, vault }
    /// The order they come in; then round again from the second.
    private static let deck: [Act] = [.flare, .bound, .look, .vault, .flare, .look, .bound, .flare, .vault, .look]
    private var dealt = 0
    private var held: Act?
    private var wanted: Act?
    private var waiting = 0
    /// The act he is in, and the drawing of it he is on.
    private var act: Act?
    private var actFrame = 0
    private var turnTicks = 0
    private var lastAct: Float = 0, ownCount = 0

    // The run.
    private var clock: Float = 0
    /// The drawing of the stride or the bound, how many steps it has left, how many it had, the
    /// ground still to go in it, and how high off the ground a flight is carrying him.
    private var drawing = 6
    private var bounding = false
    private var left = 4, span = 4, ground = 4, gone = 0
    private var liftNow: Float = 0
    /// The flight's length and ground, settled as each half of the stride begins.
    private var flight = [(steps: Int, ground: Int)](repeating: (4, 4), count: 24)
    private var owed: Float = 0
    private var trunkSet = false
    private var place: Float = startX, shownX = Int(startX)
    private var scroll: Double = 0
    /// How fast the ground goes by, and how fast he goes over it: not the same while the view catches up.
    private var speed: Float = 0, going: Float = 110
    private var warm: Float = 0
    private var steps: Float = 0
    private var body = Body.run + 6, mane = Mane.run + 6, head = Head.run
    private var beat = 4

    // The ending: drawings to play, in order, and how far through.
    private struct Cue { var body: Int, mane: Int, steps: Int, ground: Int }
    private var ending = [Cue]()
    private var at = 0, answered = false, since: Float = 0
    private var endFrom = 0, endGround = 0, endGone = 0
    /// When he has turned his head, seconds after the answer.
    private var turnedAt: Float = -1
    private var sway = 0, swayLeft = 0

    // The message bar (TalkSimulation): your voice is the light of his mane, streaming back.
    var talk: TalkCues?
    /// The bar's foot would cut off his paws.
    static let lift = 4
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Since it was told to leave.
    private var leftFor: Float = 0
    /// The row your voice streams along, from the foot.
    private static let voiceMiddle: Float = 20
    /// How far everything stands from where it is in the island's 153 columns.
    private let aside: Float

    convenience init(size: SIMD2<Float>) { self.init(size: size, columns: 300, floats: 16384) }

    /// In the message bar, running in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: size, columns: 640, floats: 65536, talking: TalkCues(), at: Self.homeX)
    }

    /// `at` is what stands at its place in the message bar: where he runs, or where he sits.
    private init(size: SIMD2<Float>, columns most: Int, floats: Int, talking: TalkCues? = nil, at here: Float? = nil) {
        columns = min(max(Int((size.x / Self.art).rounded(.up)), 8), most)
        // The island's field is at most 16384 floats, so a bigger frame than its own gives up rows.
        rows = min(max(Int((size.y / Self.art).rounded(.up)), 8), (floats - Self.gridAt) / columns)
        aside = here.map { [columns] in (Float(columns) * Self.talkingAt).rounded() - $0 } ?? (Float(columns) - 153) / 2
        talk = talking
        light = PixelLionLight(columns: columns, rows: rows)
        storage = [Float](repeating: 0, count: Self.gridAt + columns * rows)
        storage[0] = 1; storage[6] = Float(columns); storage[7] = Float(rows); storage[8] = Self.art
        ending.reserveCapacity(96)
        if talking != nil { beat = 5; light.voice = TalkTrail() }
        place = talking == nil ? middle(Self.startX) : Self.outside; shownX = Int(place.rounded())
        settleFlight(1, warm: 0)
        settleFlight(0, warm: 0)
        show()
    }

    /// `x` of the island's 153 columns, in a frame of another width.
    private func middle(_ x: Float) -> Float { x + aside }

    /// Out of sight past the message bar's left edge.
    private static let outside: Float = -36
    /// On his way in or out of the message bar: his legs go twice as quick, and the view goes on as ever.
    private var crossing: Bool { talk.map { clock < 0.95 || $0.leaving } ?? false }

    /// In the message bar: in from the left as the bar opens, and off to the right when the talking is over.
    private func crossBar(_ dt: Float, leaving: Bool) {
        if leaving {
            leftFor += dt
            place += (90 + 1500 * leftFor) * dt
        } else if clock < 0.95 {
            place = Self.outside + (middle(Self.homeX) - Self.outside) * (1 - pow(1 - clock / 0.95, 3))
        } else { return }
        shownX = Int(place.rounded())
    }

    func step(dt: Float, life: IslandLife) {
        clock += dt
        let open = min(life.open, 1000)
        // In the message bar always the same, so a word is as long whenever you say it.
        warm = talk == nil ? 1 - exp(-open / 5) : 0
        let before = scroll, stood = shownX

        if life.steps > steps {
            waiting = min(waiting + Int(life.steps - steps), 2)
            steps = life.steps
            if life.landed < 0 { light.flare(0.4) }
        }
        if life.landed >= 0 && !answered { answer() }
        if answered {
            since += dt
            play()
            sit()
        } else {
            choose()
            for _ in 0..<(crossing ? 2 : 1) {
                left -= 1
                if left <= 0 { next() }
                // With no paw down the ground goes by evenly.
                if span > 0 && airborne {
                    let to = ground * (span - max(left, 0)) / span
                    pass(to - gone); gone = to
                }
            }
            if let talk { crossBar(dt, leaving: talk.leaving) }
            rise()
            face()
        }

        let moved = Float(scroll - before)
        let ease = 1 - exp(-dt * (answered ? 7 : 5))
        speed += (moved / dt - speed) * ease
        going += ((moved + Float(shownX - stood)) / dt - going) * ease
        light.pace = max(going, 0)
        let hx = shownX + Int(Self.neck[body * 2]), hy = rows - Self.under + Int(Self.neck[body * 2 + 1]) - Int(liftNow.rounded())
        light.headX = Float(hx); light.headY = Float(hy)
        light.burn = smooth(0.0, 0.25, open)
        for i in 0..<16 {
            let k = (mane * 16 + i) * 2
            light.tip(i, Float(hx + Int(Self.locks[k])), Float(hy + Int(Self.locks[k + 1])))
        }
        if let talk { light.hear(talk.voice, row: Float(rows) - Self.voiceMiddle, at: Float(hx) - 20, scroll: scroll) }
        light.step(dt: dt, scroll: scroll, speed: max(speed, 0), thinking: min(warm, 1))
        show()
        storage[9] = open < 0.03 ? 0 : open < 0.07 ? 0.5 : open < 0.11 ? 0.8 : 1
        dirty = true
    }

    private func show() {
        let y = rows - Self.under - Int(liftNow.rounded())
        storage[1] = Float(body); storage[2] = Float(Self.manes + mane); storage[3] = Float(Self.heads + head)
        storage[4] = Float(shownX); storage[5] = Float(y)
        storage[10] = Float(shownX + Int(Self.neck[body * 2])); storage[11] = Float(y + Int(Self.neck[body * 2 + 1]))
    }

    // MARK: Running

    /// No paw is down on these: the long flight with everything open, the short one gathered, and
    /// the bound from its ninth drawing.
    private var airborne: Bool { bounding ? drawing >= 9 : Self.flying(drawing) }
    private static func flying(_ f: Int) -> Bool { (f >= 9 && f <= 11) || f >= 21 }

    /// How many steps each drawing of a bound is held for: he sinks, drives, and hangs. Over the
    /// trunk he rises nose first and comes down nose first, and hangs less.
    private static let boundSteps: [Int] = [0, 4, 5, 6, 6, 4, 4, 4, 4, 4, 5, 6, 8, 9, 9, 8, 6, 6, 5, 4, 4, 4]
    private static let vaultSteps: [Int] = [0, 4, 5, 6, 6, 4, 4, 4, 4, 5, 5, 6, 7, 8, 8, 7, 6, 5, 5, 4, 4, 4]
    /// The body for drawing `f` of the bound, or of the leap over the trunk.
    private func leaping(_ f: Int) -> Int { act == .vault && f >= 7 && f <= 20 ? Body.vault + f - 7 : Body.leap + f - 1 }

    /// Sets the next flight, the stretched one (0) or the gathered one (1), from how long he has run.
    private func settleFlight(_ which: Int, warm: Float) {
        let b = Float(beat), w = min(warm, 1.5)
        let rate = (1 + 0.85 * w) * 4 / b * 1.0
        for (i, f) in (which == 0 ? 9...11 : 21...23).enumerated() {
            let longer: Float = which == 0 ? (i == 1 ? 1.1 : 0.55) * w : 0.10 * w
            let n = max(Int((b * (1 + longer)).rounded()), 2)
            let g = Float(n) * rate + owed
            flight[f] = (n, Int(g.rounded(.down)))
            owed = g - g.rounded(.down)
        }
    }

    /// On to the next drawing. The ground goes back under a planted paw in one move, with it.
    private func next() {
        // What was left of the last flight's ground.
        if airborne { pass(ground - gone) }
        if bounding {
            drawing += 1
            if drawing > 21 { bounding = false; drawing = 12; act = nil; lastAct = clock; light.scuff(x: Float(shownX + 21), bits: 3, speed: speed); light.flare(0.35) }
        } else {
            drawing = (drawing + 1) % 24
            // Out of the first gathered landing into the bound.
            if drawing == 1, let w = wanted, w == .bound || (w == .vault && trunkSet) {
                begin(w); bounding = true
                light.flare(0.3)
            }
        }
        if !bounding {
            if drawing == 12 { settleFlight(1, warm: warm) }
            if drawing == 0 { settleFlight(0, warm: warm) }
            if drawing == 7, wanted == .flare { begin(.flare); actFrame = 0 }
            if drawing == 6, wanted == .look { begin(.look); turnTicks = 0 }
            // The trunk is set down out of sight, just as far off as he will have run.
            if drawing == 13, wanted == .vault, !trunkSet { layTrunk() }
            if drawing == 15 { light.scuff(x: Float(shownX + 21), bits: 1, speed: speed) }
        }
        if act == .flare, !bounding {
            actFrame += 1
            if actFrame == 4 { light.flare(1) }
            if actFrame > 23 { act = nil; lastAct = clock }
        }
        if bounding {
            span = max((act == .vault ? Self.vaultSteps : Self.boundSteps)[drawing] * beat / 4, 2)
            let g = Float(span) * (1.12 + 0.55 * warm) * 4 / Float(beat) + owed
            ground = drawing >= 9 ? Int(g.rounded(.down)) : Int(Self.advance[Body.leap + drawing - 1])
            if drawing >= 9 { owed = g - g.rounded(.down) }
            body = leaping(drawing); mane = Mane.leap + drawing - 1
        } else {
            let f = flight[drawing]
            span = Self.flying(drawing) ? f.steps : beat
            ground = Self.flying(drawing) ? f.ground : 4
            body = Body.run + drawing
            mane = act == .flare && actFrame > 0 ? Mane.flare + actFrame - 1 : Mane.run + drawing
        }
        left = span; gone = 0
        if crossing {
            if !airborne { pass(ground) }
            return
        }
        // He comes in over still ground; then the view goes with him.
        var ahead = 3 * sin(clock * 0.45) + (bounding && drawing > 8 && drawing < 19 ? 5 : 0)
        if talk == nil { ahead += 6 * smooth(0.7, 1.1, clock) * (1 - smooth(1.2, 2.4, clock)) }
        let want = middle(Self.homeX) + ahead
        let far = want - place
        place += min(max(far * 0.16, -1.2), 4)
        let x = Int(place.rounded()), dx = x - shownX
        shownX = x
        scroll -= Double(dx)
        if !airborne { pass(ground) }
    }

    /// The ground goes by under the view.
    private func pass(_ g: Int) { scroll += crossing ? Double(g) / 2 : Double(g) }

    private func begin(_ a: Act) { act = a; wanted = nil }

    /// Where the trunk must lie now so that it is a little ahead of his paws as he leaves the ground.
    private func layTrunk() {
        var g = 0
        for f in 14..<24 { g += Self.flying(f) ? flight[f].ground : 4 }
        g += 4
        for k in 0..<9 { g += Int(Self.advance[Body.leap + k]) }
        light.trunk(at: middle(Self.homeX) + 3 * sin(clock * 0.45) + 33 + Float(g))
        trunkSet = true
    }

    /// A flight is a low arc. Only a step's bound takes him to the top of the stage.
    private func rise() {
        guard !bounding, drawing >= 9, drawing <= 11 else { liftNow = 0; return }
        // It changes only with the drawing, so he never trembles.
        let h: Float = drawing == 10 ? 1 : 0.55
        liftNow = min(h * (0.8 + 1.9 * min(warm, 1)), 1).rounded()
    }

    /// Picks what he does next: a step's act when one is due, or, left alone a while, one of his own.
    private func choose() {
        guard act == nil, wanted == nil, !bounding else { return }
        if waiting > 0 {
            waiting -= 1
            // Of the next two, the one his stride comes to sooner; the other keeps its turn.
            let a = held ?? deal(), b = Self.deck[dealt % Self.deck.count]
            if dealt == 1 || wait(for: a) <= wait(for: b) + 6 { wanted = a; held = nil } else { wanted = b; held = a; _ = deal() }
            trunkSet = false
        } else if clock - lastAct > 5.2, clock > 5 {
            ownCount += 1
            // In the message bar he only looks round: his stride is the voice's.
            wanted = talk == nil ? [.look, .flare, .bound][ownCount % 3] : .look
            trunkSet = false
        }
    }

    private func deal() -> Act {
        dealt += 1
        // The first one is only for the first step; after it the order goes round.
        return Self.deck[(dealt - 1) % Self.deck.count]
    }

    /// Drawings from here until the stride reaches the place where `a` begins.
    private func wait(for a: Act) -> Int {
        switch a {
        case .flare: return (30 - drawing) % 24
        case .look: return (29 - drawing) % 24
        case .bound: return 24 - drawing
        case .vault: return drawing <= 12 ? 24 - drawing : 48 - drawing
        }
    }

    /// From straight ahead to three quarters toward us.
    private static let turning = [Head.run, Head.e, Head.t, Head.tq, Head.qr]
    private var turned = 0, turnLeft = 6

    /// His head while he runs: level and ahead, a blink now and then, and on a look an easy sweep
    /// round toward us and home.
    private func face() {
        head = Head.run
        turned = 0
        if act == .look {
            turnTicks += 1
            let t = turnTicks
            // Round in four drawings, slowest at each end, held, and home the same way.
            turned = t < 10 ? 1 : t < 19 ? 2 : t < 28 ? 3 : t < 108 ? 4 : t < 117 ? 3 : t < 126 ? 2 : 1
            head = Self.turning[turned]
            if turned == 4 { head = t >= 66 && t < 71 || t >= 82 && t < 87 ? Head.qrHalf : t >= 71 && t < 82 ? Head.qrShut : Head.qr }
            if t == 28 { light.flare(0.3) }
            if t >= 136 { act = nil; lastAct = clock; head = Head.run; turned = 0 }
        } else {
            let t = clock.truncatingRemainder(dividingBy: 3.7) - 2.9
            if t >= 0 && t < 0.12 { head = t < 0.03 || t >= 0.09 ? Head.runHalf : Head.runShut }
        }
    }

    // MARK: The ending

    /// The answer came. He finishes what is in the air and takes the nearer of two ways to a stop:
    /// with a hind paw just down (drawing 0) or a fore paw (12), or part way into either.
    private func answer() {
        answered = true
        wanted = nil
        func add(_ body: Int, _ mane: Int, _ steps: Int, _ ground: Int) { ending.append(Cue(body: body, mane: mane, steps: steps, ground: ground)) }
        var wait = 0
        /// The run on from here to just before drawing `to`.
        func run(to: Int) {
            let n = (to - drawing - 1 + 24) % 24, hold = n > 5 ? 3 : 4
            for i in 0..<n {
                let f = (drawing + 1 + i) % 24, k = actFrame + i
                add(Body.run + f, act == .flare && actFrame > 0 && k < 23 ? Mane.flare + k : Mane.run + f, hold, 4)
                wait += hold
            }
        }
        var way = 0, from = 1
        if bounding && drawing <= 4 { way = 1; from = drawing + 1 }
        else if bounding {
            for f in drawing + 1..<22 { let h = f >= 12 && f <= 15 ? 4 : 3; add(leaping(f), Mane.leap + f - 1, h, f < 9 ? 3 : 4); wait += h }
            add(Body.run + 12, Mane.run + 12, 4, 4)
        } else if act == .flare && actFrame > 0 && actFrame < 17 {
            run(to: 0); add(Body.run, Mane.flare + 17, 4, 4); way = 1
        } else if drawing <= 4 { way = 1; from = drawing + 1 }
        else if drawing < 12 { run(to: 12); add(Body.run + 12, Mane.run + 12, 4, 4) }
        else if drawing <= 16 { from = drawing - 11 }
        else { run(to: 0); add(Body.run, Mane.run, 4, 4); way = 1 }
        // Late ways in walk a little quicker, so he is always sat in time.
        let count = way == 1 ? 22 : 23, brisk = wait > 24
        for f in from...count {
            let b = way == 1 ? Body.stopB : Body.stopA, m = way == 1 ? Mane.stopB : Mane.stopA
            add(b + f - 1, m + f - 1, f < 10 ? 4 : brisk ? 5 : 6, Int(Self.advance[b + f - 1]))
        }
        for f in 0..<18 { add(Body.sit + f, f < 13 ? Mane.sit + f : -1, f < 13 ? 4 : 6, 0) }
        add(Body.rest, -1, 1, 0)
        endFrom = shownX; endGround = 0
        for c in ending { endGround += c.ground }
        let seat = Int(middle(Float(Self.seatX)))
        light.gather(seat: Float(seat), further: Float(endGround - (seat - endFrom)))
        left = airborne ? min(left, 4) : left
    }

    /// One step of the way to the seat. What the ground gives back with each drawing is shared
    /// between the paws and the view, which comes to rest on him.
    private func play() {
        liftNow = max(liftNow - 0.22, 0)
        left -= 1
        guard left <= 0, at < ending.count else { return }
        let c = ending[at]
        at += 1
        left = c.steps
        body = c.body
        if c.mane >= 0 { mane = c.mane }
        endGone += c.ground
        if c.ground > 0 {
            let seat = Int(middle(Float(Self.seatX)))
            let x = endFrom + Int((Float((seat - endFrom) * endGone) / Float(max(endGround, 1))).rounded())
            scroll += Double(c.ground - (x - shownX))
            shownX = x
        }
    }

    /// Where his head can point, from out ahead, past us, to back over the way he came: the mane, the
    /// head, how many drawings of the mane stir, and how many steps he takes to go through it. Slow
    /// at both ends: about two thirds of a second in all.
    private static let looks: [(mane: Int, head: Int, loop: Int, steps: Int)] = [
        (Mane.ahead, Head.high, 8, 14), (Mane.lift, Head.e, 1, 14), (Mane.turn, Head.t, 1, 12), (Mane.part, Head.tq, 1, 10),
        (Mane.three, Head.q, 8, 9), (Mane.near, Head.qf, 1, 9), (Mane.us, Head.f, 8, 10), (Mane.past, Head.fl, 1, 14), (Mane.back, Head.ql, 8, 14)]
    /// Where he looks once he is sat for good, and for how long.
    private static let quiet: [(to: Int, seconds: Float)] = [(8, 1.8), (6, 1.9), (4, 2.8), (0, 3.2), (4, 2.4), (6, 1.4), (8, 3.4)]
    private var facing = 0, aim = 0, notch = 0, quietAt = 0, quietLeft: Float = -1, blinkIn: Float = 1

    /// His head, his mane at rest, his breath and his tail, from the moment he goes down.
    private func sit() {
        guard at > 0, body >= Body.sit + 7 else {
            // Caught looking round, he brings his head home first.
            if turned > 0 { turnLeft -= 1; if turnLeft <= 0 { turned -= 1; turnLeft = 6 } }
            head = Self.turning[turned]
            return
        }
        let down = mane >= Mane.ahead || body >= Body.sit + 13
        if since < 3.4 { aim = since > 1.62 && (down || facing > 0) ? 8 : 0; quietLeft = Self.quiet[0].seconds }
        else {
            quietLeft -= 1.0 / Float(Self.rate)
            if quietLeft < 0 { quietAt = (quietAt + 1) % Self.quiet.count; quietLeft = Self.quiet[quietAt].seconds; aim = Self.quiet[quietAt].to }
        }
        notch = max(notch - 1, 0)
        if facing != aim && notch == 0 {
            facing += facing < aim ? 1 : -1
            notch = Self.looks[facing].steps + (since > 3.4 ? 3 : 0)
            // Whatever way he came to a stop, his mane settles the same.
            if since < 3.4 && facing == 8 { sway = 0; swayLeft = 12; turnedAt = since }
        }
        // The hair settles, holds still for the last of the ending, and then stirs again.
        if down && (turnedAt < 0 || sway < 2 || since > 3.4) {
            swayLeft -= 1
            if swayLeft <= 0 { sway = (sway + 1) % 8; swayLeft = since < 3.4 ? 12 : 17 }
        }
        let look = Self.looks[facing]
        if down { mane = look.mane + sway % look.loop }
        head = look.head
        // A slow blink before the last of it, and later now and then.
        var lid = turnedAt < 0 ? -1 : since - turnedAt - 0.05
        if since > 3.4 {
            blinkIn -= 1.0 / Float(Self.rate)
            if blinkIn < 0 { blinkIn = 2.7 + Float(quietAt % 3) * 0.6 }
            lid = blinkIn < 0.19 ? 0.19 - blinkIn : -1
        }
        if lid >= 0 && lid < 0.19 && look.loop > 1 { head += lid < 0.04 || lid >= 0.15 ? 1 : 2 }
        if since > 3.4 && at >= ending.count {
            let t = since - 3.4, round = t.truncatingRemainder(dividingBy: 6.8) - 4.4
            let flick = Int(round / 0.055)
            if round >= 0 && flick < 5 { body = Body.flick + flick }
            else { let b = 1 - cos(t * 1.9); body = Body.rest + (b > 1.45 ? 2 : b > 0.6 ? 1 : 0) }
        }
    }

    private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Reduce Motion: sat, looking out, his lights hung round him.
    static func settled(size: SIMD2<Float>) -> [Float] {
        let s = IslandPixelLionSim(size: size)
        s.sitDown()
        return s.field
    }

    /// With Reduce Motion, in the message bar: sat, your voice behind him.
    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let s = IslandPixelLionSim(size: size, columns: 640, floats: 65536, at: Float(seatX))
        s.sitDown()
        s.light.say(voice, row: Float(s.rows) - voiceMiddle, to: Float(s.shownX) - 26)
        s.dirty = true
        return s.field
    }

    private func sitDown() {
        let dt = Float(1 / Self.rate)
        for i in 1...Int(Self.rate * 5) {
            let t = Float(i) * dt
            step(dt: dt, life: IslandLife(open: t, landed: t >= 2 ? t - 2 : -1))
        }
    }
}

/// The lion's light: the pixels that come off its mane and float, and the little grassland they
/// light. The simulation says every step where the head and the tips of the mane's locks are; this
/// lets the motes go, brings them to hang when the answer comes, and bows the grass. The shader's
/// part is in IslandPixelLion.metal (ll_).
///
/// All of it is in art pixels of the frame, y down.
final class PixelLionLight {
    // MARK: What the lion says every step

    /// The middle of the skull, just under the ear.
    var headX: Float = 100, headY: Float = 44
    /// Where the mane starts to let its light out, 0 to 1: up over the first half second.
    var burn: Float = 0
    /// How fast he himself goes over the ground, whatever the view does.
    var pace: Float = 0


    /// Where the tip of lock `i` (0 to 15) is this step, those that stream furthest first.
    func tip(_ i: Int, _ x: Float, _ y: Float) { tipX[i] = x; tipY[i] = y }

    // MARK: What the shader reads

    /// The slots before the grid.
    static let size = 14

    /// Where the lights hang at the end, from the seat (the ground under the lion's middle), and how
    /// big: 2 a square of four, 1 a single pixel. Placed by eye, in the order they are filled.
    private static let hang: [(x: Float, y: Float, big: Float)] = [
        (-21, -27, 2), (-27, -21, 1), (-25, -30, 1), (-33, -26, 2), (-23, -17, 1), (-38, -19, 1),
        (-30, -13, 2), (-41, -29, 1), (-47, -23, 2), (-35, -30, 1), (-42, -13, 1), (-54, -27, 1),
        (-52, -17, 1), (-60, -21, 1), (-35, -7, 1), (-47, -8, 1), (-66, -26, 1), (-59, -12, 1),
        (27, -31, 1), (29, -20, 2), (36, -28, 1), (38, -15, 1), (43, -23, 2), (31, -10, 1),
        (52, -28, 1), (50, -13, 1), (68, -27, 1), (44, -7, 1),
    ]

    private let columns: Int, rows: Int
    private let ground: Float
    private var clock: Float = 0

    // The mane's tips, as told.
    private static let mostTips = 16
    private let tipX, tipY: UnsafeMutablePointer<Float>
    private var flareLeft: Float = 0, letGo: Float = 0

    // The motes: place, speed, age, how long they last, their own sway, where they are going.
    private static let most = 420
    private struct Mote {
        var x: Float = 0, y: Float = 0, u: Float = 0, v: Float = 0
        var age: Float = 0, life: Float = 0, phase: Float = 0, pace: Float = 1
        var heat: Float = 0
        /// A seed off the grass: it has no light of its own.
        var seed: Int32 = 0
        var big: Int32 = 0, home: Int32 = -1, front: Int32 = 0
    }
    private let motes: UnsafeMutablePointer<Mote>
    private var count = 0
    private var due = [Float](repeating: 0, count: mostTips)
    private var dice: UInt32 = 2463534242

    // The grass.
    private static let tufts = 16, sown = 10, blades = 7
    private struct Tuft {
        var x: Float = -100, layer: Int32 = 0, kind: Int32 = 0, seed: Float = 0
        var bend: Float = 0, push: Float = 0, show: Float = 1, keep: Int32 = 0, spent = false, home: Float = 0
    }
    private let tuft: UnsafeMutablePointer<Tuft>
    private var nextNear: Float = 40, nextFar: Float = 20
    private var treeX: Float = 25, treeLit: Float = 1, logX: Float = -100, logLit: Float = 1
    private var scrolled: Double = 0, haveScroll = false

    // The ending.
    private var answeredAt: Float = -1, seatX: Float = 76, glowAt: Float = 1.6, left: Float = 0
    private var glow: Float = 0, rest: Float = 0, idle: Float = 0

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        ground = Float(rows) - 2
        tipX = .allocate(capacity: Self.mostTips); tipY = .allocate(capacity: Self.mostTips)
        tipX.initialize(repeating: 0, count: Self.mostTips); tipY.initialize(repeating: 0, count: Self.mostTips)
        motes = .allocate(capacity: Self.most)
        motes.initialize(repeating: Mote(), count: Self.most)
        tuft = .allocate(capacity: Self.tufts)
        tuft.initialize(repeating: Tuft(), count: Self.tufts)
        for i in 0..<Self.mostTips { due[i] = 0.05 + 0.021 * Float((i * 7) % 11) }
        // The grass it opens on: one tuft behind, the next still on its way.
        plant(0, x: 22, layer: 1, kind: 0)
        plant(1, x: Float(columns) + 14, layer: 1, kind: 1)
        plant(2, x: 60, layer: 0, kind: 2)
        plant(3, x: Float(columns) + 6, layer: 0, kind: 3)
        nextNear = 74; nextFar = 46
    }

    deinit {
        motes.deallocate(); tuft.deallocate(); blade.deallocate(); tipX.deallocate(); tipY.deallocate()
    }

    private func roll() -> Float {
        dice ^= dice << 13; dice ^= dice >> 17; dice ^= dice << 5
        return Float(dice >> 8) / 16777216
    }

    // MARK: Moments

    /// The mane lifts and spreads, and lets a cloud of pixels go. `hard` 1 for a step's own flare.
    func flare(_ hard: Float = 1) {
        flareLeft = max(flareLeft, hard)
        letGo += 160 * hard
    }

    /// A fallen trunk whose middle is at `x`, past the right edge. It comes at the ground's pace.
    func trunk(at x: Float) {
        logX = x; logLit = 1
        // It lies clear of the grass: what was still to come there is left out.
        for i in 0..<Self.sown where tuft[i].x > Float(columns) + 8 && abs(tuft[i].x - x) < 52 { tuft[i].x = -100 }
    }

    /// The answer: the ground has `further` pixels still to go before the lion stands at `seat`.
    /// Everything afloat comes to hang round it, and glows once `glowing` seconds from now.
    func gather(seat: Float, further: Float, glowing: Float = 1.42) {
        guard answeredAt < 0 else { return }
        answeredAt = clock; seatX = seat; glowAt = glowing; letGo = 0
        // Tufts that would end behind the lion go dark on the way; chosen ones take their places.
        for i in 0..<Self.tufts where tuft[i].x > -90 { tuft[i].keep = 1 }
        // Each light takes the nearest mote still bright; the mane lets go what is missing.
        for h in 0..<Self.hang.count {
            let hx = seat + Self.hang[h].x, hy = ground + Self.hang[h].y
            var best = -1, near: Float = 1e9
            for i in 0..<count where motes[i].home < 0 && motes[i].x > 10 && motes[i].seed == 0 && motes[i].age < motes[i].life * 0.6 {
                let dx = motes[i].x - hx, dy = motes[i].y - hy
                let d = dx * dx + dy * dy * 3
                if d < near { near = d; best = i }
            }
            if best >= 0 && near < 2600 { claim(best, h) }
            else { owed.append((h, 0.10 + 0.024 * Float(owed.count))) }
        }
        for i in 0..<count where motes[i].home < 0 { motes[i].life = min(motes[i].life, motes[i].age + 0.9 + 0.5 * roll()) }
        stand(further: further)
    }
    private var owed: [(home: Int, at: Float)] = { var a = [(home: Int, at: Float)](); a.reserveCapacity(32); return a }()

    private func claim(_ i: Int, _ h: Int) {
        motes[i].home = Int32(h)
        motes[i].front = 0
        motes[i].age = 0
        motes[i].pace = 3.3 + 0.9 * roll()
    }

    /// The grass round the seat, the same every time.
    private func stand(further: Float) {
        let spots: [(x: Float, kind: Int32, layer: Int32)] = [(-47, 0, 1), (46, 1, 1), (61, 2, 0), (-62, 3, 0), (-31, 4, 0), (31, 4, 1)]
        left = further
        for s in 0..<spots.count {
            let p = spots[s], i = Self.sown + s
            plant(i, x: seatX + p.x + further, layer: p.layer, kind: p.kind)
            tuft[i].keep = 2; tuft[i].home = p.x
            tuft[i].seed = Float(s) / 6
            tuft[i].show = tuft[i].x > Float(columns) + 4 ? 1 : 0
        }
    }

    // MARK: A step

    /// The middle of the mane's light: it goes along with the run, not with every bound, and rests
    /// over the seat, so nothing on the grass flickers.
    private var lightX: Float = 88, lightY: Float = 50

    func step(dt: Float, scroll: Double, speed: Float, thinking: Float) {
        clock += dt
        let moved: Float = haveScroll ? Float(scroll - scrolled) : 0
        scrolled = scroll; haveScroll = true
        let since = answeredAt < 0 ? -1 : clock - answeredAt
        if since >= 0 {
            glow = bump(since - glowAt, 0.30, 0.22, 0.42)
            rest = smooth(1.1, 1.9, since)
            idle = smooth(3.4, 5.0, since)
        }
        shed(dt: dt, speed: speed, thinking: thinking, since: since)
        float(dt: dt, speed: speed, since: since)
        grass(dt: dt, moved: moved, speed: speed, since: since)
        flareLeft = max(flareLeft - dt * 1.5, 0)
        let k = 1 - exp(-dt * 3)
        if rest < 1 {
            lightX += (headX - 12 + (seatX - headX + 12) * rest - lightX) * k
            lightY += (headY + 6 + (ground - 17 - headY - 6) * rest - lightY) * k
        } else { lightX += (seatX - lightX) * k * 3; lightY += (ground - 17 - lightY) * k * 3 }
    }

    /// Lets motes off the tips.
    private func shed(dt: Float, speed: Float, thinking: Float, since: Float) {
        if since >= 0 {
            while let next = owed.first, since >= next.at {
                owed.removeFirst()
                if let m = spawn(tip: next.home < 18 ? next.home % 8 : 8 + next.home % 6) { claim(m, next.home) }
            }
            return
        }
        // In the message bar what his mane lets go is your voice.
        guard burn > 0.3, voice == nil else { return }
        let more = (0.80 + 1.10 * thinking) * min(pace / 90, 1.3)
        for i in 0..<Self.mostTips {
            // The long locks let go the most; the short ones by the chest hardly any. Each lets its
            // own go evenly, one behind the other, so a lock runs on into a thread of them.
            due[i] -= dt * more * Self.share[i]
            if due[i] <= 0 {
                due[i] += 0.052 + 0.010 * roll()
                // Never one against another as they leave: a thread of single lights.
                if clear(tipX[i], tipY[i]), let m = spawn(tip: i) { motes[m].u = -0.7 * (12 + speed * 0.32) }
            }
        }
        if letGo > 0 {
            // The cloud, over a third of a second and off every lock.
            letGoOwed += dt * 330
            while letGoOwed >= 1 && letGo > 0 {
                letGoOwed -= 1; letGo -= 1
                // Off a tip with room round it, if a few tries find one, and none from under his belly: lights, never a lump of them.
                var from = Int(roll() * 12.99)
                for _ in 0..<3 where tipY[from] > headY + 7 || !clear(tipX[from], tipY[from]) { from = Int(roll() * 12.99) }
                if let m = spawn(tip: from, back: 0.5 * roll()) {
                    // Out and up as one soft puff that opens as it goes, larger and longer lit than
                    // the rest; what goes furthest was thrown hardest.
                    let out = roll(), round = roll() * 2 - 1
                    motes[m].v = (round < 0 ? 24 : 52) * round * (0.35 + 0.65 * out); motes[m].front = 0; motes[m].u = -16 - 96 * out * (1 - 0.5 * abs(round))
                    motes[m].life = 2.0 + 1.0 * roll(); motes[m].heat = 0.35 + 0.8 * out
                    motes[m].big = roll() < 0.34 ? 1 : 0
                }
            }
        }
    }
    private var letGoOwed: Float = 0
    private static let share: [Float] = [1, 1, 0.9, 0.7, 0.8, 0, 0.6, 0.45, 0.5, 0.3, 0.35, 0, 0.2, 0, 0.12, 0.12]

    private func clear(_ x: Float, _ y: Float) -> Bool {
        for i in 0..<count where abs(motes[i].x - x) < 1.8 && abs(motes[i].y - y) < 1.5 { return false }
        return true
    }

    /// A mote off tip `i`, or from part of the way `back` along its lock.
    private func spawn(tip i: Int, back: Float = 0) -> Int? {
        // None from down between the legs, where it would only look like a spark on the ground.
        guard count < Self.most, tipY[i] < headY + 13 else { return nil }
        var m = Mote()
        m.x = tipX[i] + (headX - tipX[i]) * back + (roll() - 0.5) * (back > 0 ? 2.4 : 0.9)
        m.y = tipY[i] + (headY - tipY[i]) * back * 0.7 + (roll() - 0.5) * (back > 0 ? 2.4 : 0.9)
        let far = roll()
        m.life = 0.8 + 2.5 * far * far.squareRoot()
        // Those off one lock follow each other, and only slowly go their own ways.
        m.phase = Float(i) * 0.9 + clock * 1.1
        m.pace = roll() * 2 - 1
        m.heat = i < 5 ? 1.2 + 0.6 * roll() : 1.9
        m.big = roll() < 0.10 ? 1 : 0
        m.front = roll() < 0.12 ? 1 : 0
        motes[count] = m
        count += 1
        return count - 1
    }

    /// A paw comes down hard at `x`: a little dry stuff goes up behind it.
    func scuff(x: Float, bits: Int, speed: Float) {
        for _ in 0..<bits { loosen(x: x - 3 * roll(), y: ground - 1 - 2 * roll(), speed: speed * 0.7) }
    }

    private func loosen(x: Float, y: Float, speed: Float) {
        guard count < Self.most else { return }
        var m = Mote()
        m.seed = 1; m.x = x; m.y = y; m.u = -speed * 0.7; m.v = -6 - 8 * roll()
        m.life = 2.4; m.phase = roll() * 6.2832; m.pace = roll() * 2 - 1
        motes[count] = m
        count += 1
    }

    private func float(dt: Float, speed: Float, since: Float) {
        // The air goes back with the ground, slower: they hang in it.
        let air = 12 + speed * 0.32
        let ease = 1 - exp(-dt * 2.6)
        var i = 0
        while i < count {
            let m = motes + i
            m.pointee.age += dt
            let age = m.pointee.age
            if m.pointee.home >= 0 {
                let h = Self.hang[Int(m.pointee.home)]
                // Each is drawn in slowly and stops.
                let w = m.pointee.pace * smooth(0, 0.7, age) * (1 + 1.1 * smooth(1.4, 2.1, since))
                let bob = idle * 1.3 * sin(clock * 0.7 + m.pointee.phase), slip = idle * 1.2 * sin(clock * 0.43 + m.pointee.phase * 1.7)
                let hx = seatX + h.x + 0.5 + slip, hy = ground + h.y + 0.5 + bob
                m.pointee.u += ((hx - m.pointee.x) * w * w - 2 * w * m.pointee.u) * dt
                m.pointee.v += ((hy - m.pointee.y) * w * w - 2 * w * m.pointee.v) * dt
            } else {
                if age > m.pointee.life || m.pointee.x < -3 || m.pointee.y < 22 {
                    count -= 1
                    if i < count { motes[i] = motes[count] }
                    continue
                }
                let own = m.pointee.pace, loose = smooth(0.35, 1.8, age)
                let sway = sin(age * (2.2 + own * 0.7) + m.pointee.phase) * smooth(0, 0.6, age)
                m.pointee.u += (-(m.pointee.seed > 0 ? air * 1.5 : air) + own * loose * 9 - m.pointee.u) * ease
                // The top of the stage is low: they level off under it.
                let top = max(0, 37 - m.pointee.y) * 4
                m.pointee.v += (-4.2 + top + sway * 10 + own * loose * 9 - m.pointee.v) * ease
            }
            m.pointee.x += m.pointee.u * dt
            m.pointee.y += m.pointee.v * dt
            i += 1
        }
    }

    // MARK: Grass

    private func plant(_ i: Int, x: Float, layer: Int32, kind: Int32) {
        tuft[i] = Tuft(x: x, layer: layer, kind: kind, seed: Float((i * 37 + Int(kind) * 11) % 17) / 17)
    }

    private func grass(dt: Float, moved: Float, speed: Float, since: Float) {
        treeX -= moved * 0.03
        if treeX < -20 { treeX = Float(columns) + 20 }
        // Dark while the lion stops; the glow finds it again where it stands clear.
        if since < 0 { treeLit = 1 } else if since < glowAt { treeLit = max(treeLit - dt * 2, 0) } else { treeX = seatX + 60; treeLit = min(treeLit + dt * 3, 1) }
        if logX > -40 { logX -= moved }
        // One still in sight when the answer comes goes dark on the way; there is none at the end.
        if since >= 0 { logLit = logX > Float(columns) + 12 ? 0 : max(logLit - dt * 1.7, 0) }
        if since >= 0 {
            // The stand comes to rest on its own marks, whatever is left over once the lion stops.
            left -= moved
            if since > 0.9 { left -= left * min(dt * 7, 1); if abs(left) < 0.1 { left = 0 } }
        }
        nextNear -= moved; nextFar -= moved * 0.55
        for i in 0..<Self.tufts {
            let g = tuft + i
            if g.pointee.x < -90 { continue }
            if g.pointee.keep == 2 { g.pointee.x = seatX + g.pointee.home + left }
            else { g.pointee.x -= moved * (g.pointee.layer == 0 && since < 0 ? 0.55 : 1) }
            if g.pointee.x < -16 { g.pointee.x = -100; continue }
            // It leans after the lion as it goes by, then swings back and settles.
            let d = g.pointee.x - (headX - 16)
            let by = max(0, 1 - abs(d) / 30)
            let want = by * by * (3 - 2 * by) * min(pace / 100, 1.2) * (g.pointee.layer == 0 ? 0.5 : 1) - 0.06
            g.pointee.push += ((want - g.pointee.bend) * 60 - g.pointee.push * (6.5 + 8 * rest)) * dt
            g.pointee.bend += g.pointee.push * dt
            // At the bottom of its bow a tall one lets a few seeds go.
            if !g.pointee.spent && g.pointee.kind != 4 && g.pointee.layer == 1 && g.pointee.bend > 0.45 && since < 0 {
                g.pointee.spent = true
                for _ in 0..<3 { loosen(x: g.pointee.x + 8 + 8 * roll(), y: ground - 13 - 8 * roll(), speed: speed) }
            }
            if g.pointee.keep == 1 {
                g.pointee.show = max(g.pointee.show - dt * 1.6, 0)
                if g.pointee.show <= 0 { g.pointee.x = -100 }
            } else if g.pointee.keep == 2 && since > glowAt - 0.25 {
                g.pointee.show = min(g.pointee.show + dt * 3.2, 1)
            }
        }
        guard since < 0 else { return }
        // None is sown over a trunk on its way.
        if logX > Float(columns) - 40 && logX < Float(columns) + 76 { return }
        if nextNear <= 0 { sow(layer: 1); nextNear = 112 + 70 * roll() }
        if nextFar <= 0 { sow(layer: 0); nextFar = 58 + 50 * roll() }
    }

    private func sow(layer: Int32) {
        for i in 0..<Self.sown where tuft[i].x < -90 {
            plant(i, x: Float(columns) + 16, layer: layer, kind: Int32(roll() * 4.99))
            tuft[i].seed = roll()
            return
        }
    }

    // MARK: Painting

    /// Fills the grid, columns * rows: 0 clear, else the depth (1 behind the lion, 2 in front) times
    /// 64 plus a color (ll_flat). Once a frame, before `write`.
    func paint(_ g: UnsafeMutablePointer<Float>) {
        g.update(repeating: 0, count: columns * rows)
        paintStubble(g)
        for i in 0..<Self.tufts where tuft[i].x > -90 && tuft[i].show > 0.05 { paintTuft(g, i) }
        if let voice { paintVoice(g, voice) }
        for i in 0..<count { paintMote(g, i) }
    }

    // MARK: The voice

    /// The voice in the message bar, laid along the ground; nil in the island.
    var voice: TalkTrail?
    private var voiceFront: Float = 1
    /// How far it reaches over and under its middle at its loudest, art pixels.
    private static let voiceReach: Float = 14
    private static let locksOfVoice = 7

    /// What's being said, as column `x` of the frame is left behind.
    func hear(_ said: Float, row: Float, at x: Float, scroll: Double) {
        voiceFront = max(x, 1)
        voice?.lay(said, row: row, to: Int(x) + Int(scroll.rounded(.down)))
    }
    /// The same all along, for a still picture, with the lights that hung there put out.
    func say(_ said: Float, row: Float, to x: Float) {
        let world = Int(scrolled.rounded(.down))
        voiceFront = max(x, 1); count = 0
        voice = .level(said, row: row, from: world + 12, to: world + Int(x))
    }

    /// Your voice as his mane streaming back: long locks of light that spread as wide as you were
    /// loud and close to one thread in a silence. A word keeps its shape as it goes back. It cools
    /// from gold down, and comes apart into single pixels that lift.
    private func paintVoice(_ g: UnsafeMutablePointer<Float>, _ voice: TalkTrail) {
        let world = Int(scrolled.rounded(.down)), last = Self.locksOfVoice - 1
        func luck(_ a: Int, _ b: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Float((h ^ (h >> 16)) & 1023) / 1023
        }
        // The middle ones first, the outermost over them.
        for s in [3, 2, 4, 1, 5, 6, 0] {
            let side = Float(s) / Float(last) * 2 - 1, long = 25 + s * 7 % 11
            for x in 1..<columns - 1 {
                guard let laid = voice.soft(x + world) else { continue }
                let c = x + world, away = voiceFront - Float(x), old = min(max(away / voiceFront, 0), 1)
                // Under him it's one thread: it opens behind his hind legs, never below his belly.
                let wide = laid.said * min(max((away - 24) / 10, 0), 1) * Self.voiceReach
                // Closer than this they'd be one lump: only the middle one is left, then the two outside it.
                if s != 3 && wide < (s == 0 || s == last ? 2 : s == 1 || s == 5 ? 9 : 6) { continue }
                let along = c + s * 13, lock = along >= 0 ? along / long : (along - long + 1) / long, u = Float(along - lock * long) / Float(long)
                // Each lock swells from its root and draws out to a tip.
                let full = sin(.pi * min(u * 1.12, 1)).squareRoot() * min(1 + wide / 7, 2.7)
                guard u < 0.9 else { continue }
                let wave = sin(Float(c) * 0.19 + Float(s) * 1.9) * min(0.5 + wide * 0.09, 1.7)
                let y = laid.row + side * wide + wave - 5 * old * old, thick = max(Int(full.rounded()), 1)
                for k in 0..<thick {
                    if old > 0.34 && luck(c, s * 5 + k) > (1 - old) * 1.45 { continue }
                    let heat = 1 + old * 5.2 + Float(k) * 1.1 + (s == 0 ? -0.6 : abs(side) * 0.3) + luck(lock, s) * 0.9
                    put(g, x, Int(y.rounded()) + k, Float(64 + 1 + min(max(Int(heat), 0), 7)))
                }
            }
        }
    }

    /// Short dry stubs along the ground, a few in every stride: what the paws can be seen to stand on.
    private func paintStubble(_ g: UnsafeMutablePointer<Float>) {
        let world = Int(scrolled.rounded(.down)), reach = reachNow()
        for x in 1..<columns - 1 {
            var h = UInt32(truncatingIfNeeded: (x + world) &* 73_856_093)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            h ^= h >> 16
            // Never two side by side: they would make a block.
            if h & 1023 > 210 || (x + world) & 1 == 0 { continue }
            let tall = 1 + Int((h >> 10) & 7) / 3, tone = Int(lit(Float(x), ground, lightX, lightY, reach) * 4.4 + 0.3)
            if tone < 1 || overLog(Float(x)) { continue }
            for k in 0..<tall { put(g, x, Int(ground) + 1 - k, Float(64 + 16 + min(tone, 4))) }
        }
    }

    /// Where the trunk lies, which hides what grows behind it.
    private func overLog(_ x: Float) -> Bool { logLit > 0.1 && abs(x - logX) < 23 }

    private func paintTuft(_ g: UnsafeMutablePointer<Float>, _ i: Int) {
        let t = tuft[i]
        let reach = reachNow()
        let lx = lightX, ly = lightY
        let short: Float = t.layer == 0 ? 0.62 : 1
        for b in 0..<Self.blades {
            let k = Int(t.kind) * Self.blades + b
            let e = blade[k]
            if e.h == 0 { continue }
            let h = e.h * short
            let lean = e.lean + t.bend * (0.75 + 0.35 * e.soft) + 0.05 * sin(clock * 1.3 + e.soft * 5 + t.seed * 6) * max(1 - rest, idle * 0.6)
            var y = ground + 1, x = t.x + e.x * short
            let steps = Int(h)
            for s in 0..<steps {
                let f = Float(s) / h
                // Straight at the foot, more and more over toward the tip.
                let slope = lean * (0.25 + 2.1 * f)
                let run = (1 + slope * slope).squareRoot()
                x += slope / run
                y -= 1 / run
                var L = lit(x, y, lx, ly, reach) * t.show
                if t.layer == 0 { L *= 0.6 }
                let head = e.seed > 0 && Float(steps - s) <= e.seed
                let tone = Int(L * (4.6 + glow) + 0.6) + (head ? 1 : 0)
                if L < 0.08 || tone <= 0 || (t.layer == 0 && y > ground - 8 && overLog(x)) { continue }
                let code = Float(64 + (head ? 24 : 16) + min(tone, 6))
                set(g, x, y, code)
                if head && s < steps - 1 { set(g, x + (s % 2 == 0 ? -1 : 1), y, code - (tone > 1 ? 1 : 0)) }
            }
        }
    }

    /// Five tufts of up to seven blades: where each stands, its height, its lean, how soft it is and
    /// how many pixels of seed head it carries.
    private struct Blade { var x: Float, h: Float, lean: Float, soft: Float, seed: Float }
    private static let drawn: [Float] = [
        0, 25, 0.10, 0.6, 6, -2, 18, -0.22, 0.3, 0, 2, 15, 0.42, 0.8, 0, -3, 11, -0.50, 0.5, 0, 4, 20, 0.24, 0.9, 5, 1, 9, 0.62, 0.4, 0, 0, 0, 0, 0, 0,
        0, 22, -0.08, 0.7, 6, 3, 14, 0.36, 0.4, 0, -2, 15, -0.36, 0.6, 0, -4, 9, -0.60, 0.9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 17, 0.20, 0.5, 0, -1, 20, -0.12, 0.8, 5, 2, 11, 0.55, 0.3, 0, -3, 12, -0.44, 0.6, 0, 5, 14, 0.10, 0.9, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 27, 0.06, 0.9, 7, -2, 13, -0.40, 0.5, 0, 1, 12, 0.48, 0.4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 10, 0.18, 0.5, 0, -2, 9, -0.34, 0.7, 0, 2, 7, 0.55, 0.3, 0, -3, 6, -0.60, 0.5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ]
    private let blade: UnsafeMutablePointer<Blade> = {
        let n = drawn.count / 5, p = UnsafeMutablePointer<Blade>.allocate(capacity: n)
        for i in 0..<n { (p + i).initialize(to: Blade(x: drawn[i * 5], h: drawn[i * 5 + 1], lean: drawn[i * 5 + 2], soft: drawn[i * 5 + 3], seed: drawn[i * 5 + 4])) }
        return p
    }()

    private func reachNow() -> Float { (46 + 8 * min(flareLeft, 1) + 34 * glow + 8 * rest) * burn }

    /// How much of the mane's light falls here, 0 to 1. It runs further back, along the wake.
    private func lit(_ x: Float, _ y: Float, _ lx: Float, _ ly: Float, _ reach: Float) -> Float {
        var dx = x - lx
        let dy = (y - ly) * 1.1
        dx = dx < 0 ? min(dx + 26 * (1 - rest), 0) * 0.95 : dx * 1.15
        let d = (dx * dx + dy * dy).squareRoot() / max(reach, 1)
        let edge = min(min(x, Float(columns) - 1 - x) / 12, 1)
        return max(0, min((1.12 - d) * 1.1, 1)) * max(edge, 0)
    }

    private func paintMote(_ g: UnsafeMutablePointer<Float>, _ i: Int) {
        let m = motes[i]
        var step: Int
        var big = m.big > 0 && m.age < m.life * 0.3
        var front = m.front > 0
        if m.home >= 0 {
            // None crosses his face on its way.
            if rest < 1 && abs(m.x - headX - 4) < 11 && abs(m.y - headY - 1) < 10 { return }
            // Rewarmed as it comes, then all of them at once.
            let h = Self.hang[Int(m.home)]
            let out = abs(h.x) > 50
            step = m.age < 0.35 || out ? 3 : 2
            if glow > 0.2 || (rest > 0.9 && (h.big > 1 || m.home % 3 == 0)) { step -= 1 }
            if glow > 0.6 { step = h.big < 2 ? 1 : 0 }
            big = h.big > 1 || (glow > 0.6 && !out)
        } else if m.seed > 0 {
            let L = lit(m.x, m.y, lightX, lightY, reachNow())
            let tone = Int(L * 5.6 + 0.6)
            if tone > 0 { set(g, m.x, m.y, Float(64 + 24 + min(tone, 5))) }
            return
        } else {
            let f = m.age / m.life
            step = Int(m.heat + (0.45 * f + 0.55 * f * f) * 6.6)
            if step > 7 { return }
            // The last of a mote is darker than the coat: it goes out behind the lion.
            front = front && step < 4
        }
        let x = Int(m.x.rounded(.down)), y = Int(m.y.rounded(.down))
        let code = Float((front ? 128 : 64) + 1 + step)
        put(g, x, y, code)
        if big { put(g, x + 1, y, code); put(g, x, y + 1, code); put(g, x + 1, y + 1, code) }
    }

    private func set(_ g: UnsafeMutablePointer<Float>, _ x: Float, _ y: Float, _ code: Float) {
        put(g, Int(x.rounded(.down)), Int(y.rounded(.down)), code)
    }

    private func put(_ g: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ code: Float) {
        if x < 1 || y < 0 || x >= columns - 1 || y >= rows { return }
        g[y * columns + x] = code
    }

    /// The slots before the grid.
    func write(_ f: UnsafeMutablePointer<Float>) {
        f[0] = lightX; f[1] = lightY; f[2] = reachNow(); f[3] = 26 * (1 - rest)
        f[4] = burn; f[5] = glow; f[6] = min(flareLeft, 1); f[7] = rest
        f[8] = treeX.rounded(); f[9] = treeLit
        f[10] = logX > -40 && logX < Float(columns) + 20 ? logLit : 0; f[11] = logX.rounded()
        f[12] = ground
    }

    private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Up over `rise`, held, and down over `fall`.
    private func bump(_ t: Float, _ rise: Float, _ hold: Float, _ fall: Float) -> Float {
        t < 0 ? 0 : t < rise ? smooth(0, rise, t) : t < rise + hold ? 1 : 1 - smooth(0, fall, t - rise - hold)
    }
}
