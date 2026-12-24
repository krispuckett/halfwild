import SwiftUI

/// Where the welcome's scene sits. The wren is drawn at exactly twice the island's size, eight of a
/// 3x screen's pixels to an art pixel, in a frame at least as wide as the screen, so its ribbons
/// run off both sides and the frame itself never shows.
enum WelcomeStage {
    static let art = IslandAnimal.art * 2
    /// The island's own frame: 153 by 69 art pixels.
    static let columns = 153, rows = 69

    /// The simulation's frame for a screen, in the island's points.
    static func frame(for screen: CGSize) -> SIMD2<Float> {
        // As many whole art pixels as cover the screen, and never more than the simulation holds.
        let wide = min(max(columns, Int((screen.width / art).rounded(.up)) + 2), 232)
        return SIMD2(Float(wide) * WelcomeSim.art, Float(rows) * WelcomeSim.art)
    }

    /// The frame's top left corner on the screen, its middle on the screen's and its twig's top at
    /// `perch`.
    static func origin(columns: Int, screen: CGSize, perch: CGFloat) -> CGPoint {
        CGPoint(x: (screen.width - CGFloat(columns) * art) / 2, y: perch - CGFloat(rows - 9) * art)
    }

    /// The black at the top of the island's frame, where the wood fades out, in the island's points.
    static let solid: CGFloat = 39
    /// The frame's height below the twig's top.
    static let below = CGFloat(9) * art
}

/// The scene going up into the island: a black screen that draws in to the island's open shape
/// with the wren inside it, its pixels coming down from twice the island's to the island's own. A
/// pure function of the time, so its last frame is exactly the island's first.
struct Handoff {
    static let duration: TimeInterval = 1.05

    let screen: CGSize
    /// Where it goes: the island's open frame, or on a phone without one, up off the top.
    let open: CGRect
    /// The scene's corner before, and its corner in the island.
    let from: CGPoint
    let to: CGPoint
    /// The bird's body in the frame, art pixels, which the rest is hung on.
    let body: CGPoint
    /// The corners of the least round screen with an island (a rounder one hides the difference),
    /// and the island's.
    var corner: CGFloat = 55
    var islandCorner: CGFloat = 30
    var scale: CGFloat = 3

    struct Frame: Equatable {
        /// The black, and its corners.
        var shape: CGRect
        var corner: CGFloat
        /// The scene inside it.
        var origin: CGPoint
        var art: CGFloat
    }

    func frame(at t: TimeInterval) -> Frame {
        let u = min(max(t / Self.duration, 0), 1)
        guard u < 1 else { return Frame(shape: open, corner: islandCorner, origin: to, art: IslandAnimal.art) }
        // The floor of the black comes up first, then its sides gather in.
        let rise = Self.ease(u), gather = Self.ease(min(max((u - 0.06) / 0.94, 0), 1))
        // The pixels are the island's own size before it gets there, so the last of the way is a
        // whole picture coming to rest.
        let shrink = Self.ease(min(u / 0.86, 1))
        func mix(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat { a + (b - a) * k }
        let left = mix(0, open.minX, gather), right = mix(screen.width, open.maxX, gather)
        let top = mix(0, open.minY, rise), bottom = mix(screen.height, open.maxY, rise)
        let art = mix(WelcomeStage.art, IslandAnimal.art, shrink)
        // The bird goes straight to its place, and the scene is hung on the bird.
        let start = CGPoint(x: from.x + body.x * WelcomeStage.art, y: from.y + body.y * WelcomeStage.art)
        let end = CGPoint(x: to.x + body.x * IslandAnimal.art, y: to.y + body.y * IslandAnimal.art)
        let bird = CGPoint(x: mix(start.x, end.x, gather), y: mix(start.y, end.y, rise))
        func whole(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        return Frame(shape: CGRect(x: left, y: top, width: right - left, height: bottom - top),
                     corner: open.minY > 0 ? mix(corner, islandCorner, rise) : islandCorner * min(rise * 6, 1),
                     origin: CGPoint(x: whole(bird.x - body.x * art), y: whole(bird.y - body.y * art)), art: art)
    }

    /// Slow to leave, and a long soft arrival: a cubic curve with its handles at (0.62, 0) and
    /// (0.16, 1).
    static func ease(_ x: Double) -> CGFloat {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        func at(_ t: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if at(mid, 0.62, 0.16) < x { low = mid } else { high = mid }
        }
        return CGFloat(at((low + high) / 2, 0, 1))
    }
}
