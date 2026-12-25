import Metal
import os
import QuartzCore
import SwiftUI

/// How far the talk scene has come across the bar, and gone again: the night crosses from the
/// left with the animal in front of it, and leaves the same way. Seconds in, art pixels out.
struct TalkCrossing: Equatable {
    static let into = 0.5, out = 0.46
    /// The animal is on its way before the bar comes back behind it.
    static let after = 0.1
    /// How wide the broken edge is, art pixels.
    static let edge = 26.0
    /// From the end of the talking until nothing of the scene is left.
    static let gone = after + out

    /// `open`: seconds since it began. `gone`: how much of the way out is done, 0 to 1.
    static func at(columns: Int, open: Double, gone: Double) -> (opened: Double, closed: Double) {
        let wide = Double(columns) + edge
        // In at once and settling, so the animal, quick off the mark itself, never outruns its night.
        let into = 1 - min(max(open / into, 0), 1)
        return ((1 - into * into) * wide, min(max(gone, 0), 1) * wide)
    }

    /// The way in, for what's on the scene: the curve in `at`, exactly.
    static let comes = Animation.timingCurve(1.0 / 3, 2.0 / 3, 2.0 / 3, 1, duration: into)

    /// The way out. One animation runs it for the scene and for what's on it (NightEdge), so the
    /// words change where the edge is, however busy the phone.
    static let leaves = Animation.timingCurve(way, duration: out).delay(after)
    static let way = UnitCurve.bezier(startControlPoint: .init(x: 1.0 / 3, y: 0), endControlPoint: .init(x: 2.0 / 3, y: 1))

    /// The middle of the broken edge, in points from the bar's left, with `gone` of the way done.
    static func edge(gone: Double, across bar: CGFloat) -> CGFloat {
        let broken = edge * IslandAnimal.art
        return gone * (bar + broken) - broken / 2
    }
}

/// The talk scene's clock and its drawing, on a thread of its own, so a reply being written, or
/// any other work on the main one, never makes the animal stumble. It hears your voice straight
/// from the mic's trace (VoiceTrace). The picture is one pixel to an art pixel, and the layer
/// draws it up to size with every pixel kept square.
final class TalkStage: NSObject, @unchecked Sendable {
    /// What the main thread sets and the scene's thread reads.
    struct Orders {
        var sky: WorldSky?
        var trace: VoiceTrace?
        var columns = 0
        var leaving = false
        /// How much of the way out is done (TalkCrossing.leaves).
        var gone = 0.0
        /// Reduce Motion: a still picture and a calm level.
        var still = false
        var lowPower = false
        /// The app is away: nothing is drawn.
        var away = false
        var ended = false
    }

    /// The rows over the animal's own frame, enough for the tallest bar, and the few under it.
    /// They never change, so the picture stays put while the bar grows.
    static let over = 480, under = 60
    /// The animal's frame: as tall as the island's.
    static let rows = 69
    static var height: Int { over + rows + under }

    private let orders = OSAllocatedUnfairLock(initialState: Orders())
    private let layer: CAMetalLayer
    private let animal: IslandAnimal
    /// Kept between takes, one for each animal that's been picked.
    private static let renderers = OSAllocatedUnfairLock(initialState: [String: TalkRenderer]())
    /// Makes one, or nil on a phone that can't draw the scene. A test's own goes here.
    static let maker = OSAllocatedUnfairLock<@Sendable (IslandAnimal) -> TalkRenderer?>(initialState: { animal in
        guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
        return TalkRenderer(device: device, library: library, shader: animal.shader)
    })
    /// Told once whether the scene is there: as its first picture goes to the screen, or when it can't be
    /// drawn at all.
    private let shown: @MainActor @Sendable (Bool) -> Void

    /// Set once, on the main thread, before the scene's has started.
    private var thread: Thread?
    // The scene's thread only.
    private var link: CADisplayLink?
    private var runner: (any TalkRunning)?
    private var renderer: TalkRenderer?
    private var columns = 0
    private var clock = 0.0
    private var left = false
    private var last = 0.0
    private var level: Float = 0
    private var told = false

    init(layer: CAMetalLayer, animal: IslandAnimal, shown: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.layer = layer
        self.animal = animal
        self.shown = shown
        super.init()
    }

