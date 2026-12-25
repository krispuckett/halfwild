import SwiftUI

/// Settings, Animal: the animals the thinking island can open onto (IslandAnimal), each in the
/// island's own shape at its own size, its name under it. One at a time moves: the one nearest the
/// middle, then the others on screen in turn. The rest hold their Reduce Motion still. A tap picks
/// one, and its ending plays.
struct AnimalPage: View {
    @AppStorage(IslandAnimal.key) private var stored = IslandAnimal.own.id
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var view = Seen()
    @State private var position = ScrollPosition()
    /// You have scrolled.
    @State private var moved = false
    @State private var show: AnimalShow?
    /// The one that was nearest the middle when the page last came to rest.
    @State private var nearest: String?
    @State private var taps = 0
    @State private var lowPower = Self.isLowPower
    @Namespace private var rows

    private static let gap: CGFloat = 8
    private static let margin: CGFloat = 12
    /// Over each island, inside its row.
    private static let over: CGFloat = 20
    /// How far below the bar a row begins to fade, so it's gone before it's under the title.
    private static let fade = margin + over

    private var picked: String { IslandAnimal.named(stored).id }
    /// Stills only.
    private var still: Bool { reduceMotion || lowPower }

    static var isLowPower: Bool {
        #if DEBUG
        // -demoLowPower YES: the simulator has no Low Power Mode.
        if UserDefaults.standard.bool(forKey: "demoLowPower") { return true }
        #endif
        return ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Self.gap) {
                ForEach(Array(IslandAnimal.all.enumerated()), id: \.element.id) { index, animal in
                    Button { pick(animal) } label: { row(animal) }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel(animal.name)
                        .accessibilityValue(animal.shows)
                        .accessibilityAddTraits(animal.id == picked ? .isSelected : [])
                        // One that has faded out takes no taps.
                        .allowsHitTesting(index >= view.first)
                }
            }
            // The pick's fill, behind every island on its way to the next.
            .background {
                RoundedRectangle(cornerRadius: AnimalIsland.corner + 20, style: .continuous)
                    .fill(Theme.Card.strongFill)
                    .fadesUnderBar(Self.fade, over: Self.over)
                    .matchedGeometryEffect(id: picked, in: rows, isSource: false)
                    .animation(reduceMotion ? nil : Theme.spring, value: picked)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Self.margin)
        }
        .scrollPosition($position)
        // The first animal can't scroll down to the middle, nor the last up to it, so the line that
        // counts as the middle goes down the screen as the page goes up, and each has its turn.
        .onScrollGeometryChange(for: Travel.self) { page in
            Travel(gone: page.contentOffset.y + page.contentInsets.top,
                   room: page.contentSize.height + page.contentInsets.top + page.contentInsets.bottom - page.visibleRect.height,
                   content: page.contentSize.height)
        } action: { old, travel in
            let count = IslandAnimal.all.count, last = CGFloat(count - 1)
            let step = (travel.content - 2 * Self.margin + Self.gap) / CGFloat(count)
            guard step > 0 else { return }
            var middle: Int?
            if travel.room > 1 {
                if !moved, view.middle == nil || old.room != travel.room {
                    // It opens on the pick, and stays there while the bars and the names take their room.
                    let first = IslandAnimal.all.firstIndex { $0.id == picked } ?? 0
                    middle = first
                    position.scrollTo(y: travel.room * CGFloat(first) / last)
                } else {
                    middle = Int((min(max(travel.gone / travel.room, 0), 1) * last).rounded())
                }
            }
            let foot = travel.gone + travel.content - travel.room
            let first = Int(((travel.gone - Self.margin - Self.over) / step).rounded(.up))
            let end = Int(((foot - Self.margin + Self.gap) / step).rounded(.down)) - 1
            view = Seen(middle: middle, first: min(max(first, 0), count - 1), last: min(max(end, 0), count - 1))
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { moved = true }
        }
        .task(id: view) {
            // Only where the page comes to rest, not everything it passes.
            if show != nil {
                try? await Task.sleep(for: .seconds(0.25))
                guard !Task.isCancelled else { return }
            }
            let now = view.middle.map { IslandAnimal.all[$0].id } ?? picked
            // The one that moves goes on until another is nearer, or it's off the screen.
            if let show, show.animal == now || (nearest == now && view.holds(show.animal)) {
                nearest = now
                return
            }
            nearest = now
            show = AnimalShow(animal: now)
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange) {
                lowPower = Self.isLowPower
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .background(Theme.paper)
        .navigationTitle("Animal")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// How far the page has scrolled, how far it can, and how tall what it holds is.
    private struct Travel: Equatable {
        var gone: CGFloat
        var room: CGFloat
        var content: CGFloat
    }

    /// What's on screen: the animal nearest the middle, nil while the whole page fits, and the
    /// first and last whose islands are whole.
    private struct Seen: Equatable {
        var middle: Int?
        var first = 0
        var last = 0

        func holds(_ id: String) -> Bool {
            IslandAnimal.all.firstIndex { $0.id == id }.map { $0 >= first && $0 <= last } ?? false
        }
    }

    private func pick(_ animal: IslandAnimal) {
        taps += 1
        withAnimation(reduceMotion ? nil : Theme.spring) { stored = animal.id }
        show = AnimalShow(animal: animal.id, tap: taps)
        Task { await TalkStage.prepare(animal) }
    }

    /// Its turn is over and nobody touched the page: the next one on screen goes.
    private func pass(from animal: IslandAnimal) {
        guard show?.animal == animal.id, let here = IslandAnimal.all.firstIndex(where: { $0.id == animal.id }) else { return }
        let next = here >= view.first && here < view.last ? here + 1 : view.first
        show = AnimalShow(animal: IslandAnimal.all[next].id, round: (show?.round ?? 0) + 1)
    }

    private func row(_ animal: IslandAnimal) -> some View {
        let chosen = animal.id == picked
        return VStack(spacing: 12) {
            AnimalIsland(animal: animal, show: still || show?.animal != animal.id ? nil : show) { pass(from: animal) }
            Text(animal.name)
                .font(.system(.body, weight: .medium))
                .foregroundStyle(Theme.ink)
                .overlay(alignment: .trailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Theme.ink)
                            .offset(x: 28)
                            .accessibilityHidden(true)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
        }
        .padding(EdgeInsets(top: Self.over, leading: 20, bottom: 16, trailing: 20))
        .fadesUnderBar(Self.fade, over: Self.over)
        .matchedGeometryEffect(id: animal.id, in: rows)
        .contentShape(Rectangle())
    }
}

