import Foundation
import simd

/// Pixel bat: a flying fox going from flower to flower by night while the agent works. The light
/// comes through the skin of its wings; closed buds open as it passes and stay lit behind it; gold
/// dust shakes from its fur and wingtips. On a step it drinks from a flower, turns a full circle
/// with the whole wing shown to us, skims under a vine that swings after it, or tumbles and opens
/// again. On the answer it swoops up under a branch, rolls over with its wings wide, takes hold of
/// the bark, folds one wing and then the other round itself, and hangs there, upside down, while
/// the last flower opens beside it.
///
/// This class is the bat: where it is, which drawing it is in, and the story. PixelBatGarden, below
/// it, is everything else. All in art pixels of the whole frame, y down; an art pixel is 4/3 points.
///
/// The field, one flat list:
///   0  1 when there is something to draw   1 the drawing   2, 3 where its anchor is
///   4  what is laid over it, a face, a lid or its tongue (-1: nothing)   5, 6 where
///   7  how far its head is swung to the right as it hangs   8 in the message bar, how many columns it has
///   12 the garden's part (PixelBatGarden.size), then the garden's cells
/// Nothing is allocated after init and nothing is random: the same turn always looks the same.
final class IslandPixelBatSim: TalkSimulation {
    static let rate: Double = 120
    typealias P = SIMD2<Float>

