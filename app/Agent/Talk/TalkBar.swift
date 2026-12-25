import SwiftUI
import UIKit

/// The message bar while you talk: it turns into the picked animal's scene, the thinking island's
/// own, with your voice in it. The night comes across the bar with the animal and goes with it
/// when you stop, and the words and the buttons stay where they are on top (TalkStage.swift).
///
/// It's a row of the bar under the words (TalkRows), as tall as `height` while you talk and nothing the
/// rest of the time. The scene is far taller, so it's behind the whole bar, cut to the bar's shape:
/// the bar names itself with `TalkBar.bar`.
/// An animal with no TalkSimulation of its own has the voice in lines instead (TalkStrip), and so does a
/// phone that can't draw the scene.
struct TalkBar: View {
    let talking: Bool
    let bands: VoiceBands?
    @Binding var night: Night

    /// What the bar's own words and buttons need to know of the scene behind them.
    struct Night: Equatable {
        /// It's there, coming, here or going.
        var up = false
        /// It's behind the words: they go light, day and night.
        var dark = false
    }

    /// The whole bar, for the scene to fill.
    nonisolated static var bar: NamedCoordinateSpace { .named("message bar") }
    /// The room the scene has under the words, and the lines.
    static let height: CGFloat = 77
    /// When what stays on the bar changes color: about as the scene's edge passes its left side, and
    /// how much later the edge is at the button on the right.
    private static let darkens = Duration.milliseconds(120), lightens = Duration.milliseconds(200)
    /// The least time from the scene's first picture to that. A picture that's prompt, as they are but for the
    /// first of all, leaves `darkens` as it is; a late one holds the words back with the night.
    private static let follows = Duration.milliseconds(80)
    static let toTheRight = 0.2

    @AppStorage(IslandAnimal.key) private var picked = IslandAnimal.own.id
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The animal on screen, kept until it has left.
    @State private var showing: IslandAnimal?
    /// When this take began, and when the scene's first picture came.
    @State private var began = ContinuousClock.now
    @State private var drawn: ContinuousClock.Instant?
    /// The scene couldn't be drawn, so the voice is in lines.
    @State private var plain = false

    /// What the words' color waits on.
    private enum Moment { case quiet, waiting, there }
    private var moment: Moment { !talking ? .quiet : drawn == nil ? .waiting : .there }

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                if let showing {
                    TalkScene(animal: showing, trace: bands?.trace, leaving: !talking, shown: { shown($0) },
                              left: { if !talking { left() } })
                        .id(showing.id)
                        // It goes where the glass goes, and moves by itself.
                        .transaction { $0.animation = nil }
                }
            }
            .overlay(alignment: .top) {
                if talking, showing == nil, plain || !IslandAnimal.named(picked).talks, let bands {
                    TalkStrip(bands: bands)
                        .padding(.horizontal, 18)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .layoutValue(key: TalkRoom.self, value: talking ? Self.height : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: talking, initial: true) { _, talking in
                guard talking else { return }
                let animal = IslandAnimal.named(picked)
                if showing?.id != animal.id { drawn = nil }
                (began, plain) = (.now, false)
                showing = animal.talks ? animal : nil
                night.up = animal.talks
                bands?.isDrawn = !animal.talks
            }
            .task(id: moment) {
                guard showing != nil, moment != .waiting else { return }
                if talking, let drawn {
                    if !reduceMotion { try? await Task.sleep(until: Self.dark(began: began, drawn: drawn)) }
                    if !Task.isCancelled { night.dark = true }
                } else {
                    if !reduceMotion { try? await Task.sleep(for: Self.lightens) }
                    guard !Task.isCancelled else { return }
                    night.dark = false
                    // The scene says when it has left. This is for one that never got to.
                    if !reduceMotion { try? await Task.sleep(for: .seconds(2)) }
                    if !Task.isCancelled { left() }
                }
            }
            .onDisappear { night = Night() }
    }

    /// When the words go light: `darkens` into the take, or later behind a scene that came late. They went
    /// light on time over a bar that was still pale.
    nonisolated static func dark(began: ContinuousClock.Instant, drawn: ContinuousClock.Instant) -> ContinuousClock.Instant {
        max(began + darkens, drawn + follows)
    }

    /// The scene's first picture is up, or there will be none.
    private func shown(_ there: Bool) {
        guard showing != nil, drawn == nil else { return }
        if there { return drawn = .now }
        left()
        plain = talking
        bands?.isDrawn = talking
    }

    private func left() {
        showing = nil
        drawn = nil
        night = Night()
    }
}