private extension View {
    /// Fades as its island, `over` points down, nears the bar: gone when the two meet.
    func fadesUnderBar(_ fade: CGFloat, over: CGFloat) -> some View {
        visualEffect { content, row in
            let below = row.frame(in: .scrollView).minY + over
            return content.opacity(min(max(below / fade, 0), 1))
        }
    }
}

/// The one animal that moves on the page.
struct AnimalShow: Equatable {
    var animal: String
    /// The tap it's for, which plays its ending; nil when its turn only came.
    var tap: Int?
    /// Turns passed on so far, so one alone on screen goes again.
    var round = 0
}

/// One animal in the island's open shape. With a show it plays a made up turn (AnimalTurn) and says
/// when it's over. Without one it holds its still, and nothing runs.
private struct AnimalIsland: View {
    let animal: IslandAnimal
    let show: AnimalShow?
    let over: () -> Void

    static let size = CGSize(width: ThinkingIsland.width, height: CGFloat(WelcomeStage.rows) * IslandAnimal.art)
    static let corner: CGFloat = 30
    /// Between the still and the show.
    private static let fade = 0.35

    @State private var turn = AnimalTurn()
    /// The show is up, over what's under it: its still, or the last turn's last frame.
    @State private var playing = false

    var body: some View {
        let running = playing && show != nil
        ZStack {
            TimelineView(.everyMinute) { scene(show == nil ? turn.still(of: animal, size: Self.size) : turn.under(animal, size: Self.size), at: $0.date) }
            TimelineView(.animation(paused: !running)) { frame in
                scene(running ? turn.step(to: frame.date) : turn.field, at: frame.date)
            }
            .opacity(playing ? 1 : 0)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.black)
        .clipShape(.rect(cornerRadius: Self.corner, style: .continuous))
        .task(id: show) { await play() }
    }