    // BEGIN POSES
    /// Drawings by name; a number after a name is how many past it.
    enum Frame {
        static let fly = 0, bank = 16, glide = 32, skim = 35, drop = 43, rear = 45, hover = 49, turn = 65
        static let tuck = 89, pod = 90, open = 98, flip = 101, hero = 107, sag = 110, wrap = 115, rest = 120
        static let earright = 121, earleft = 122, lid = 123, lidhalf = 124, sip = 125, shut = 126, half = 127, lookleft = 128
        static let lookright = 129, yawn = 130
    }
    /// What stands where in each drawing, art pixels from its anchor, x ahead (right), y down: the near
    /// eye's upper left pixel, just past the nose, the rump, then for the near wing and the far one the
    /// wrist and the long fingers' tips, front to back. The anchor is the shoulders in flight and the
    /// claws, on the bark, from hero on. (0, 0) means the drawing does not show it.
    static let marks: [Int8] = [
        11, -7, 19, -6, -5, 1, -12, -14, -28, -21, -28, -14, -23, -6, 6, -12, 0, -20, -4, -14, -6, -6,  // fly0
        11, -7, 19, -6, -5, 1, -12, -14, -27, -23, -28, -16, -23, -7, 9, -12, 6, -22, 1, -16, -3, -8,  // fly1
        11, -7, 19, -6, -5, 1, -11, -14, -26, -22, -27, -15, -23, -7, 14, -12, 14, -22, 7, -18, 1, -11,  // fly2
        11, -7, 19, -6, -5, 1, -10, -13, -24, -20, -26, -14, -22, -6, 17, -8, 23, -17, 15, -16, 6, -14,  // fly3
        11, -7, 19, -6, -5, 1, -9, -11, -23, -17, -25, -11, -22, -5, 17, -6, 26, -6, 23, 1, 17, 7,  // fly4
        11, -7, 19, -6, -5, 1, -8, -10, -21, -14, -23, -9, -21, -3, 19, -2, 29, 2, 23, 7, 14, 10,  // fly5
        11, -7, 19, -6, -5, 1, -6, -8, -18, -12, -21, -7, -20, -2, 19, 0, 30, 4, 22, 8, 13, 9,  // fly6
        11, -7, 19, -6, -5, 1, -5, -7, -16, -10, -19, -5, -18, -1, 20, 1, 31, 6, 24, 10, 14, 10,  // fly7
        11, -7, 19, -6, -5, 1, -4, -6, -14, -6, -17, -2, -17, 1, 20, 2, 32, 9, 24, 12, 14, 11,  // fly8
        11, -7, 19, -6, -5, 1, -3, -5, -12, 1, -15, 3, -15, 3, 18, 2, 28, 14, 21, 15, 12, 13,  // fly9
        11, -7, 19, -6, -5, 1, -4, -5, -14, 6, -16, 6, -15, 4, 16, 2, 20, 18, 15, 16, 8, 12,  // fly10
        11, -7, 19, -6, -5, 1, -6, -5, -17, 7, -17, 6, -16, 4, 13, 1, 12, 17, 7, 14, 3, 10,  // fly11
        11, -7, 19, -6, -5, 1, -7, -6, -20, 5, -19, 4, -17, 2, 11, -1, 6, 14, 3, 11, 0, 7,  // fly12
        11, -7, 19, -6, -5, 1, -8, -8, -22, 1, -20, 1, -18, 0, 8, -5, 2, 8, -1, 6, -4, 3,  // fly13
        11, -7, 19, -6, -5, 1, -9, -10, -26, -5, -23, -3, -19, -1, 5, -8, 1, 1, -2, 1, -5, 1,  // fly14
        11, -7, 19, -6, -5, 1, -11, -12, -28, -14, -26, -9, -21, -3, 4, -11, -1, -12, -3, -7, -5, -1,  // fly15
        10, -7, 18, -6, -6, 1, -14, -12, -31, -16, -30, -9, -24, -2, 6, -11, 2, -16, -2, -9, -3, -2,  // bank0
        10, -7, 18, -6, -6, 1, -14, -12, -30, -18, -30, -11, -24, -3, 10, -12, 8, -20, 2, -14, -2, -8,  // bank1
        10, -7, 18, -6, -6, 1, -13, -12, -29, -18, -29, -11, -24, -3, 13, -12, 15, -22, 7, -18, 1, -13,  // bank2
        10, -7, 18, -6, -6, 1, -12, -11, -27, -16, -28, -9, -23, -3, 17, -9, 22, -18, 14, -17, 6, -14,  // bank3
        10, -7, 18, -6, -6, 1, -10, -9, -25, -13, -26, -7, -22, -1, 16, -8, 25, -9, 23, -1, 18, 5,  // bank4
        10, -7, 18, -6, -6, 1, -9, -8, -23, -10, -24, -5, -21, 0, 18, -5, 29, -3, 24, 3, 16, 7,  // bank5
        10, -7, 18, -6, -6, 1, -7, -7, -20, -8, -22, -3, -20, 1, 19, -3, 30, -1, 23, 4, 14, 7,  // bank6
        10, -7, 18, -6, -6, 1, -6, -6, -17, -7, -20, -2, -18, 2, 20, -2, 32, 1, 25, 5, 15, 7,  // bank7
        10, -7, 18, -6, -6, 1, -4, -6, -14, -4, -17, 1, -16, 3, 20, -2, 33, 4, 26, 7, 16, 9,  // bank8
        10, -7, 18, -6, -6, 1, -4, -4, -12, 3, -14, 6, -14, 6, 18, -1, 30, 10, 23, 12, 14, 10,  // bank9
        10, -7, 18, -6, -6, 1, -5, -4, -12, 8, -14, 9, -14, 7, 16, -1, 23, 14, 17, 14, 10, 11,  // bank10
        10, -7, 18, -6, -6, 1, -7, -4, -15, 10, -16, 9, -15, 6, 13, -1, 14, 15, 10, 13, 5, 10,  // bank11
        10, -7, 18, -6, -6, 1, -8, -5, -18, 8, -18, 7, -16, 5, 10, -2, 8, 12, 5, 10, 1, 7,  // bank12
        10, -7, 18, -6, -6, 1, -9, -7, -22, 5, -20, 4, -17, 3, 8, -5, 4, 8, 1, 7, -2, 5,  // bank13
        10, -7, 18, -6, -6, 1, -11, -8, -26, 0, -23, 1, -18, 2, 6, -7, 3, 3, 0, 4, -3, 4,  // bank14
        10, -7, 18, -6, -6, 1, -13, -10, -30, -9, -27, -4, -22, 0, 6, -9, 3, -7, 0, -2, -2, 2,  // bank15
        11, -7, 19, -6, -5, 1, -10, -11, -24, -17, -26, -11, -22, -4, 18, 0, 27, 6, 20, 9, 10, 9,  // glide0
        11, -7, 19, -6, -5, 1, -10, -12, -24, -18, -26, -12, -22, -5, 18, 0, 27, 4, 19, 7, 10, 8,  // glide1
        11, -7, 19, -6, -5, 1, -10, -11, -24, -15, -26, -10, -22, -4, 18, 1, 27, 7, 20, 10, 10, 10,  // glide2
        10, -4, 18, -3, -8, 0, -11, -12, -27, -17, -27, -12, -23, -6, 12, -6, 15, -8, 9, -4, 2, 0,  // skim0
        10, -4, 18, -3, -8, 0, -10, -12, -25, -18, -26, -13, -22, -7, 15, -5, 20, -7, 13, -3, 6, 0,  // skim1
        10, -4, 18, -3, -8, 0, -9, -10, -22, -16, -24, -12, -22, -6, 18, -2, 26, -1, 18, 2, 9, 3,  // skim2
        10, -4, 18, -3, -8, 0, -7, -9, -20, -13, -22, -9, -20, -5, 19, 1, 29, 6, 22, 8, 12, 7,  // skim3
        10, -4, 18, -3, -8, 0, -5, -7, -16, -10, -20, -7, -19, -4, 20, 2, 31, 9, 24, 10, 14, 9,  // skim4
        10, -4, 18, -3, -8, 0, -5, -6, -20, -1, -20, 0, -18, 0, 16, 2, 20, 15, 14, 13, 8, 10,  // skim5
        10, -4, 18, -3, -8, 0, -7, -6, -22, 0, -21, 0, -18, 0, 11, 0, 6, 11, 3, 9, 0, 6,  // skim6
        10, -4, 18, -3, -8, 0, -9, -8, -26, -5, -23, -3, -19, -2, 10, -4, 5, 4, 2, 3, -2, 2,  // skim7
        11, -6, 19, -5, -5, 2, -8, -13, -22, -23, -23, -18, -22, -11, 5, -13, -4, -24, -6, -18, -6, -11,  // drop0
        11, -6, 19, -5, -5, 2, -7, -13, -21, -21, -21, -17, -20, -11, 3, -13, -10, -21, -10, -17, -8, -12,  // drop1
        8, -8, 16, -7, -5, 2, -11, -13, -26, -20, -27, -13, -23, -5, 0, 0, 0, 0, 0, 0, 0, 0,  // rear0
        6, -10, 14, -9, -3, 3, -14, -12, -30, -15, -30, -8, -24, -1, 19, -6, 31, -4, 26, 2, 18, 7,  // rear1
        8, -8, 16, -7, -5, 2, -11, -8, -26, 2, -23, 3, -18, 3, 8, -7, 9, 6, 5, 6, 0, 4,  // rear2
        8, -8, 16, -7, -5, 2, -15, -10, -32, -10, -29, -4, -22, 1, 4, -10, 2, -10, -1, -4, -2, 1,  // rear3
        5, -10, 13, -9, -4, 3, -18, -7, -34, -4, -29, 3, -20, 7, 7, -10, 10, -9, 8, -2, 5, 4,  // hover0
        5, -10, 13, -9, -4, 3, -19, -8, -35, -7, -31, 0, -22, 6, 8, -11, 11, -13, 9, -5, 6, 2,  // hover1
        5, -10, 13, -9, -4, 3, -18, -10, -35, -9, -32, -2, -23, 4, 10, -12, 14, -14, 12, -6, 8, 0,  // hover2
        5, -10, 13, -9, -4, 3, -18, -11, -35, -12, -32, -4, -24, 2, 12, -11, 19, -13, 16, -6, 11, 1,  // hover3
        5, -10, 13, -9, -4, 3, -17, -11, -34, -13, -32, -6, -25, 1, 15, -10, 25, -11, 21, -4, 15, 3,  // hover4
        5, -10, 13, -9, -4, 3, -16, -12, -33, -15, -32, -7, -25, 0, 18, -8, 30, -7, 26, 0, 18, 5,  // hover5
        5, -10, 13, -9, -4, 3, -15, -12, -30, -15, -30, -8, -24, -1, 19, -8, 33, -7, 29, 0, 20, 5,  // hover6
        5, -10, 13, -9, -4, 3, -13, -12, -27, -16, -28, -8, -23, -2, 20, -8, 35, -8, 31, -1, 22, 4,  // hover7
        5, -10, 13, -9, -4, 3, -11, -12, -24, -15, -25, -8, -22, -1, 20, -8, 36, -7, 32, -1, 24, 4,  // hover8
        5, -10, 13, -9, -4, 3, -10, -11, -20, -10, -21, -5, -19, 0, 19, -7, 35, -3, 31, 2, 23, 6,  // hover9
        5, -10, 13, -9, -4, 3, -9, -10, -18, -4, -18, 0, -17, 3, 17, -6, 32, 2, 28, 6, 21, 8,  // hover10
        5, -10, 13, -9, -4, 3, -10, -8, -18, 2, -18, 4, -17, 6, 16, -5, 27, 8, 22, 10, 16, 10,  // hover11
        5, -10, 13, -9, -4, 3, -12, -7, -20, 6, -19, 7, -17, 7, 14, -4, 22, 11, 17, 12, 12, 10,  // hover12
        5, -10, 13, -9, -4, 3, -13, -7, -24, 6, -21, 7, -18, 6, 12, -4, 18, 11, 13, 11, 8, 10,  // hover13
        5, -10, 13, -9, -4, 3, -14, -7, -27, 4, -23, 6, -17, 7, 10, -5, 15, 7, 10, 8, 5, 8,  // hover14
        5, -10, 13, -9, -4, 3, -16, -7, -31, 1, -26, 5, -18, 7, 8, -8, 12, 0, 9, 4, 4, 6,  // hover15
        10, -7, 18, -6, -6, 1, -15, -9, -31, -12, -30, -6, -24, 0, 12, -12, 14, -18, 10, -11, 5, -4,  // turn0
        -1, -9, 7, -6, -1, 3, -16, -7, -33, -7, -31, -1, -24, 4, 13, -11, 19, -14, 15, -8, 9, -1,  // turn1
        -1, -9, 7, -6, -1, 3, -18, -5, -34, -2, -31, 4, -23, 8, 14, -10, 24, -12, 20, -4, 13, 2,  // turn2
        -5, -10, -1, -7, -1, 3, -19, -4, -35, 0, -31, 6, -23, 10, 14, -10, 25, -10, 22, -3, 15, 3,  // turn3
        -5, -10, -1, -7, -1, 3, -20, -4, -36, 1, -32, 7, -23, 10, 16, -10, 28, -9, 25, -2, 18, 4,  // turn4
        -5, -10, -1, -7, -1, 3, -20, -4, -37, 1, -32, 7, -23, 11, 17, -9, 32, -8, 29, -1, 21, 4,  // turn5
        -5, -10, -1, -7, -1, 3, -21, -3, -37, 2, -32, 8, -23, 11, 18, -9, 35, -9, 32, -2, 23, 4,  // turn6
        -1, -9, -8, -6, 0, 3, -21, -2, -37, 3, -31, 9, -22, 12, 19, -10, 36, -10, 33, -3, 25, 3,  // turn7
        -12, -8, -19, -7, 5, 0, -20, -1, -36, 5, -30, 11, -20, 13, 17, -10, 34, -12, 32, -5, 26, 1,  // turn8
        -12, -8, -19, -7, 5, 0, -19, 1, -33, 10, -26, 14, -16, 14, 14, -11, 30, -13, 30, -6, 24, 0,  // turn9
        -13, -7, -20, -6, 4, 1, -16, 4, -26, 18, -19, 19, -10, 17, 8, -9, 18, -5, 20, -1, 20, 2,  // turn10
        -13, -7, -20, -6, 4, 1, -12, 3, -14, 18, -8, 18, -2, 14, 3, -9, 11, -3, 14, -1, 15, 0,  // turn11
        -14, -7, -21, -6, 3, 1, -3, -5, 7, 3, 9, 3, 10, 2, -1, -12, 11, -10, 12, -7, 12, -5,  // turn12
        -13, -7, -20, -6, 4, 1, 3, -9, 18, -4, 18, -3, 15, -1, -4, -12, 5, -10, 8, -7, 8, -4,  // turn13
        0, 0, -11, -7, 0, 3, 9, -10, 26, -6, 24, -3, 18, 0, -8, -10, -6, -6, -2, -3, 1, 0,  // turn14
        0, 0, -10, -8, 1, 2, 15, -9, 32, -7, 29, -2, 22, 2, -12, -9, -16, -7, -12, -2, -6, 2,  // turn15
        0, 0, 0, 0, -1, 3, 19, -8, 36, -6, 32, 0, 24, 5, -15, -9, -25, -8, -21, -1, -14, 4,  // turn16
        0, 0, 0, 0, 0, 3, 20, -6, 37, -2, 33, 4, 24, 8, -17, -9, -31, -8, -28, -1, -20, 5,  // turn17
        0, 0, 0, 0, 0, 3, 21, -4, 36, 1, 31, 7, 22, 10, -18, -10, -35, -10, -32, -2, -23, 4,  // turn18
        0, 0, 9, -8, -2, 2, 20, -2, 34, 4, 28, 9, 19, 12, -17, -11, -34, -14, -33, -6, -26, 1,  // turn19
        0, 0, 9, -8, -2, 2, 17, -2, 27, 4, 21, 8, 12, 10, -14, -12, -30, -14, -29, -8, -24, -2,  // turn20
        0, 0, 10, -7, -1, 3, 11, -6, 14, 0, 8, 2, 1, 3, -8, -11, -22, -12, -23, -7, -20, -3,  // turn21
        0, 0, 11, -7, 0, 3, 3, -10, -7, -6, -9, -4, -10, -2, 1, -8, -11, -4, -13, -2, -12, -1,  // turn22
        11, -7, 19, -6, -5, 1, -3, -12, -19, -8, -18, -6, -15, -4, 7, -6, -2, 2, -4, 2, -6, 2,  // turn23
        11, -7, 19, -6, -5, 1, -7, -7, -22, 2, -20, 1, -17, -1, 10, -3, 4, 9, 1, 6, -2, 3,  // tuck0
        5, -1, 12, 0, -8, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod0
        4, 3, 8, 8, -9, -2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod1
        1, 5, 0, 12, -5, -8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod2
        -3, 4, -8, 8, 2, -9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod3
        -5, 1, -12, 0, 8, -5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod4
        -4, -3, -8, -8, 9, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod5
        -1, -5, 0, -12, 5, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod6
        3, -4, 8, -8, -2, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // pod7
        11, -7, 19, -6, -5, 1, -11, -11, -26, -18, -27, -13, -24, -5, 11, -7, 7, -14, 3, -9, 1, -2,  // open0
        11, -7, 19, -6, -5, 1, -9, -12, -23, -20, -25, -13, -22, -6, 18, -2, 27, 2, 20, 6, 10, 7,  // open1
        11, -7, 19, -6, -5, 1, -6, -10, -19, -14, -22, -8, -20, -3, 19, -1, 29, 2, 22, 6, 12, 8,  // open2
        -6, -3, -1, -3, 3, 6, -16, 7, -24, 20, -16, 21, -8, 19, 15, -11, 30, -13, 28, -6, 22, 1,  // flip0
        -7, 0, -3, -2, 6, 4, -6, 11, 3, 22, 6, 20, 9, 15, 8, -14, 21, -18, 21, -11, 19, -4,  // flip1
        -6, 4, -3, 0, 7, 0, 0, 12, 13, 18, 15, 14, 15, 9, 1, -12, 15, -18, 16, -13, 16, -8,  // flip2
        -3, 6, -3, 1, 6, -3, 7, 13, 20, 17, 21, 11, 18, 4, -4, -11, 5, -22, 8, -18, 10, -14,  // flip3
        0, 7, -2, 2, 4, -6, 14, 12, 29, 14, 27, 7, 21, 0, -15, -8, -20, -22, -13, -22, -6, -19,  // flip4
        3, 7, -1, 3, 2, -7, 18, 8, 34, 8, 31, 1, 23, -5, -20, -1, -34, -8, -28, -13, -18, -14,  // flip5
        -5, 18, -1, 15, 0, 3, 20, 16, 35, 11, 29, 5, 20, 2, -20, 16, -35, 11, -29, 5, -20, 2,  // hero0
        -5, 18, -1, 15, 0, 3, 20, 18, 35, 13, 30, 7, 21, 3, -20, 18, -35, 13, -30, 7, -21, 3,  // hero1
        -5, 18, -1, 15, 0, 3, 19, 18, 36, 14, 31, 8, 22, 4, -19, 18, -36, 14, -31, 8, -22, 4,  // hero2
        -5, 18, -1, 15, 0, 3, 17, 20, 34, 16, 30, 10, 21, 6, -17, 20, -34, 16, -30, 10, -21, 6,  // sag0
        -5, 18, -1, 15, 0, 3, 16, 21, 32, 15, 27, 10, 20, 6, -16, 21, -32, 15, -27, 10, -20, 6,  // sag1
        -5, 18, -1, 15, 0, 3, 14, 21, 29, 13, 25, 9, 18, 7, -14, 21, -29, 13, -25, 9, -18, 7,  // sag2
        -5, 18, -1, 15, 0, 3, 12, 22, 25, 11, 21, 8, 15, 7, -12, 22, -25, 11, -21, 8, -15, 7,  // sag3
        -5, 18, -1, 15, 0, 3, 10, 22, 21, 8, 17, 7, 12, 7, -10, 22, -21, 8, -17, 7, -12, 7,  // sag4
        -5, 18, -1, 15, 0, 3, 10, 22, 21, 8, 17, 7, 12, 7, -9, 21, -16, 6, -13, 6, -9, 6,  // wrap0
        -5, 18, -1, 15, 0, 3, 10, 22, 21, 8, 17, 7, 12, 7, -8, 21, -11, 4, -9, 5, -6, 6,  // wrap1
        -5, 18, -1, 15, 0, 3, 10, 22, 21, 8, 17, 7, 12, 7, 0, 0, 0, 0, 0, 0, 0, 0,  // wrap2
        -5, 18, -1, 15, 0, 3, 9, 21, 16, 6, 13, 6, 9, 6, 0, 0, 0, 0, 0, 0, 0, 0,  // wrap3
        -5, 18, -1, 15, 0, 3, 8, 21, 11, 4, 9, 5, 6, 6, 0, 0, 0, 0, 0, 0, 0, 0,  // wrap4
        -5, 18, -1, 15, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // rest
        -5, 18, -1, 15, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // earright
        -5, 18, -1, 15, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,  // earleft
    ]
    /// The body's rise and fall for each drawing of the beat, and of the hover, rows, down +.
    static let flyBob: [Float] = [3, 3, 2, 1, 0, -1, -2, -2, -3, -3, -3, -2, -1, 1, 2, 3]
    static let hoverBob: [Float] = [1, 1, 1, 1, 0, 0, 0, -1, -1, -1, -1, -1, 0, 0, 0, 1]
    // END POSES