extension IslandAnimal {
    /// The message bar turns into this one while you talk.
    var talks: Bool { simulation is any TalkSimulation.Type }
}

/// The scene, as wide as the bar and laid out from the bar's left edge.
private struct TalkScene: View {
    let animal: IslandAnimal
    let trace: VoiceTrace?
    let leaving: Bool
    /// Its first picture is up, or false when it can't be drawn.
    let shown: @MainActor @Sendable (Bool) -> Void
    /// It's all the way off the bar, however long a busy phone took over it.
    let left: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var scale
    @State private var lowPower = AnimalPage.isLowPower
    /// From the foot of the room to the foot of the bar while you talk: the row of buttons, in a tall
    /// bar. It's kept as the take ends, so the animal leaves on the line it was flying. The bar's foot
    /// is still while its height moves, and so is the scene.
    @State private var below: CGFloat?

    var body: some View {
        // An art pixel in whole screen pixels: four at 3x, as in the island.
        let art = max((IslandAnimal.art * scale).rounded(), 1) / max(scale, 1)
        GeometryReader { room in
            let bar = room.bounds(of: TalkBar.bar) ?? CGRect(origin: .zero, size: room.size)
            let rest = bar.maxY - room.size.height
            let foot = bar.maxY - (below ?? rest)
            let columns = max(Int((room.size.width / art).rounded(.up)), 1)
            TimelineView(.everyMinute) { minute in
                TalkPicture(gone: leaving ? 1 : 0) { gone in
                    TalkSurface(animal: animal, sky: WorldSky.at(minute.date), trace: trace, columns: columns,
                                leaving: leaving, gone: gone, still: reduceMotion, lowPower: lowPower, away: scenePhase == .background,
                                shown: shown)
                        .onChange(of: gone >= 1) { _, isGone in if isGone { left() } }
                }
                .animation(leaving && !reduceMotion ? TalkCrossing.leaves : nil, value: leaving)
            }
            .frame(width: CGFloat(columns) * art, height: CGFloat(TalkStage.height) * art)
            // The animal's frame stands on the foot of the room it's given.
            .offset(y: foot - CGFloat(TalkStage.over + TalkStage.rows) * art)
            .frame(width: room.size.width, height: room.size.height, alignment: .topLeading)
            .clipShape(BarShape(bar: bar))
            .onChange(of: rest, initial: true) { _, rest in if !leaving { below = rest } }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                lowPower = AnimalPage.isLowPower
            }
        }
    }
}

/// The bar's outline, seen from the room under the words.
private struct BarShape: Shape {
    let bar: CGRect
    func path(in rect: CGRect) -> Path { RoundedRectangle(cornerRadius: Theme.Radius.field).path(in: bar) }
}

/// The scene, told on every frame of its way out how far it has gone.
private struct TalkPicture<Surface: View>: View, Animatable {
    var gone: Double
    @ViewBuilder let surface: (Double) -> Surface

    nonisolated var animatableData: Double {
        get { gone }
        set { gone = newValue }
    }

    var body: some View { surface(gone) }
}

private struct TalkSurface: UIViewRepresentable {
    let animal: IslandAnimal
    let sky: WorldSky
    let trace: VoiceTrace?
    let columns: Int
    let leaving: Bool
    let gone: Double
    let still: Bool
    let lowPower: Bool
    let away: Bool
    let shown: @MainActor @Sendable (Bool) -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        let stage = TalkStage(layer: view.layer as! CAMetalLayer, animal: animal, shown: shown)
        view.stage = stage
        tell(stage)
        stage.start()
        return view
    }

    func updateUIView(_ view: Surface, context: Context) { if let stage = view.stage { tell(stage) } }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.stage?.stop() }

    private func tell(_ stage: TalkStage) {
        stage.set { [sky, trace, columns, leaving, gone, still, lowPower, away] orders in
            orders.sky = sky
            // The last words go off with the animal.
            if let trace { orders.trace = trace }
            orders.columns = columns
            orders.leaving = leaving
            orders.gone = gone
            orders.still = still
            orders.lowPower = lowPower
            orders.away = away
        }
    }

    final class Surface: UIView {
        override static var layerClass: AnyClass { CAMetalLayer.self }
        var stage: TalkStage?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            guard let layer = layer as? CAMetalLayer else { return }
            layer.pixelFormat = .bgra8Unorm
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.isOpaque = false
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
        }

        required init?(coder: NSCoder) { fatalError("not from a nib") }
    }
}
