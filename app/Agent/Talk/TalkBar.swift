import SwiftUI
import UIKit

/// The message bar while you talk: it turns into the picked animal's scene, the thinking island's
/// own, with your voice in it. The night comes across the bar with the animal and goes with it
/// when you stop, and the words and the buttons stay where they are on top (TalkStage.swift).
///
/// It sits in the bar under the words, as tall as `height` while you talk and nothing the rest of
/// the time. The scene is far taller, so it's behind the whole bar, whose glass cuts it to shape.
/// An animal with no TalkSimulation of its own has the voice in lines instead (TalkStrip).
struct TalkBar: View {
    let talking: Bool
    let bands: VoiceBands?
    /// The scene is behind the words: they go light, day and night.
    @Binding var dark: Bool

    /// The room the scene has under the words.
    static let height: CGFloat = 77
    /// When the words change color: about as the scene's edge passes them.
    private static let darkens = Duration.milliseconds(130), lightens = Duration.milliseconds(230)

    @AppStorage(IslandAnimal.key) private var picked = IslandAnimal.own.id
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The animal on screen, kept until it has left.
    @State private var showing: IslandAnimal?

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: talking && showing != nil ? Self.height : 0)
                .overlay(alignment: .topLeading) {
                    if let showing {
                        TalkScene(animal: showing, trace: bands?.trace, leaving: !talking)
                            .id(showing.id)
                    }
                }
            if talking, showing == nil, !IslandAnimal.named(picked).talks, let bands {
                TalkStrip(bands: bands)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: talking, initial: true) { _, talking in
            guard talking else { return }
            let animal = IslandAnimal.named(picked)
            showing = animal.talks ? animal : nil
            bands?.isDrawn = !animal.talks
        }
        .task(id: talking) {
            guard showing != nil else { return }
            if talking {
                if !reduceMotion { try? await Task.sleep(for: Self.darkens) }
                if !Task.isCancelled { dark = true }
            } else {
                if !reduceMotion { try? await Task.sleep(for: Self.lightens) }
                guard !Task.isCancelled else { return }
                dark = false
                if !reduceMotion { try? await Task.sleep(for: .seconds(TalkCrossing.gone) - Self.lightens) }
                if !Task.isCancelled { showing = nil }
            }
        }
        .onDisappear { dark = false }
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var scale
    @State private var lowPower = AnimalPage.isLowPower

    var body: some View {
        // An art pixel in whole screen pixels: four at 3x, as in the island.
        let art = max((IslandAnimal.art * scale).rounded(), 1) / max(scale, 1)
        GeometryReader { bar in
            let columns = max(Int((bar.size.width / art).rounded(.up)), 1)
            TimelineView(.everyMinute) { minute in
                TalkSurface(animal: animal, sky: WorldSky.at(minute.date), trace: trace, columns: columns,
                            leaving: leaving, still: reduceMotion, lowPower: lowPower, away: scenePhase == .background)
            }
            .frame(width: CGFloat(columns) * art, height: CGFloat(TalkStage.height) * art)
            // The animal's frame stands on the foot of the room it's given.
            .offset(y: TalkBar.height - CGFloat(TalkStage.over + TalkStage.rows) * art)
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                lowPower = AnimalPage.isLowPower
            }
        }
    }
}

private struct TalkSurface: UIViewRepresentable {
    let animal: IslandAnimal
    let sky: WorldSky
    let trace: VoiceTrace?
    let columns: Int
    let leaving: Bool
    let still: Bool
    let lowPower: Bool
    let away: Bool

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        let stage = TalkStage(layer: view.layer as! CAMetalLayer, animal: animal)
        view.stage = stage
        tell(stage)
        stage.start()
        return view
    }

    func updateUIView(_ view: Surface, context: Context) { if let stage = view.stage { tell(stage) } }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.stage?.stop() }

    private func tell(_ stage: TalkStage) {
        stage.set { [sky, trace, columns, leaving, still, lowPower, away] orders in
            orders.sky = sky
            // The last words go off with the animal.
            if let trace { orders.trace = trace }
            orders.columns = columns
            orders.leaving = leaving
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