    /// A drawing, how many sixtieths of a second it is held, and how far from where the bat is.
    private struct Cue { var frame: Int, ticks: Float, x: Float = 0, y: Float = 0 }

    /// A full circle. The whole open wing, turn3 to turn7, is held long enough to be looked at.
    private static let turnCues: [Cue] = {
        let ticks: [Float] = [2, 2, 3, 4, 6, 12, 8, 4, 3, 2, 2, 2, 2, 2, 3, 3, 4, 5, 4, 3, 2, 2, 2, 2]
        let x: [Float] = [0, 2, 4, 6, 7, 8, 7, 6, 3, 0, -4, -7, -9, -11, -13, -14, -14, -13, -11, -9, -7, -4, -2, 0]
        let y: [Float] = [1, 1, 1, 1, 1, 1, 1, 0, 0, -2, -5, -5, -3, -1, 0, 1, 1, 1, 1, 1, 1, 0, -1, -2]
        return (0..<24).map { Cue(frame: Frame.turn + $0, ticks: ticks[$0], x: x[$0], y: y[$0]) }
    }()
    /// In small, over, and out again with a clap of open skin.
    private static let tumbleCues: [Cue] = {
        let y: [Float] = [-3, -2, 0, 1, 3, 4, 5, 5], x: [Float] = [1, 3, 5, 6, 7, 7, 7, 6]
        return [Cue(frame: Frame.tuck, ticks: 4, x: 0, y: -2)]
            + (0..<8).map { Cue(frame: Frame.pod + $0, ticks: $0 == 0 || $0 == 7 ? 3 : 2.5, x: x[$0], y: y[$0]) }
            + [Cue(frame: Frame.open, ticks: 3, x: 5, y: 5), Cue(frame: Frame.open + 1, ticks: 7, x: 3, y: 4), Cue(frame: Frame.open + 2, ticks: 4, x: 1, y: 1)]
    }()
    /// A sudden fall, and the save.
    private static let dropCues: [Cue] = [
        Cue(frame: Frame.glide + 1, ticks: 5, y: -2), Cue(frame: Frame.drop, ticks: 2, y: -1), Cue(frame: Frame.drop, ticks: 2, y: 1),
        Cue(frame: Frame.drop + 1, ticks: 2, y: 4), Cue(frame: Frame.drop + 1, ticks: 4, y: 6),
        Cue(frame: Frame.open + 1, ticks: 4, y: 6), Cue(frame: Frame.open + 2, ticks: 4, y: 3), Cue(frame: Frame.fly + 8, ticks: 2, y: -1),
    ]
    private static let glideCues: [Cue] = [
        Cue(frame: Frame.glide, ticks: 8, y: -1), Cue(frame: Frame.glide + 1, ticks: 7), Cue(frame: Frame.glide, ticks: 6, y: 1),
        Cue(frame: Frame.glide + 2, ticks: 6, y: 1),
    ]
    private static let brakeCues: [Cue] = [Cue(frame: Frame.rear, ticks: 4), Cue(frame: Frame.rear + 1, ticks: 5, x: 1)]
    /// Hanging, from the moment its feet close: the wings held wide, then let down, then one shut
    /// round it and the other. Sixtieths of a second since the answer, each until the one after.
    private static let hangCues: [(frame: Int, from: Float)] = [
        (Frame.hero, 48), (Frame.hero + 1, 53), (Frame.hero + 2, 67), (Frame.sag, 73), (Frame.sag + 1, 78), (Frame.sag + 2, 82),
        (Frame.sag + 3, 101), (Frame.sag + 4, 104), (Frame.wrap, 107), (Frame.wrap + 1, 110), (Frame.wrap + 2, 113), (Frame.wrap + 3, 121),
        (Frame.wrap + 4, 124), (Frame.rest, 127), (Frame.earright, 134), (Frame.rest, 145),
    ]
    /// The roll: it turns to face us with its wings out, goes over with them drawn in, and flings them
    /// wide again as it comes under the bark. From where its feet will hold to its shoulders.
    private static let rollCues: [Cue] = [
        Cue(frame: Frame.turn + 2, ticks: 2, x: -4, y: 8), Cue(frame: Frame.turn + 3, ticks: 2, x: -5, y: 7), Cue(frame: Frame.flip, ticks: 2, x: -5, y: 7),
        Cue(frame: Frame.flip + 1, ticks: 2.5, x: -4, y: 5), Cue(frame: Frame.flip + 2, ticks: 2.5, x: -3, y: 8), Cue(frame: Frame.flip + 3, ticks: 2.5, x: -2, y: 11),
        Cue(frame: Frame.flip + 4, ticks: 2.7, x: -1, y: 12), Cue(frame: Frame.flip + 5, ticks: 9, x: 0, y: 14),
    ]
    /// The faces it makes as it settles: a look at the flower, then at us, and a blink.
    private static let settling: [(over: Int, from: Float, to: Float)] = [
        (Frame.shut, 92, 101), (Frame.lookright, 129, 145), (Frame.half, 149, 151), (Frame.shut, 151, 156), (Frame.half, 156, 158),
    ]
    /// How far open each wing is, 0 to 1, through the beat, the hover and the circle: the light in it.
    private static let flyOpen: [Float] = [1, 1, 1, 1, 1, 1, 0.98, 0.95, 0.9, 0.82, 0.7, 0.55, 0.42, 0.42, 0.58, 0.82]
    private static let hoverOpen: [Float] = [0.8, 0.9, 1, 1, 1, 1, 1, 1, 1, 0.97, 0.92, 0.82, 0.7, 0.62, 0.62, 0.7]
    private static let turnOpen: [Float] = [0.9, 1, 1, 1, 1, 1, 1, 1, 1, 0.95, 0.8, 0.6, 0.45, 0.5, 0.7, 0.85, 1, 1, 1, 1, 0.95, 0.7, 0.42, 0.6]

    // MARK: State

    private enum Act { case fly, bank, glide, drop, drink, turn, tumble, skim }
    private static let head = 12, gridAt = 12 + PixelBatGarden.size
    private let garden: PixelBatGarden
    private var store: [Float]
    private var stale = true

    private var act = Act.fly
    private var at = P(46, 50), speed = P(34, 0), held = P(46, 50)
    /// How far through the beat, in drawings, and through the act: which cue, how long in it, how long in all.
    private var beat: Float = 0, cue = 0, cueTime: Float = 0, acting: Float = 0, stage = 0
    private var slide: Float = 34, went: Float = 0, time: Float = 0
    private var steps: Float = 0, waiting = -1, own: Float = 0, ownNext = 0
    private var bud = P(0, 0), glass: Float = 0
    /// Seconds since the answer, -1 while it works; where the bat was, and how the climb's beat goes.
    private var answered: Float = -1
    private var from = P(0, 0), climbFrom: Float = 0, climbRate: Float = 0, climbAt: Float = 0, unwindTo = 0, landed = false
    // What is drawn.
    private var frame = Frame.fly, off = P(0, 0), over = -1, overAt = P(0, 0), sway: Float = 0
    // The marks between one drawing and the next, near and far: wrist, three tips, how open.
    private var soft: (P, P, P, P, P, P, P, P) = (P(0, 0), P(0, 0), P(0, 0), P(0, 0), P(0, 0), P(0, 0), P(0, 0), P(0, 0))
    private var wide = P(1, 1), begun = false

    // The message bar (TalkSimulation): your voice is the gold dust off its fur and wings.
    var talk: TalkCues?
    /// Across the bar, more of it behind than ahead: the voice needs the room.
    private static let talkingAt: Float = 0.66
    /// Art pixels a second, always the same, so a word is as long whenever you say it.
    private static let talkingSpeed: Float = 78
    /// Since it was told to leave.
    private var going: Float = 0

    convenience init(size: SIMD2<Float>) { self.init(columns: PixelBatGarden.columns) }