    @ViewBuilder
    private func scene(_ field: [Float], at date: Date) -> some View {
        if !field.isEmpty {
            Rectangle()
                .fill(.black)
                .colorEffect(animal.drawing(field: field, sky: WorldSky.at(date), solid: WelcomeStage.solid))
        }
    }

    private func play() async {
        guard let show else {
            turn.release()
            withAnimation(.easeInOut(duration: Self.fade)) { playing = false }
            return
        }
        let landing = show.tap != nil
        // Tapped as it flies, it lands from where it is. Otherwise a new turn comes up over the
        // last one's last frame.
        if !(landing && playing && turn.land(at: .now)) {
            if playing { turn.hold() }
            playing = false
            turn.begin(animal, size: Self.size, landing: landing, at: .now)
            try? await Task.sleep(for: .seconds(0.02))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: Self.fade)) { playing = true }
        }
        while !turn.isOver(at: .now) {
            try? await Task.sleep(for: .seconds(0.25))
            guard !Task.isCancelled else { return }
        }
        over()
    }
}

/// A made up turn for an animal to follow: a step now and then, then the answer.
@MainActor
final class AnimalTurn {
    private var runner: (any IslandRunning)?
    private(set) var moments = IslandMoments()
    private var stillField: [Float] = []
    private var held: [Float] = []

    /// When its steps come and when the answer does, seconds in; and how long it stays after, which
    /// covers every animal's ending and a moment of quiet. Short, so the next one's turn comes.
    static let steps: [TimeInterval] = [3, 7]
    static let answer: TimeInterval = 11
    static let stay: TimeInterval = 5
    /// How far in one starts that is only for its ending: already on its way.
    static let lead: TimeInterval = 3

    /// The latest frame's field; empty before the first turn.
    var field: [Float] { runner?.field ?? [] }

    func still(of animal: IslandAnimal, size: CGSize) -> [Float] {
        if stillField.isEmpty { stillField = animal.simulation.settled(size: size.points) }
        return stillField
    }

    /// What's under the show while it comes up.
    func under(_ animal: IslandAnimal, size: CGSize) -> [Float] {
        held.isEmpty ? still(of: animal, size: size) : held
    }

    /// The frame it's on stays under the next turn as that comes up.
    func hold() { held = field }
    func release() { held = [] }

    func begin(_ animal: IslandAnimal, size: CGSize, landing: Bool, at now: Date) {
        let runner = animal.simulation.runner(size: size.points)
        self.runner = runner
        let opened = landing ? now.addingTimeInterval(-Self.lead) : now
        moments = IslandMoments(opened: opened, stepTimes: landing ? [] : Self.steps.map { opened.addingTimeInterval($0) })
        // The runner takes a quarter second at a time.
        for t in stride(from: opened, through: now, by: 0.25) { _ = step(to: t) }
        if landing { moments.landed = now }
    }

    /// The answer comes now, unless it has.
    func land(at now: Date) -> Bool {
        guard runner != nil, moments.landed == nil else { return false }
        moments.landed = now
        return true
    }

    /// Runs it on to `date`.
    func step(to date: Date) -> [Float] {
        guard let runner, let opened = moments.opened else { return [] }
        let answer = opened.addingTimeInterval(Self.answer)
        if moments.landed == nil, date >= answer { moments.landed = answer }
        runner.advance(to: date.timeIntervalSinceReferenceDate, life: moments.life(at: date))
        return runner.field
    }

    func isOver(at now: Date) -> Bool {
        guard let opened = moments.opened else { return true }
        return now >= (moments.landed ?? opened.addingTimeInterval(Self.answer)).addingTimeInterval(Self.stay)
    }
}

private extension CGSize {
    var points: SIMD2<Float> { SIMD2(Float(width), Float(height)) }
}