    func set(_ change: @Sendable (inout Orders) -> Void) {
        let woken = orders.withLock { now in
            let was = now
            change(&now)
            return was.away != now.away || was.ended != now.ended
        }
        if woken, let thread { perform(#selector(wake), on: thread, with: nil, waitUntilDone: false) }
    }

    /// The clock stops while the app is away, and the thread sleeps.
    @objc private func wake() {
        link?.isPaused = orders.withLock { $0.away }
        last = 0
    }

    func start() {
        let thread = Thread { [self] in
            guard let renderer = Self.renderer(for: animal) else { return tell(false) }
            self.renderer = renderer
            layer.device = renderer.device
            let link = CADisplayLink(target: self, selector: #selector(tick))
            self.link = link
            wake()
            link.add(to: .current, forMode: .common)
            while !orders.withLock({ $0.ended }), RunLoop.current.run(mode: .default, before: .distantFuture) {}
            // The link holds this until its thread is done with it.
            link.invalidate()
            self.link = nil
        }
        thread.name = "talk scene"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    func stop() { set { $0.ended = true } }

    private func tell(_ there: Bool) {
        guard !told else { return }
        told = true
        Task { @MainActor [shown] in shown(there) }
    }

    private static func renderer(for animal: IslandAnimal) -> TalkRenderer? {
        if let made = renderers.withLock({ $0[animal.id] }) { return made }
        guard let made = maker.withLock({ $0 })(animal) else { return nil }
        renderers.withLock { $0[animal.id] = made }
        return made
    }

    /// The animal's scene made ready ahead of the first take, whose night waited for it.
    @concurrent
    static func prepare(_ animal: IslandAnimal) async {
        if animal.talks { _ = renderer(for: animal) }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = orders.withLock { $0 }
        guard !now.ended, !now.away, now.columns > 0, let sky = now.sky else {
            last = 0
            return
        }
        // The art moves by whole pixels, so sixty a second is as smooth as it gets.
        let rate: Float = now.still ? 10 : now.lowPower ? 30 : 60
        if link.preferredFrameRateRange.preferred != rate {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        }
        let passed = last == 0 ? 1.0 / 60 : min(max(link.targetTimestamp - last, 0), 0.25)
        last = link.targetTimestamp
        clock += passed
        if now.leaving {
            left = true
        } else if left {
            // Talking again before it had gone: it comes in afresh.
            (left, clock, runner) = (false, passed, nil)
        }

        guard let kind = animal.simulation as? any TalkSimulation.Type else { return }
        let size = SIMD2(Float(now.columns), Float(Self.rows)) * Float(IslandAnimal.art)
        let voice = now.trace?.take(passed) ?? 0
        let field: [Float]
        var cross = TalkCrossing.at(columns: now.columns, open: clock, gone: now.leaving ? now.gone : 0)
        if now.still {
            level += (voice - level) * Float(1 - exp(-passed * 2.5))
            field = kind.still(talkingIn: size, voice: level)
            cross = (.greatestFiniteMagnitude, now.leaving ? .greatestFiniteMagnitude : 0)
        } else {
            if runner == nil || columns != now.columns {
                runner = kind.talkRunner(size: size)
                columns = now.columns
            }
            guard let runner else { return }
            runner.advance(to: clock, open: Float(clock), talk: TalkCues(voice: voice, leaving: now.leaving))
            field = runner.field
        }
        let pixels = CGSize(width: now.columns, height: Self.height)
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        autoreleasepool {
            guard let drawable = layer.nextDrawable() else { return }
            let numbers = TalkRenderer.Numbers(
                sun: SIMD4(Float(sky.elevation), sky.morning ? -1 : 1, sky.morning ? 1 : 0, 0),
                moon: SIMD4(Float(sky.moonCycle), Float(sky.moonAltitude), sky.moonRising ? -1 : 1, sky.south ? 1 : 0),
                top: Float(Self.over - kind.lift), opened: Float(min(cross.opened, 1e6)), closed: Float(min(cross.closed, 1e6)),
                edge: Float(TalkCrossing.edge))
            renderer?.draw(field, numbers, into: drawable.texture) {
                $0.present(drawable)
                tell(true)
            }
        }
    }
}