    /// In the message bar, flying in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(columns: min(max(Int((size.x * 0.75).rounded(.up)), 8), 640))
        talk = TalkCues()
        at.x = -26
        held.x = -26
        garden.voice = TalkTrail()
        store[8] = Float(garden.wide)
    }

    private init(columns: Int) {
        garden = PixelBatGarden(columns: columns)
        store = [Float](repeating: 0, count: Self.gridAt + columns * PixelBatGarden.rows)
    }

    /// Where it holds in the message bar.
    private var place: Float { (Float(garden.wide) * Self.talkingAt).rounded() }

    /// In the message bar: in from the left as the bar opens, a place to hold, and off to the right
    /// when the talking is over.
    private func crossBar(_ dt: Float, across: Float, leaving: Bool) {
        if leaving {
            going += dt
            at.x += (90 + 1500 * going) * dt
            return
        }
        let u = min(time / 0.85, 1), to = place + across
        at.x = u < 1 ? -26 + (place + 26) * (1 - pow(1 - u, 3)) : at.x + (to - at.x) * (1 - exp(-dt * 4))
    }

    // MARK: Step

    func step(dt: Float, life: IslandLife) {
        stale = true
        if life.landed >= 0, answered < 0 { answer() }
        if answered >= 0 {
            answered += dt
            went = 0
            finish(answered, dt)
            tell(dt, 1)
            return
        }
        time += dt
        let eager = min(1, life.open / 13)
        if life.steps > steps { steps = life.steps; waiting = (Int(steps) - 1) % 4 }
        acting += dt
        own += dt
        search(dt, eager)
        tell(dt, eager)
    }

    private func start(_ a: Act) { act = a; cue = 0; cueTime = 0; acting = 0; stage = 0; own = 0 }

    /// Runs a list of cues; false when it has come to its end.
    private func play(_ cues: [Cue], _ dt: Float, _ rate: Float = 1) -> Bool {
        cueTime += dt * 60 * rate
        while cueTime >= cues[cue].ticks {
            cueTime -= cues[cue].ticks
            cue += 1
            if cue >= cues.count { cue = 0; return false }
        }
        frame = cues[cue].frame; off = P(cues[cue].x, cues[cue].y)
        return true
    }

    private func search(_ dt: Float, _ eager: Float) {
        // Where it would be, how fast the garden goes by, and how fast it beats.
        var goal = P(66 + 4 * sin(time * 0.8), 51 + 1.5 * sin(time * 1.3)), rate = 1.75 + 0.85 * eager, run = 34 + 15 * eager
        if let b = garden.nextBud(after: at.x + 14), b.x < at.x + 78 { goal.y = min(max(b.y + 5, 48), 53) }
        var shine: Float = 0
        over = -1
        garden.before = 0; garden.spun = act == .tumble ? 1 : 0
        let k = Int(beat) % 16

        // A step has come: it takes the first place in the beat its act can grow out of.
        if waiting >= 0, act == .fly || act == .bank {
            rate *= 1.35
            switch waiting {
            case 0: start(.drink); bud = garden.offer(past: at.x + 26); waiting = -1
            case 1: if k >= 14 || k < 5 { start(.turn); waiting = -1 }
            case 2: start(.skim); garden.hangVine(); waiting = -1
            default: goal.y = 49; if k >= 10, k < 14 { start(.tumble); waiting = -1 }
            }
        }

        switch act {
        case .fly, .bank:
            // Its own small things, between steps: a soft bank, a short glide, a drop and a save.
            if act == .bank, acting > 1.05, k == 4 { start(.fly) }
            if waiting < 0, act == .fly, own > 1.0 + (ownNext == 0 ? -0.1 : 0.5 - 0.3 * eager) {
                // And on a long wait with no steps, now and then a circle or a drink.
                switch ownNext % 8 {
                case 0, 4: if k == 4 { start(.bank); ownNext += 1 }
                case 1, 6: if k == 6 { start(.drop); ownNext += 1 }
                case 3: if k >= 14 || k < 5 { start(.turn); ownNext += 1 }
                case 7 where talk == nil: start(.drink); bud = garden.offer(past: at.x + 26); ownNext += 1
                default: if k == 6 { start(.glide); ownNext += 1 }
                }
            }
            if act == .bank { goal.y -= 1.5; goal.x += 5 }
            flap(dt, rate, act == .bank ? Frame.bank : Frame.fly)
        case .glide:
            goal.y += 2
            if !play(Self.glideCues, dt) { start(.fly); beat = 7; flap(0, rate, Frame.fly) }
        case .drop:
            if !play(Self.dropCues, dt, 0.9) { start(.fly); beat = 9; flap(0, rate, Frame.fly) }
        case .drink:
            bud.x -= went
            goal = P(64, min(max(bud.y + 9, 50), 57))
            let far = bud.x - (at.x + 23)
            switch stage {
            case 0:     // Up to the next bud, fast.
                run = min(max(far * 6, 20), 135)
                flap(dt, rate * 1.35, Frame.fly)
                if far < 9, k >= 14 || k < 8 || far < 2 { stage = 1; cue = 0; cueTime = 0 }
            case 1:     // Brake.
                run = max(far * 9, 2)
                if !play(Self.brakeCues, dt) { stage = 2; beat = 5; acting = 0 }
                garden.before = 1
            case 3:     // Leaning out of it.
                run = 30
                cueTime += dt * 60
                frame = Frame.rear + (beat < 14 ? 2 : 3); off = P(1, 1)
                if cueTime >= 2.5 { start(.fly); beat = beat < 14 ? 14 : 0; garden.before = 0; at.y -= 1; speed.x += 26; slide = 140 }
            default:    // And drink, the wings slow and wide, the flower's light flooding them.
                // For a circle it lets go first and slips on past the flower, so nothing stands at its
                // back while the whole wing is shown.
                let going = waiting == 1 && acting > 0.35
                run = going ? 210 : min(max(far * 7, -20), 40)
                beat += dt * (going ? 2.6 : 1.5) * 16
                if beat >= 16 { beat -= 16 }
                let h = Int(beat)
                frame = Frame.hover + h; off = P(2, Self.hoverBob[h])
                if !going, acting > 0.12, fmod(acting, 0.34) < 0.22 { over = Frame.sip; overAt = mark(frame, 1) }
                garden.before = bud.x > at.x + 12 ? 1 : 0
                // Off again: with its wings wide it goes straight round into a circle, for anything
                // else it leans out of the hover into the beat.
                if going, h >= 4, h < 10, bud.x < at.x + 4 { start(.turn); cue = 1; waiting = -1; garden.before = 0 }
                else if waiting != 1, acting > 1.15 || (waiting >= 0 && acting > 0.35), h == 13 || h == 15 { stage = 3; cueTime = 0; beat = Float(h) }
            }
            if stage == 2 { slide += (run - slide) * min(1, dt * 14) }
        case .turn:
            goal = P(70, 52)
            // The garden slips behind it first, so nothing stands at its back while the wing is shown.
            if cue < 5 { run = 120; slide += (run - slide) * min(1, dt * 10) } else { run *= 0.75 }
            if !play(Self.turnCues, dt) { start(.fly); beat = 15; flap(0, rate, Frame.fly) } else {
                shine = cue < 9 ? min(1, acting / 0.16) : cue > 14 && cue < 20 ? 0.75 : 0
            }
        case .tumble:
            goal.y = 50
            let was = cue
            if !play(Self.tumbleCues, dt) { start(.fly); beat = 8; flap(0, rate, Frame.fly) } else if cue != was {
                if cue == 1 { garden.shake(at: held + off, count: 30, wide: 10) }
                if cue == 10 { garden.shake(at: held + off + P(-6, 2), count: 16, wide: 14); speed.x += 22 }
            }
        case .skim:
            // Low, ears back, fast until the vine is overhead, then on while it swings.
            goal = P(64, 54)
            let vine = garden.vineMiddle
            run = vine > at.x + 30 ? 135 : 48
            beat += dt * rate * 1.25 * 16
            if beat >= 16 { beat -= 16 }
            let h = Int(beat) / 2
            frame = Frame.skim + h; off = P(0, [2, 1, 1, 0, -1, -1, 0, 1][h])
            if vine < at.x - 26 || (waiting >= 0 && acting > 1.0) { start(.fly) }
        }
        glass += (shine - glass) * min(1, dt * 16)

        if talk != nil { slide = Self.talkingSpeed; run = slide }
        slide += (run - slide) * min(1, dt * (act == .drink ? 10 : 4.5))
        went = slide * dt
        speed += ((goal - at) * P(13, 22) - speed * P(7, 8.5)) * dt
        at += speed * dt
        if let talk { crossBar(dt, across: 3 * sin(time * 0.8) * min(max(time - 0.85, 0), 1), leaving: talk.leaving) }
        settle()
    }

    private func flap(_ dt: Float, _ rate: Float, _ set: Int) {
        // It beats harder as it climbs and eases as it sinks, and each downstroke pulls it on.
        beat += dt * rate * 16 * (1 - max(-0.12, min(0.16, speed.y * 0.012)))
        if beat >= 16 { beat -= 16 }
        let k = Int(beat)
        frame = set + k; off = P(k >= 6 && k < 13 ? 1 : 0, Self.flyBob[k])
    }

    /// Whole pixels, without the tremble of a place that sits between two.
    private func settle() {
        if abs(at.x - held.x) > 0.8 { held.x = at.x.rounded() }
        if abs(at.y - held.y) > 0.8 { held.y = at.y.rounded() }
    }

    // MARK: The answer

    /// Seconds to the roll and to the bark.
    private static let rolls: Float = 0.48, holds: Float = 0.80

    private func answer() {
        answered = 0
        from = held + off
        garden.answer(); garden.before = 0
        over = -1
        // Whatever it was in the middle of is let go of in a few drawings: a circle goes back if it has
        // barely turned and on if it has, a tumble opens. Then it beats, up to the roll.
        let f = frame
        climbAt = 0
        if f >= Frame.turn, f < Frame.tuck {
            unwindTo = f - Frame.turn <= 8 ? Frame.turn : Frame.tuck - 1
            climbAt = Float(abs(unwindTo - f) + 1) / 60
            climbFrom = unwindTo == Frame.turn ? 3 : 0
        } else if f >= Frame.pod, f < Frame.open {
            unwindTo = Frame.open + 1; climbAt = Float(unwindTo - f + 1) / 60; climbFrom = 5
        } else if f < Frame.glide { climbFrom = Float(f % 16) } else if f >= Frame.hover, f < Frame.turn { climbFrom = beat } else if f >= Frame.skim, f < Frame.drop { climbFrom = Float((f - Frame.skim) * 2) } else { climbFrom = 5 }
        // Whole beats, near enough to three a second, that end with the wings going out to the roll.
        let time = Self.rolls - climbAt, want = time * 2.9 * 16
        var n = 7 - climbFrom
        while n < want - 8 { n += 16 }
        if n < 4 { n += 16 }
        climbRate = n / time
        beat = climbFrom
    }

    private func finish(_ t: Float, _ dt: Float) {
        // The picture to remember: every pane of the open wings lit once, as it takes hold.
        let lit: Float = t > 0.62 && t < 1.14 ? 1 : 0
        glass += (lit - glass) * min(1, dt * (lit > 0 ? 18 : 7))
        over = -1; sway = 0
        let grip = garden.grip + P(0, 1), end = P(58, 49)
        if t < Self.rolls {
            // Down a little, then up under the branch as it comes.
            let u = t / Self.rolls, s = u * u * (3 - 2 * u), dip = max(0, 60 - max(from.y, end.y))
            at = from + (end - from) * s + P(0, dip * sin(.pi * min(1, u * 1.12)) * (1 - 0.3 * u))
            if t < climbAt {
                let k = Int(t * 60 + 0.01)
                if frame != unwindTo, k > 0 || t > dt * 1.5 {
                    let f0 = unwindTo - (Int((climbAt * 60).rounded()) - 1 - k) * (unwindTo == Frame.turn ? -1 : 1)
                    frame = f0
                }
            } else {
                beat = climbFrom + climbRate * (t - climbAt)
                let h = Int(beat) % 16
                // Out of a flat flight the first few drawings are still that flight's.
                frame = Frame.hover + h
            }
            held = P(at.x.rounded(), at.y.rounded()); off = P(0, 0)
            return
        }
        if t < Self.holds {
            var left = (t - Self.rolls) * 60, k = 0
            while k < 7, left >= Self.rollCues[k].ticks { left -= Self.rollCues[k].ticks; k += 1 }
            let c = Self.rollCues[k]
            frame = c.frame
            held = PixelBatGarden.hold + P(c.x, c.y); off = P(0, 0)
            return
        }
        if !landed {
            landed = true
            garden.caught()
            garden.shake(at: grip + P(0, 14), count: 26, wide: 17)
        }
        held = P(grip.x.rounded(), grip.y.rounded()); off = P(0, 0)
        let ticks = t * 60
        frame = Frame.hero
        for c in Self.hangCues where ticks >= c.from { frame = c.frame }
        for c in Self.settling where ticks >= c.from && ticks < c.to { over = c.over }
        // It swings, less and less, and shakes itself before it folds up.
        let s = t - 1.0
        if s > 0, t < 2.3 { sway = 5.2 * exp(-1.9 * s) * sin(s * 2 * .pi * 1.45) }
        if ticks >= 91, ticks < 101 { sway = Int(ticks - 91) / 2 % 2 == 0 ? 1.2 : -1.2 }
        if t > 3.3 { quiet(t - 3.3) }
    }

    /// For as long as the answer is held: a small sway, a look, an ear, a wing rearranged, one yawn.
    private func quiet(_ t: Float) {
        sway = 1.1 * sin(max(0, t - 0.6) * 1.5)
        let turn = Int(t / 3.1), into = (t - Float(turn) * 3.1) * 60 - 40
        guard into >= 0 else { return }
        func blink(_ a: Float) { if into >= a, into < a + 9 { over = into < a + 2 || into >= a + 7 ? Frame.half : Frame.shut } }
        switch turn % 6 {
        case 0: if into < 9 || (into >= 14 && into < 20) { frame = Frame.earright }; blink(48)
        case 1: if into < 60 { over = Frame.lookright }; blink(60)
        case 2: if into < 32 { frame = into < 4 || into >= 28 ? Frame.wrap + 4 : into < 8 || into >= 24 ? Frame.wrap + 3 : Frame.wrap + 2 }; blink(70)
        case 3: if into < 50 { over = Frame.lookleft }; blink(50); if into >= 70, into < 80 { frame = Frame.earleft }
        case 4:
            if into < 48 { over = into < 6 || into >= 43 ? Frame.yawn : into < 12 || into >= 38 ? Frame.yawn + 1 : Frame.yawn + 2 }
            blink(80)
        default: blink(0); blink(16)
        }
    }

    // MARK: What the garden is told

    private func mark(_ f: Int, _ i: Int) -> P {
        let o = min(f, Frame.earleft) * 22 + i * 2
        return P(Float(Self.marks[o]), Float(Self.marks[o + 1]))
    }

    /// Which wings can be seen, and how open they are.
    private func spread(_ f: Int) -> P {
        switch f {
        case ..<Frame.glide:
            let k = f % 16, o = Self.flyOpen[k]
            return P(o, k == 13 || k == 14 || (f >= Frame.bank && k > 12) ? -1 : o)
        case ..<Frame.skim: return P(1, 1)
        case ..<Frame.drop: let k = f - Frame.skim, o = Self.flyOpen[k * 2]; return P(o, k < 3 || k == 7 ? -1 : o)
        case ..<Frame.rear: return P(0.7, 0.6)
        case ..<Frame.hover: let k = f - Frame.rear; return P([1, 1, 0.55, 0.8][k], k == 1 ? 1 : -1)
        case ..<Frame.turn: let k = f - Frame.hover, o = Self.hoverOpen[k]; return P(o, k < 3 ? -1 : o)
        case ..<Frame.tuck: let o = Self.turnOpen[f - Frame.turn]; return P(o, o)
        case ..<Frame.pod: return P(0.35, 0.35)
        case ..<Frame.open: return P(0.25, 0.25)
        case ..<Frame.flip: return f == Frame.open ? P(0.8, 0.8) : P(1, 1)
        case ..<Frame.hero: let o: Float = [0.95, 0.8, 0.7, 0.8, 0.95, 1][f - Frame.flip]; return P(o, o)
        case ..<Frame.sag: return P(1, 1)
        case ..<Frame.wrap: let o: Float = [1, 0.92, 0.8, 0.68, 0.55][f - Frame.sag]; return P(o, o)
        case ..<Frame.rest: let k = f - Frame.wrap; return P([0.55, 0.55, 0.55, 0.45, 0.4][k], [0.45, 0.4, 0.4, 0.4, 0.4][k])
        default: return P(0.5, 0.5)
        }
    }

    private func tell(_ dt: Float, _ eager: Float) {
        let o = held + off, f = frame, hangs = f >= Frame.hero, pod = f >= Frame.pod && f < Frame.open
        let open = spread(f)
        wide += (P(max(open.x, 0), max(open.y, 0)) - wide) * (begun ? min(1, dt * 24) : 1)
        func now(_ i: Int) -> P {
            // A wing shut round it has no marks: one that stands for it, down its own side.
            let m = mark(f, i)
            guard m == P(0, 0) else { return m }
            let side: Float = i < 7 ? 1 : -1
            return hangs ? P(side * [7, 7, 6, 5][(i - 3) % 4], [19, 7, 9, 11][(i - 3) % 4]) : P(-side * 3, pod ? -5 : 1)
        }
        let ease: Float = begun ? min(1, dt * 34) : 1
        soft.0 += (now(3) - soft.0) * ease; soft.1 += (now(4) - soft.1) * ease; soft.2 += (now(5) - soft.2) * ease; soft.3 += (now(6) - soft.3) * ease
        soft.4 += (now(7) - soft.4) * ease; soft.5 += (now(8) - soft.5) * ease; soft.6 += (now(9) - soft.6) * ease; soft.7 += (now(10) - soft.7) * ease
        begun = true
        let sh = hangs ? P(3, 13) : P(0, 0), sf = hangs ? P(-3, 13) : P(0, 0), q = answered < 0 ? at + off : o
        var b = PixelBatGarden.Bat()
        b.middle = o + (hangs ? P(0, 10) : P(0, 0)); b.nose = o + mark(f, 1); b.rump = o + (pod ? P(0, 0) : mark(f, 2))
        b.near = .init(shoulder: q + sh, wrist: q + soft.0, tips: (q + soft.1, q + soft.2, q + soft.3), open: wide.x)
        b.far = .init(shoulder: q + sf, wrist: q + soft.4, tips: (q + soft.5, q + soft.6, q + soft.7), open: open.y < 0 ? -1 : wide.y)
        b.nearDrawn = .init(shoulder: o + sh, wrist: o + now(3), tips: (o + now(4), o + now(5), o + now(6)), open: wide.x)
        b.farDrawn = .init(shoulder: o + sf, wrist: o + now(7), tips: (o + now(8), o + now(9), o + now(10)), open: open.y < 0 ? -1 : wide.y)
        b.glass = glass
        garden.step(dt: dt, bat: b, slide: slide, eager: eager)
        if let talk { garden.hear(talk.voice, at: o.x - 5) }
    }

    // MARK: The field

    var field: [Float] {
        if stale {
            stale = false
            let o = held + off, g = garden, f = frame, l = over, p = overAt, s = sway
            store.withUnsafeMutableBufferPointer { b in
                b[0] = 1; b[1] = Float(f); b[2] = o.x; b[3] = o.y
                b[4] = Float(l); b[5] = l == Frame.sip ? p.x : 0; b[6] = l == Frame.sip ? p.y : 0; b[7] = s
                g.write(into: b.baseAddress!, at: Self.head, grid: Self.gridAt)
            }
        }
        return store
    }

    /// Reduce Motion: it hangs from its branch, wings folded, the flower open beside it.
    static func settled(size: SIMD2<Float>) -> [Float] {
        let s = IslandPixelBatSim(size: size)
        s.garden.rest()
        return s.hanging()
    }

    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let s = IslandPixelBatSim(talkingIn: size)
        s.garden.branch = P(s.place - PixelBatGarden.gripAlong, PixelBatGarden.branchAt.y)
        s.garden.voice = .level(voice, row: 50, from: 12, to: Int(s.place) - 24)
        return s.hanging()
    }

    private func hanging() -> [Float] {
        let s = self
        s.garden.rest()
        s.answered = 100; s.landed = true
        s.frame = Frame.rest; s.held = s.garden.grip + P(0, 1); s.off = P(0, 0)
        s.tell(0, 0)
        s.garden.rest()
        s.stale = true
        return s.field
    }
}

