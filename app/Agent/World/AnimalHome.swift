import SwiftUI

/// Where an animal lives, painted by AnimalHome.metal. An animal picks one, and two can share it.
enum AnimalPlace: Int, Sendable, CaseIterable {
    case wood, clouds, sea, lagoon, snow, plain, canopy, meadow
}

/// An animal at home: its place, and how it sits there, all in art pixels.
struct AnimalSpot: Sendable {
    let place: AnimalPlace
    /// In the animal's own frame (its `settled` picture): the column the place is drawn round, and
    /// the row it stands on, floats at or hangs from.
    let column: Int
    let row: Int
    /// How far across the window that column goes, 0 to 1.
    var across: CGFloat = 0.46
    /// The rows from that row to the window's foot, and the fewest from it to the top. A low
    /// window gives up the ground first.
    let below: Int
    let above: Int

    /// Where the spot falls in a window this many art pixels big.
    func at(columns: Int, rows: Int) -> SIMD2<Int> {
        SIMD2(Int((CGFloat(columns) * across).rounded()), max(rows - below, min(above, rows)))
    }
}

/// The window in a new thread, before its first message: the person's animal at home, in the light
/// of the hour's sky (WorldSky), its corners rounded. It changes when they pick another. The animal
/// is the island's own, at rest: it looks about, breathes and yawns, and nothing here asks it to work.
struct AnimalHome: View {
    @AppStorage(IslandAnimal.key) private var picked = IslandAnimal.own.id
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let corner = Theme.Radius.card * 1.4