/// The night garden the bat flies through, and the light it leaves in it: flowers that hang closed
/// in the dark and open as it brushes past, a vine that swings after it, the gold dust shaken from
/// its fur and wingtips, a moth, and at the end the branch it hangs from and the last flower.
///
/// It draws nothing of the bat. Each step it is told where the bat is (Bat) and how fast the garden
/// slides by; when the field is read it writes its part of it (write), which ng_behind and ng_bat
/// read (IslandPixelBat.metal). All in art pixels of the whole frame, y down. Nothing is allocated
/// after init, and nothing is random: the same turn always looks the same.
///
/// Its part of the field, `size` floats and then the grid, `cells`:
///   1 how many things are set out   2 how much the wings show as stained glass   3 how far out
///   along the skin the fold of light has run   4 how far the branch dips   5 how lit the stems are
///   6 whether the flower at its nose is in front of the far wing
///   8  lamps: 6 of (x, y, strength, reach); the first is the bat's own wings
///   32 wings: 2 of (shoulder, wrist, open, 0, three fingertips front to back); open -1 for no wing
///   56 things: 26 of (x, y, frame, glow); a glow under 0 is how far it is gone
///   grid: 153 x 42 from row 27, a grain of dust 1 to 5 plus 8, 16 or 24 for a stem
final class PixelBatGarden {
    static let size = 160, columns = 153, rows = 42, top = 27
    typealias P = SIMD2<Float>

    struct Wing {
        var shoulder = P(0, 0), wrist = P(0, 0)
        /// The three long fingers' tips, front to back.
        var tips = (P(0, 0), P(0, 0), P(0, 0))
        /// 0 folded shut to 1 wide open; under 0, there is no wing to be seen.
        var open: Float = 1
    }
    struct Bat {
        var middle = P(72, 48), nose = P(86, 46), rump = P(62, 50)
        var near = Wing(), far = Wing()
        /// How strongly the wings show their panes, 0 to 1: the banked turn.
        var glass: Float = 0
        /// The wings as they are drawn this moment, for the light in them. The two above move smoothly
        /// between one drawing and the next, for the dust.
        var nearDrawn = Wing(), farDrawn = Wing()
    }

    /// Where each piece's frames start (ng_frames), and how many it has.
    private static let starAt = 0, starFrames = 8
    private static let trumpetAt = 8, trumpetFrames = 8
    private static let tasselAt = 16, tasselFrames = 8
    private static let lastAt = 24, lastFrames = 10
    private static let bellAt = 34, bellFrames = 4
    private static let leafAt = 38, leafFrames = 7
    private static let leafletAt = 45, leafletFrames = 7
    private static let figAt = 52, figFrames = 1
    private static let mothAt = 53, mothFrames = 4
    private static let branchStart = 57, branchFrames = 1

    /// The frame's columns: 153 in the island, the bar's in the message bar.
    let wide: Int
    init(columns: Int) { wide = columns }

    // MARK: The voice

    /// The voice in the message bar, laid along the garden; nil in the island.
    var voice: TalkTrail?
    /// How far the garden has gone by, art pixels.
    private var past: Double = 0
    /// How far the voice reaches over and under the bat's path at its loudest, and the last row of it.
    private static let voiceReach: Float = 15, voiceFoot = 64

    /// What's being said, as the bat leaves `x` behind.
    func hear(_ said: Float, at x: Float) {
        voice?.lay(said, row: 50 + (bat.middle.y - 50) * 0.4, to: Int(x) + Int(past.rounded(.down)))
    }