    var body: some View {
        let animal = IslandAnimal.named(picked)
        ZStack {
            AnimalHomeScene(animal: animal)
                .id(animal.id)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : Theme.content, value: animal.id)
        .clipShape(.rect(cornerRadius: Self.corner, style: .continuous))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct AnimalHomeScene: View {
    let animal: IslandAnimal

    /// One art pixel, points: over twice the island's, so the animal is close.
    private static let art: CGFloat = 3
    /// The animal's rate, and the place's: clouds, water and grass move eight times a second.
    private static let rate = 30.0, placeRate = 8.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    /// Behind the open threads panel it stops: drawn off the screen, every frame of it held the main
    /// thread for a tenth of a second, and the panel's list wouldn't scroll.
    @Environment(\.chatCovered) private var covered
    @State private var resident = AnimalResident()
    @State private var lowPower = AnimalPage.isLowPower

    var body: some View {
        GeometryReader { window in
            if reduceMotion || lowPower {
                TimelineView(.everyMinute) { picture(window.size, at: $0.date, field: resident.still(animal), step: 0) }
            } else {
                TimelineView(.animation(minimumInterval: 1 / Self.rate, paused: covered)) { frame in
                    let seconds = resident.seconds(at: frame.date)
                    picture(window.size, at: frame.date, field: resident.field(animal, at: frame.date), step: Int(seconds * Self.placeRate))
                }
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                lowPower = AnimalPage.isLowPower
            }
        }
    }

    /// Painted small, one screen pixel for each art pixel, then drawn up to size with every pixel
    /// kept square. Painted at full size, each of its colors would be worked out eighty times over.
    private func picture(_ size: CGSize, at date: Date, field: [Float], step: Int) -> some View {
        let columns = max(Int((size.width / Self.art).rounded(.up)), 1), rows = max(Int((size.height / Self.art).rounded(.up)), 1)
        let sky = WorldSky.at(date), spot = animal.home, at = spot.at(columns: columns, rows: rows)
        let dot = 1 / scale
        let origin = CGPoint(x: CGFloat(at.x - spot.column) * dot, y: CGFloat(at.y - spot.row) * dot)
        return ZStack(alignment: .topLeading) {
            Color.black
            Group {
                Rectangle()
                    .fill(.black)
                    .colorEffect(Shader(function: ShaderFunction(library: .default, name: "animalHome"), arguments: [
                        .float2(Float(columns), Float(rows)), .float(Float(dot)), .float(Float(step)),
                        .float4(Float(sky.elevation), sky.morning ? -1 : 1, sky.morning ? 1 : 0, 0),
                        .float4(Float(sky.moonCycle), Float(sky.moonAltitude), sky.moonRising ? -1 : 1, sky.south ? 1 : 0),
                        .float4(Float(at.x), Float(at.y), 0, Float(spot.place.rawValue)),
                    ]))
                Rectangle()
                    .fill(.black)
                    .colorEffect(animal.drawing(field: field, sky: sky, solid: -100, origin: origin, art: dot, setting: .home))
            }
            .frame(width: CGFloat(columns) * dot, height: CGFloat(rows) * dot)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .layerEffect(Shader(function: ShaderFunction(library: .default, name: "animalHomeUp"), arguments: [
            .float(Float(Self.art)), .float(Float(scale)),
        ]), maxSampleOffset: size)
    }
}

/// The animals' shaders, compiled away from the main thread before they're first drawn. Left to the first
/// drawing, which compiles on the main thread, the first new thread after installing caught for a moment.
/// iOS keeps what it compiled, so later launches ask for next to nothing.
enum AnimalShaders {
    /// These animals' own, which their homes, the island and the Animal page share, and what every home is
    /// painted with. Only the kind of each argument counts here. The answer is the ones it couldn't compile:
    /// each is compiled as it's drawn, as before.
    @concurrent @discardableResult
    static func prepare(_ animals: [IslandAnimal]) async -> [String] {
        let four = Shader.Argument.float4(0, 0, 0, 0)
        var failed: [String] = []
        func compile(_ name: String, _ arguments: [Shader.Argument], as type: Shader.UsageType) async {
            let shader = Shader(function: ShaderFunction(library: .default, name: name), arguments: arguments)
            do { try await shader.compile(as: type) } catch { failed.append(name) }
        }
        for animal in animals {
            await compile(animal.shader, [four, four, four, four, .floatArray([0])], as: .colorEffect)
        }
        await compile("animalHome", [.float2(1, 1), .float(1), .float(0), four, four, four], as: .colorEffect)
        await compile("animalHomeUp", [.float(1), .float(1)], as: .layerEffect)
        return failed
    }
}

/// The animal in a new thread. It's the island's simulation a while after its answer, when it rests.
@MainActor
final class AnimalResident {
    private var runner: (any IslandRunning)?
    /// How long it has been drawn, and the last frame's time.
    private var lived: TimeInterval = 0
    private var last: Date?
    private var stillField: [Float] = []

    private static let frame = SIMD2<Float>(204, 92)
    /// Its turn is over and its ending done by the time it's first seen, seconds.
    private static let answer: Float = 1.5
    private static let before: TimeInterval = 9

    func still(_ animal: IslandAnimal) -> [Float] {
        if stillField.isEmpty { stillField = animal.simulation.settled(size: Self.frame) }
        return stillField
    }

    /// Its own clock, which stands still while nothing draws it, so the animal and its place carry on from
    /// where they were.
    func seconds(at now: Date) -> TimeInterval {
        let since = now.timeIntervalSince(last ?? now)
        if since > 0, since < 0.25 { lived += since }
        last = now
        return lived
    }

    func field(_ animal: IslandAnimal, at now: Date) -> [Float] {
        let seconds = seconds(at: now)
        if let runner {
            run(runner, to: Self.before + seconds)
            return runner.field
        }
        let runner = animal.simulation.runner(size: Self.frame)
        // The runner takes a quarter second at a time.
        for t in stride(from: 0, through: Self.before + seconds, by: 0.25) { run(runner, to: t) }
        self.runner = runner
        return runner.field
    }

    private func run(_ runner: any IslandRunning, to t: TimeInterval) {
        // Ages stop at 1000, as they do in the island.
        let open = Float(min(t, 1000))
        runner.advance(to: t, life: IslandLife(open: open, landed: open < Self.answer ? -1 : open - Self.answer))
    }
}