    /// Dust shaken loose by your voice: a veil with a lit top edge as high as you were loud, and
    /// threads of it falling away below, each its own length. It thins and settles as it goes back, so a word
    /// keeps its shape and is only dust in the end. Between words the fur sheds its own fine line.
    private func veil(_ g: UnsafeMutablePointer<Float>, _ voice: TalkTrail) {
        let front = max(bat.middle.x - 5, 1), world = Int(past.rounded(.down))
        func luck(_ a: Int, _ b: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Float((h ^ (h >> 16)) & 1023) / 1023
        }
        func grain(_ x: Int, _ y: Int, _ v: Int) {
            guard v > 0, y >= Self.top, y <= Self.voiceFoot else { return }
            let i = (y - Self.top) * wide + x
            g[i] = Float(min(v, x < 3 ? 1 : 5) + (Int(g[i]) >> 3) * 8)
        }
        for x in 0..<wide {
            guard let laid = voice.soft(x + world) else { continue }
            let away = front - Float(x), old = min(max(away / front, 0), 1), column = x + world
            let middle = laid.row, n = laid.said * min(max(away / 9, 0), 1) * Self.voiceReach
            // It sinks as it goes back, and the finest grains sink the furthest.
            let sunk = 5 * old * old
            if n < 1.5 {
                if luck(column, 3) > 0.35 + 0.6 * old { grain(x, Int((middle + sunk).rounded()) + (luck(column, 5) > 0.6 ? 1 : 0), old < 0.3 ? 3 : old < 0.7 ? 2 : 1) }
                continue
            }
            // Each column falls as a strand of its own length, so the veil's hem is all threads.
            let own = luck(column, 7), strand = own * own, long = n * (0.35 + 1.5 * strand)
            let top = Int((middle - n + sunk).rounded()), foot = min(Int((middle - n + long + sunk).rounded()), Self.voiceFoot)
            for y in top...max(top, foot) {
                let down = Float(y - top) / max(long, 1), row = y - Int(sunk.rounded())
                let keeps = (y == top ? 1 : 0.92 - 0.5 * down) * (1 - 0.8 * old)
                guard luck(column, row + 200) < keeps else { continue }
                grain(x, y, (y - top < 2 ? 5 : down < 0.4 ? 4 : down < 0.75 ? 3 : 2) - Int(old * 2.2))
            }
        }
    }

    // MARK: Flowers

    private struct Flower {
        var on = false
        /// The middle of its open face, and which kind: 0 queen of the night, 1 trumpet, 2 baobab.
        var x: Float = 0, y: Float = 0
        var kind = 0
        /// Seconds since it began to open; under 0, still a bud.
        var since: Float = -1
        var sway: Float = 0, swing: Float = 0
        /// Where its stem comes from, across from the flower, and which side its leaves are on.
        var lean: Float = 0, side: Float = 1
    }
    /// From a flower's corner to its open face, and to where its stem joins: the drawings' own.
    private static let face: [P] = [P(14, 13), P(11, 19), P(12, 15)], neck: [P] = [P(16, 5), P(15, 1), P(13, 4)]
    private var flowers = [Flower](repeating: Flower(), count: 7)
    private var toNext: Float = 34, planted = 0
    private static let kinds = [0, 1, 2, 0, 2, 1, 0, 1], heights: [Float] = [46, 54, 49, 47, 50, 55, 46, 53]

    // MARK: The vine

    private static let links = 15
    private var vine = [P](repeating: P(0, 0), count: 15), vineWas = [P](repeating: P(0, 0), count: 15)
    private var vineOn = false
    private var bells: SIMD3<Float> = [-1, -1, -1]

    // MARK: Dust

    private static let grains = 448
    private var at = [P](repeating: P(0, 0), count: 448), going = [P](repeating: P(0, 0), count: 448)
    /// Seconds old, seconds it lasts (0 for none), and its thread: 0 near tip, 1 far tip, 2 the fur,
    /// 4 and up on its own; 8 more where a thread begins; and 16 for each layer down in the veil.
    private var old = [Float](repeating: 0, count: 448), lasts = [Float](repeating: 0, count: 448)
    private var thread = [UInt8](repeating: 4, count: 448)
    private var sinks = [Float](repeating: 6, count: 448), veil: Float = 0
    private var newest = 0, half = 0
    private var lastBody = P(0, 0), shed = SIMD4<Int32>(0, 0, 0, 0), seam = [Bool](repeating: true, count: 4)
    private var last = [P](repeating: P(0, 0), count: 3), owed = SIMD4<Float>(0, 0, 0, 0)
    private var whirl = [P](repeating: P(0, 0), count: 4), whirlTurn = SIMD4<Float>(0, 0, 0, 0), whirlAge = SIMD4<Float>(9, 9, 9, 9)
    private var whirlNext = 0, opening = false

    /// Where grains leave from round their place, and which way: sixteen of them, in no order.
    private static let loose: [Float] = [0.1, -0.8, 0.5, 0.9, -0.3, -1, 0.7, 0, -0.6, 1, 0.3, -0.4, 0.8, -0.1, -0.9, 0.4]

    // MARK: The rest

    /// 1 while the bat drinks: the flower at its nose is drawn over its far wing.
    var before: Float = 0
    /// 1 while it tumbles: the fur's dust flies wide of its path, or it would draw a ring.
    var spun: Float = 0
    private var bat = Bat()
    private var started = false
    private var fold: Float = 60, wind: Float = 0, count = 0
    private var moth = P(0, 0), mothOn: Float = 0, mothClock: Float = 0
    /// Seconds since the answer, -1 while it works.
    private(set) var ending: Float = -1
    private var branchX: Float = 200, dip: Float = 0, dipping: Float = 0, bud: Float = -1
    private var hush: Float = 1
    /// Where the branch's left end comes to rest, its top row there, and where along it things hang.
    static let branchAt = P(40, 31), gripAlong: Float = 22, flowerAlong: Float = 54

    /// Where the branch comes to rest here: further along in the message bar's still picture.
    var branch = PixelBatGarden.branchAt

    /// Where they will hold, with the branch come to rest.
    static let hold = P(branchAt.x + gripAlong, branchAt.y + 9)
    /// Where the bat's feet hold the branch now, with its dip: draw them here.
    var grip: P { P(branchX + Self.gripAlong, Self.branchAt.y + 8 + bend(Self.gripAlong)) }
    /// The middle of the last flower's face.
    var lastFlower: P { P(branchX + Self.flowerAlong, Self.branchAt.y + 22 + bend(Self.flowerAlong)) }
    private func bend(_ along: Float) -> Float {
        let u = 1 - along / 112
        return (dip * u * u * 1.35).rounded()
    }

    /// The face of the nearest bud still closed ahead of `x`, for the bat to go to.
    func nextBud(after x: Float) -> P? {
        var best: P?
        for f in flowers where f.on && f.since < 0 && f.x > x && f.x < (best?.x ?? 999) { best = P(f.x, f.y) }
        return best
    }
    /// A bud to drink from: the next one past `x`, and if it is still in the dark, one of the great
    /// white ones, hung where the bat can reach into it.
    func offer(past x: Float) -> P {
        var best = -1
        for i in flowers.indices where flowers[i].on && flowers[i].since < 0 && flowers[i].x > x && (best < 0 || flowers[i].x < flowers[best].x) { best = i }
        if best < 0 { plant(at: 168); best = flowers.lastIndex { $0.on && $0.x == 168 } ?? 0; toNext = max(toNext, 40) }
        if flowers[best].x > 118 { flowers[best].kind = 0; flowers[best].y = 47 }
        return P(flowers[best].x, flowers[best].y)
    }

    /// Where along the frame the vine hangs lowest; far off to the left when there is none.
    var vineMiddle: Float { vineOn ? vine[Self.links / 2].x : -99 }

    /// A hanging vine comes in from the right, to be skimmed under.
    func hangVine() {
        guard !vineOn, ending < 0 else { return }
        vineOn = true
        bells = [-1, -1, -1]
        for i in 0..<Self.links {
            let u = Float(i) / Float(Self.links - 1)
            vine[i] = P(162 + 58 * u, 25 + 19 * 4 * u * (1 - u))
            vineWas[i] = vine[i]
        }
    }

    /// Dust shaken loose all at once, `count` grains from round `p`: a tumble, a landing.
    func shake(at p: P, count n: Int, wide: Float = 9) {
        for i in 0..<n {
            let a = Float(i) * 2.39996, r = wide * (0.35 + 0.65 * Float((i * 7) % n) / Float(n))
            let d = P(cos(a), sin(a) * 0.7)
            add(p + d * r, d * 16 + P(0, -4), 0.9 + 0.8 * Float((i * 5) % 11) / 11, 4)
        }
    }

    /// The answer has come. The garden slides away under it and the branch comes in; from now on
    /// step ignores the slide it is given.
    func answer() {
        guard ending < 0 else { return }
        ending = 0
        branchX = Self.branchAt.x + Self.travel
    }
    private static let travel: Float = 118, arrives: Float = 0.76
    /// How far the garden has slid since the answer, art pixels: move the bat's own things with it.
    static func slid(_ t: Float) -> Float {
        let u = min(max(t / arrives, 0), 1)
        return travel * u * u * (3 - 2 * u)
    }
    /// The feet close on the bark: the branch dips, dust falls, and light runs out along the wings.
    func caught() { dipping += 36; fold = 0 }

    /// Everything still, the last flower open, for Reduce Motion.
    func rest() {
        ending = 100
        branchX = branch.x
        bud = 10; dip = 0; dipping = 0; vineOn = false; fold = 60; mothOn = 0; hush = 0
        for i in flowers.indices { flowers[i].on = false }
        for i in lasts.indices { lasts[i] = 0 }
    }

    // MARK: Step

    /// `slide` is how fast the garden goes by, `eager` 0 to 1 how long the bat has been searching:
    /// flowers come closer together and stay lit longer.
    func step(dt: Float, bat now: Bat, slide given: Float, eager: Float) {
        var slide = given
        if ending >= 0 {
            let before = Self.slid(ending)
            ending += dt
            slide = (Self.slid(ending) - before) / dt
            branchX = Self.branchAt.x + Self.travel - Self.slid(ending)
            hush = max(0, 1 - ending / 0.5)
            dipping += (-158 * dip - 5.6 * dipping) * dt
            dip += dipping * dt
            if ending > 0.6, hush <= 0 { vineOn = false; for i in flowers.indices { flowers[i].on = false } }
            if ending > 1.45 { bud = max(bud, 0) + dt }
        }
        if !started { started = true; bat = now; seed(slide) }
        let went = slide * dt
        if dt > 0 { past += Double(went) }
        let moved = (now.middle - bat.middle) / max(dt, 0.001) + P(slide, 0)
        beat(now, dt)
        bat = now
        grow(dt, went, slide, eager, moved)
        if vineOn { swing(dt, went, moved) }
        blow(dt, went, slide)
        flutter(dt, went)
    }

    /// The first moment: a bud already hanging just ahead, one open and one further off, so the
    /// first seconds have flowers in them.
    private func seed(_ slide: Float) {
        for i in 0..<3 { last[i] = tip(i) }
        if voice != nil {
            // In the message bar they're further apart, so the voice has the dark to itself.
            for x in stride(from: Float(70), to: Float(wide) + 24, by: Self.apart) { plant(at: x) }
            toNext = Self.apart - (Float(wide) + 23 - 70).truncatingRemainder(dividingBy: Self.apart)
            return
        }
        plant(at: 104); plant(at: 158)
        toNext = 26
    }

    private static let apart: Float = 96

    private func plant(at x: Float) {
        guard let i = flowers.firstIndex(where: { !$0.on }) else { return }
        let n = planted % 8
        planted += 1
        flowers[i] = Flower(on: true, x: x, y: Self.heights[n], kind: Self.kinds[n], since: -1, sway: 0, swing: 0,
                            lean: [7, -5, 9, 4, -8, 6, -4, 8][n], side: n % 2 == 0 ? 1 : -1)
    }

    private func grow(_ dt: Float, _ went: Float, _ slide: Float, _ eager: Float, _ moved: P) {
        toNext -= went
        if toNext <= 0, ending < 0 {
            if vineOn, vine[Self.links - 1].x > 150 { toNext = 6 } else {
                plant(at: Float(wide) + 23)
                toNext += voice != nil ? Self.apart : max(26, (58 - 26 * eager + [0, 9, -6, 4, -3][planted % 5]))
            }
        }
        for i in flowers.indices where flowers[i].on {
            flowers[i].x -= went
            if flowers[i].x < -20 { flowers[i].on = false; continue }
            // It opens as the bat's head goes by, or for a wing that brushes it.
            let ahead = flowers[i].x - bat.nose.x
            if flowers[i].since >= 0 { flowers[i].since += dt } else if ending < 0, ahead < (before > 0 ? 16 : 9) { flowers[i].since = 0 }
            // The air the bat pushes sets it swinging.
            let d = P(flowers[i].x, flowers[i].y) - bat.middle
            let push = max(0, 1 - simd_length(d) / 30)
            flowers[i].swing += (push * (moved.x * 1.5 + wind * 26) - 46 * flowers[i].sway - 2.6 * flowers[i].swing) * dt
            flowers[i].sway += flowers[i].swing * dt
        }
    }

    private func swing(_ dt: Float, _ went: Float, _ moved: P) {
        let n = Self.links
        for i in 0..<n { vine[i].x -= went; vineWas[i].x -= went }
        if vine[n - 1].x < -12 { vineOn = false; return }
        for i in 1..<(n - 1) {
            let v = (vine[i] - vineWas[i]) * (1 - 1.1 * dt)
            vineWas[i] = vine[i]
            // The bat draws it along behind.
            let d = vine[i] - (bat.middle - P(6, 2))
            let push = max(0, 1 - simd_length(d * P(1, 1.1)) / 20)
            vine[i] += v + (P(0, 120) + push * P(moved.x * 5.5, wind * 130 - 30)) * dt * dt
        }
        let long: Float = 5.1
        for _ in 0..<3 {
            for i in 0..<(n - 1) {
                var d = vine[i + 1] - vine[i]
                let l = max(simd_length(d), 0.01)
                d *= (l - long) / l
                if i == 0 { vine[1] -= d } else if i == n - 2 { vine[n - 2] += d } else { vine[i] += d * 0.5; vine[i + 1] -= d * 0.5 }
            }
        }
        for k in 0..<3 {
            if bells[k] >= 0 { bells[k] += dt } else if ending < 0, vine[4 + 3 * k].x < bat.nose.x + 2 { bells[k] = 0 }
        }
    }

    // MARK: The light and the dust

    private func tip(_ k: Int) -> P {
        switch k {
        case 0: return bat.near.tips.0
        case 1: return bat.far.tips.0
        default: return bat.rump + P(-2, 1.4 * sin(veil * 5))
        }
    }

    /// Follows the wings: when they have swept down and turn, a whirl is left behind each tip and a
    /// fold of light starts out from the shoulder.
    private func beat(_ now: Bat, _ dt: Float) {
        let lift = (bat.near.tips.0.y - now.near.tips.0.y) / max(dt, 0.001)
        wind += (max(-1, min(1, -lift / 160)) - wind) * min(1, dt * 14)
        fold += 74 * dt
        // Past the turn of the beat by a clear margin, so the smallest tremble never counts as one.
        let up = opening ? lift > -12 : lift > 12
        if up != opening {
            opening = up
            if !up { fold = 2 }
            if ending < 0 || ending < 1 {
                whirl[whirlNext] = now.near.tips.1
                whirlTurn[whirlNext] = up ? 520 : -430
                whirlAge[whirlNext] = 0
                whirlNext = (whirlNext + 1) % 4
            }
        }
    }

    private func add(_ p: P, _ v: P, _ life: Float, _ kind: UInt8, _ falls: Float = 6) {
        newest = (newest + 1) % Self.grains
        at[newest] = p; going[newest] = v; old[newest] = 0; lasts[newest] = life; thread[newest] = kind; sinks[newest] = falls
    }

    private func blow(_ dt: Float, _ went: Float, _ slide: Float) {
        for k in 0..<4 {
            whirl[k].x -= went
            whirl[k].y += 5 * dt
            whirlAge[k] += dt
        }
        // Half the grains one step, half the next: what is left of a step is carried by their own way.
        var f0: Float = 0, f1: Float = 0, f2: Float = 0, f3: Float = 0
        func force(_ k: Int) -> Float { whirlAge[k] < 1.6 ? whirlTurn[k] * (1 - whirlAge[k] / 1.6) : 0 }
        f0 = force(0); f1 = force(1); f2 = force(2); f3 = force(3)
        let x0 = whirl[0].x, x1 = whirl[1].x, x2 = whirl[2].x, x3 = whirl[3].x
        let y0 = whirl[0].y, y1 = whirl[1].y, y2 = whirl[2].y, y3 = whirl[3].y
        half = 1 - half
        let phase = half, n = Self.grains, step2 = 2 * dt, gone = went * 2, ease = min(1, 10 * dt)
        // Whatever still drifts when the bat has settled is gone by 2.6 s, for the last still pose.
        let cap: Float = ending >= 1.2 && ending < 3.4 ? max(0, 2.6 - ending) : 99
        // Plain numbers here, not vectors: a Debug build runs this 120 times a second as well.
        at.withUnsafeMutableBytes { at in
            going.withUnsafeMutableBytes { going in
                old.withUnsafeMutableBufferPointer { old in
                    lasts.withUnsafeMutableBufferPointer { lasts in
                        sinks.withUnsafeBufferPointer { sinks in
                            let p = at.baseAddress!.assumingMemoryBound(to: Float.self)
                            let v = going.baseAddress!.assumingMemoryBound(to: Float.self)
                            let old = old.baseAddress!, lasts = lasts.baseAddress!, sinks = sinks.baseAddress!
                            var i = phase
                            while i < n {
                                if lasts[i] > 0 {
                                    let age = old[i] + step2, x = p[2 * i], y = p[2 * i + 1]
                                    old[i] = age
                                    if lasts[i] - age > cap { lasts[i] = age + cap }
                                    if age >= lasts[i] || x < 0 || y > 67 { lasts[i] = 0 } else {
                                        let a0 = x0 - x, b0 = y0 - y, a1 = x1 - x, b1 = y1 - y
                                        let a2 = x2 - x, b2 = y2 - y, a3 = x3 - x, b3 = y3 - y
                                        let g0 = f0 / (a0 * a0 + b0 * b0 + 22), g1 = f1 / (a1 * a1 + b1 * b1 + 22)
                                        let g2 = f2 / (a2 * a2 + b2 * b2 + 22), g3 = f3 / (a3 * a3 + b3 * b3 + 22)
                                        let u = -(g0 * b0 + g1 * b1 + g2 * b2 + g3 * b3) - 11
                                        let w = g0 * a0 + g1 * a1 + g2 * a2 + g3 * a3 + sinks[i]
                                        let vx = v[2 * i] + (u - v[2 * i]) * ease, vy = v[2 * i + 1] + (w - v[2 * i + 1]) * ease
                                        v[2 * i] = vx; v[2 * i + 1] = vy
                                        p[2 * i] = x + vx * step2 - gone; p[2 * i + 1] = y + vy * step2
                                    }
                                }
                                i += 2
                            }
                        }
                    }
                }
            }
        }
        // New dust: a grain for every pixel or so a tip has gone through the air makes the lit top
        // edge of a veil, and fewer and fewer sink away below it, so it is fine at the hem and
        // comes apart as it drifts and curls. How fast it opens comes and goes: those are its
        // folds. The fur sheds it all the while, the wings a curtain a beat, only as they sweep
        // down and only behind the head, so the dark ahead stays clear.
        veil += dt
        let live = ending < 0 ? Float(1) : max(0, 1 - max(0, ending - 0.35) / 0.35)
        let part = 3.4 + 2.8 * sin(veil * 3.3)
        for k in 0..<3 {
            let now = tip(k), body = bat.middle
            var from = last[k]
            let sinking = now.y - body.y > from.y - lastBody.y + 0.02
            from.x -= went
            let far = simd_length(now - from)
            last[k] = now
            guard live > 0.05, far < 30, k == 2 || (sinking && now.x < bat.middle.x - 2 && (k == 0 ? bat.near : bat.far).open > 0.35) else { owed[k] = 0; seam[k] = true; continue }
            // Going fast it thins out, or it would draw a rope.
            let every: Float = 1.25 * (1 + max(0, slide - 45) / 28) / live
            let deep = k == 2 ? 5 : 3
            owed[k] += far
            while owed[k] >= every {
                owed[k] -= every
                let u = 1 - owed[k] / max(far, 0.001), p = from + (now - from) * max(0, u)
                shed[k] = (shed[k] + 1) % 12
                let n = Int(shed[k])
                for layer in 0..<deep where (n + layer) % [1, 2, 3, 4, 6][layer] == 0 {
                    // Which grains last is fixed by where they are in the cloth, so nothing flickers.
                    let life: Float = layer == 0 ? [2.0, 0.55, 1.1, 0.7][n % 4] : 1.55 - 0.17 * Float(layer) + (n % 4 == 0 ? 0.35 : 0)
                    let l = Float(layer), down = l * part
                    // Never strung on a line: each grain leaves a little to one side of the last.
                    let r = P(Self.loose[(newest * 7 + layer * 3) % 16], Self.loose[(newest * 5 + 9) % 16])
                    add(p + r * (k == 2 ? 0.75 + 2.2 * spun : 0.75) + (k == 2 ? P(0, l * 0.8) : P(-l, 0)), (k == 2 ? P(0, down) : P(-down * 0.8, 2)) + r * 6, life * (k == 1 ? 0.8 : 1),
                        UInt8(k) + (layer == 0 ? 0 : 4) + UInt8(layer) << 4 + (seam[k] ? 8 : 0), 3 + down * 0.9)
                }
                seam[k] = false
            }
        }
        lastBody = bat.middle
        // What falls from the last flower while it opens, and now and then after.
        if ending > 0, bud > 0.35, bud < 0.36 + dt { for k in 0..<7 { add(lastFlower + P(Float(k * 3) - 9, 4 + Float(k % 3)), P(Float(k) - 3, 3), 0.42 + 0.05 * Float(k % 3), 4) } }
    }

    /// The moth: it finds an open flower, goes round it, and comes back to the last one.
    private func flutter(_ dt: Float, _ went: Float) {
        mothClock += dt
        var goal: P?
        if ending < 0 {
            for f in flowers where f.on && f.since > 0.9 && f.x > 14 && f.x < bat.rump.x - 4 { goal = P(f.x, f.y) }
        } else if ending > 4 { goal = lastFlower + P(4, 0) }
        moth.x -= went * 0.55
        guard let goal else { mothOn = max(0, mothOn - dt * 2.5); return }
        if mothOn <= 0 { moth = goal + P(ending < 0 ? -26 : 34, -9) }
        mothOn = min(1, mothOn + dt * 1.6)
        let a = mothClock * 2.1
        let to = goal + P(cos(a) * 15, sin(a * 1.6) * 7 - 4)
        moth += (to - moth) * min(1, dt * 2.2)
    }

    // MARK: Writing it down

    private func put(_ f: UnsafeMutablePointer<Float>, _ x: Float, _ y: Float, _ frame: Int, _ glow: Float) {
        guard count < 26 else { return }
        let o = 56 + count * 4
        f[o] = x.rounded(); f[o + 1] = y.rounded(); f[o + 2] = Float(frame); f[o + 3] = glow
        count += 1
    }

    /// A flower's own light `s` seconds after it began to open: quick to come, slow to go.
    private static func glow(_ s: Float) -> Float {
        guard s > 0.12 else { return 0 }
        let up = min(1, (s - 0.12) / 0.4)
        return up * (0.45 + 0.55 * exp(-max(0, s - 0.6) / 1.7))
    }

    func write(into f: UnsafeMutablePointer<Float>, at start: Int, grid: Int) {
        let g = f + grid, f = f + start
        f.update(repeating: 0, count: Self.size)
        g.update(repeating: 0, count: wide * Self.rows)
        count = 0
        f[2] = bat.glass; f[3] = fold; f[4] = dip; f[5] = ending < 0 ? 1 : hush; f[6] = before
        lamp(f, 0, bat.middle, 0.62 + 0.3 * max(bat.near.open, 0), 58)
        wing(f + 32, bat.nearDrawn); wing(f + 44, bat.farDrawn)
        var lamps = 1
        if ending >= 0, branchX < Float(wide) {
            if mothOn > 0, ending > 4 { put(f, moth.x - 3, moth.y - 2, Self.mothAt + Int(mothClock * 11) % 4, mothOn - 1) }   // in front of the last flower
            let s = min(1, max(0, (bud - 0.1) / 0.55)) * 0.70, n = bud < 0 ? 0 : min(9, Int(bud / 0.72 * 9))
            let c = lastFlower
            put(f, c.x - 15, c.y - 14, Self.lastAt + n, s)
            if s > 0 { lamp(f, lamps, c, min(1, s * 1.45), 66); lamps += 1 }
            let neck = P(c.x + 1, c.y - 9), root = P(branchX + Self.flowerAlong + 4, Self.branchAt.y + 9 + bend(Self.flowerAlong))
            stalk(g, root, P(neck.x + 2, root.y + 1), neck, 2)
            put(f, branchX + 66, Self.branchAt.y + 9 + bend(66), Self.leafAt + 4, 0)
            put(f, branchX + 31, Self.branchAt.y + 6 + bend(31), Self.leafletAt + 4, 0)
            put(f, branchX - 6, Self.branchAt.y + 7 + bend(6), Self.leafletAt + 2, 0)
            put(f, branchX, Self.branchAt.y, Self.branchStart, 0)
        }
        // Nearest the bat first, so the lamps go to what lights it.
        for i in flowers.indices where flowers[i].on {
            let w = flowers[i]
            let s = w.since < 0 ? 0 : Self.glow(w.since) * hush * max(0, min(1, (w.x - 12) / 24))
            if s > 0.04, lamps < 6 { lamp(f, lamps, P(w.x + w.sway, w.y), min(1, s * 1.1), 34); lamps += 1 }
            bloom(f, g, w, s)
        }
        if vineOn { garland(f, g) }
        // Behind the flowers: it is lit by them and never in front of one.
        if mothOn > 0, ending <= 4 { put(f, moth.x - 3, moth.y - 2, Self.mothAt + Int(mothClock * 11) % 4, mothOn - 1) }
        f[1] = Float(count)
        if let voice { veil(g, voice) } else { dust(g) }
    }

    private func lamp(_ f: UnsafeMutablePointer<Float>, _ i: Int, _ p: P, _ s: Float, _ reach: Float) {
        let o = 8 + i * 4
        f[o] = p.x; f[o + 1] = p.y; f[o + 2] = s; f[o + 3] = reach
    }
    private func wing(_ f: UnsafeMutablePointer<Float>, _ w: Wing) {
        f[0] = w.shoulder.x; f[1] = w.shoulder.y; f[2] = w.wrist.x; f[3] = w.wrist.y; f[4] = w.open
        f[6] = w.tips.0.x; f[7] = w.tips.0.y; f[8] = w.tips.1.x; f[9] = w.tips.1.y; f[10] = w.tips.2.x; f[11] = w.tips.2.y
    }

    private func bloom(_ f: UnsafeMutablePointer<Float>, _ g: UnsafeMutablePointer<Float>, _ w: Flower, _ s: Float) {
        let sway = w.sway.rounded()
        let corner = P(w.x + sway, w.y) - Self.face[w.kind]
        let n = w.since < 0 ? 0 : min(7, Int(w.since / 0.6 * 7))
        // On its way out at the left the last of it, seen by the bat's own light, goes too.
        let gone = (ending < 0 ? Float(1) : hush) * max(0, min(1, (w.x + 2) / 16)) - 1
        put(f, corner.x, corner.y, w.kind * 8 + n, gone < 0 ? (s > 0 ? s : gone) : s)
        // Its stem, from the dark above in one soft bend, and the leaves on it.
        let end = corner + Self.neck[w.kind], root = P(w.x + w.lean, 26), mid = P((root.x + end.x) / 2 + w.lean * 0.5, (root.y + end.y) / 2)
        stalk(g, root, mid, end, 1)
        let q = curve(root, mid, end, 0.55)
        let swing = max(-1, min(1, Int((w.sway * 0.5).rounded())))
        if w.side > 0 { put(f, q.x - 8, q.y - 1, Self.leafAt + 4 + swing, gone) } else { put(f, q.x - 6, q.y - 1, Self.leafletAt + 1 + swing, gone) }
        if w.kind == 1 { let r = curve(root, mid, end, 0.8); put(f, r.x - 6, r.y - 1, Self.leafletAt + (w.side > 0 ? 1 : 5) + swing, gone) }
        if w.kind == 2 { let r = curve(root, mid, end, 0.25); put(f, r.x - 3 + w.side * 4, r.y, Self.figAt, gone) }
    }

    private func curve(_ a: P, _ b: P, _ c: P, _ t: Float) -> P { a * (1 - t) * (1 - t) + b * 2 * t * (1 - t) + c * t * t }
    private func stalk(_ g: UnsafeMutablePointer<Float>, _ a: P, _ b: P, _ c: P, _ tone: Int) {
        var x = -999
        let n = max(2, Int(abs(c.y - a.y)) + Int(abs(c.x - a.x)))
        for i in 0...n {
            let p = curve(a, b, c, Float(i) / Float(n))
            let px = Int(p.x.rounded(.down)), py = Int(p.y.rounded(.down)) - Self.top
            if px == x, py < 0 { continue }
            x = px
            if px >= 0, px < wide, py >= 0, py < Self.rows { g[py * wide + px] = Float(8 * tone) }
        }
    }

    private func garland(_ f: UnsafeMutablePointer<Float>, _ g: UnsafeMutablePointer<Float>) {
        for i in 0..<(Self.links - 1) { line(g, vine[i], vine[i + 1], 24) }
        let gone = ending < 0 ? Float(0) : hush - 1
        for k in 0..<3 {
            let p = vine[4 + 3 * k], s = bells[k] < 0 ? 0 : Self.glow(bells[k] + 0.1) * hush * max(0, min(1, (p.x - 6) / 22))
            put(f, p.x - 3, p.y, Self.bellAt + (bells[k] < 0 ? 0 : min(3, Int(bells[k] / 0.3 * 3))), gone < 0 ? (s > 0 ? s : gone) : s)
        }
        for (k, i) in Self.leafLinks.enumerated() {
            let p = vine[i], v = (vine[i] - vineWas[i]).x * 120
            let lean = max(0, min(6, 3 + (k % 2 == 0 ? 1 : -1) + Int((-v / 18).rounded())))
            if k % 2 == 0 { put(f, p.x - 8, p.y - 1, Self.leafAt + lean, gone) } else { put(f, p.x - 6, p.y - 1, Self.leafletAt + lean, gone) }
        }
    }
    private static let leafLinks = [2, 5, 9, 12]

    private func line(_ g: UnsafeMutablePointer<Float>, _ a: P, _ b: P, _ v: Float) {
        let n = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y)).rounded(.up)))
        for i in 0...n {
            let p = a + (b - a) * (Float(i) / Float(n))
            let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down)) - Self.top
            if x >= 0, x < wide, y >= 0, y < Self.rows { g[y * wide + x] = v }
        }
    }

    /// Dust: each grain one whole pixel, bright as it leaves and down a step at a time. While it is
    /// new, a dim thread still joins it to the one shaken loose before it.
    private func dust(_ g: UnsafeMutablePointer<Float>) {
        at.withUnsafeBufferPointer { at in
            var before = (P(-99, 0), P(-99, 0), P(-99, 0), P(-99, 0))
            withUnsafeMutablePointer(to: &before) { b in
                b.withMemoryRebound(to: P.self, capacity: 4) { before in
                    for j in 1...Self.grains {
                        let i = (newest + j) % Self.grains
                        guard lasts[i] > 0 else { continue }
                        let p = at[i], age = old[i], k = Int(thread[i] & 7), layer = Int(thread[i] >> 4)
                        if k < 4 {
                            let d = p - before[k]
                            if thread[i] & 8 == 0, age > 0.04, age < 0.16, abs(d.x) + abs(d.y) < 6 { faint(g, before[k], p, 1) }
                            before[k] = p
                        }
                        // Bright only as it leaves, then down a step at a time, and dark before it goes.
                        let left = lasts[i] - age
                        let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down)) - Self.top
                        guard x >= 0, x < wide, y >= 0, y < Self.rows else { continue }
                        guard age > 0.04 || k == 4 else { continue }     // a breath of dark between it and the bat
                        let fresh = age < 0.16 ? 5 : age < 0.45 ? 4 : age < 1.0 ? 3 : 2
                        // Down two steps at the frame's foot and its left side.
                        let edge = max(0, y - 35) / 2 + (x < 3 ? 9 : x < 6 ? 2 : x < 11 ? 1 : 0)
                        let v = min(fresh - (layer + 1) / 2, 1 + Int(left * 6)) - edge, o = y * wide + x
                        if v > 0 { g[o] = Float(max(Int(g[o]) & 7, v) + (Int(g[o]) >> 3) * 8) }
                    }
                }
            }
        }
    }
    private func faint(_ g: UnsafeMutablePointer<Float>, _ a: P, _ b: P, _ v: Int) {
        let n = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y))))
        guard n > 1 else { return }
        for i in 1..<n {
            let p = a + (b - a) * (Float(i) / Float(n))
            let x = Int(p.x.rounded(.down)), y = Int(p.y.rounded(.down)) - Self.top
            guard x > 7, x < wide, y >= 0, y < Self.rows - 4 else { continue }
            let o = y * wide + x
            g[o] = Float(max(Int(g[o]) & 7, v) + (Int(g[o]) >> 3) * 8)
        }
    }
}
