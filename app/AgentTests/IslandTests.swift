import Accelerate
import Foundation
import Metal
import SwiftUI
import Testing
@testable import Agent

/// The thinking island's steps: a quick one waits for the last, a burst counts once.
struct IslandMomentsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func stepsFarApartShowAtOnce() {
        var m = IslandMoments(opened: start)
        m.addStep(at: start.addingTimeInterval(2))
        m.addStep(at: start.addingTimeInterval(5))
        let life = m.life(at: start.addingTimeInterval(5.5))
        #expect(life.step == 0.5)
        #expect(life.steps == 2)
    }

    @Test func aQuickStepWaitsItsGap() {
        var m = IslandMoments(opened: start)
        m.addStep(at: start.addingTimeInterval(2))
        m.addStep(at: start.addingTimeInterval(2.5))
        let before = m.life(at: start.addingTimeInterval(3.5))
        #expect(before.step == 1.5)
        #expect(before.steps == 1)
        let after = m.life(at: start.addingTimeInterval(4))
        #expect(abs(after.step - 0.2) < 0.001)
        #expect(after.steps == 2)
    }

    @Test func aBurstCountsOnce() {
        var m = IslandMoments(opened: start)
        for t in [2.0, 2.2, 2.4, 2.6] { m.addStep(at: start.addingTimeInterval(t)) }
        #expect(m.life(at: start.addingTimeInterval(10)).steps == 2)
    }

    @Test func aStepNotYetShownIsTakenBackOut() {
        let life = IslandLife(open: 3.2, step: 0.1, landed: 0.05, steps: 2)
        let then = life.before(0.2)
        #expect(then.steps == 1 && then.landed == -1)
        #expect(abs(then.open - 3) < 0.001)
    }
}

/// The animals, and the one a stored id stands for.
struct IslandAnimalTests {
    @Test func aStoredIDFindsItsAnimal() {
        #expect(IslandAnimal.all.map(\.id) == ["wren", "crow", "whale", "dolphin", "wolf", "lion", "bat", "corgi"])
        for animal in IslandAnimal.all { #expect(IslandAnimal.named(animal.id).name == animal.name && !animal.shows.isEmpty) }
        #expect(IslandAnimal.named("heron").id == IslandAnimal.own.id)
        #expect(IslandAnimal.named("").id == IslandAnimal.own.id)
        // The welcome's is on the list, so its simulation and its shader are one animal's.
        #expect(IslandAnimal.all.contains { $0.simulation == WelcomeSim.self })
    }

    /// The island finds a shader by its name as it draws, so a misspelled one would only leave it black.
    @Test func everyAnimalHasItsShader() throws {
        let library = try #require(MTLCreateSystemDefaultDevice()?.makeDefaultLibrary())
        for animal in IslandAnimal.all { #expect(library.functionNames.contains(animal.shader), "\(animal.id)") }
        #expect(!library.functionNames.contains("islandPixelHeron"))
        // And its home's, in a new thread.
        for name in ["animalHome", "animalHomeUp"] { #expect(library.functionNames.contains(name)) }
    }

    /// They're compiled ahead of their first drawing, away from the main thread.
    @Test func everyAnimalIsPrepared() async {
        #expect(await AnimalShaders.prepare(IslandAnimal.all) == [])
    }

    /// At home in a new thread the animal stands inside the window at any size, its whole height
    /// under the top edge: the tall window, and the low one over the keyboard.
    @Test func everyAnimalFitsItsHome() {
        for animal in IslandAnimal.all {
            let home = animal.home
            for (columns, rows) in [(129, 130), (129, 103), (116, 74), (129, 50)] {
                let at = home.at(columns: columns, rows: rows)
                #expect((0..<columns).contains(at.x) && at.y >= home.above && at.y <= rows, "\(animal.id) in \(rows) rows")
            }
            #expect(home.at(columns: 129, rows: 103).y == 103 - home.below, "\(animal.id)")
        }
        #expect(Set(IslandAnimal.all.map(\.home.place)).count == IslandAnimal.all.count)
    }

    /// A minute: forty seconds of steps, then the answer. Every frame's field is whole, and as long
    /// as the first. The eight run side by side.
    @Test(arguments: IslandAnimal.all.map(\.id))
    func aLongTurnStaysFinite(_ id: String) {
        let simulation = IslandAnimal.named(id).simulation, size = SIMD2<Float>(204, 92)
        let start = Date(timeIntervalSinceReferenceDate: 0)
        var moments = IslandMoments(opened: start)
        let runner = simulation.runner(size: size)
        let first = runner.field, length = first.count
        var bad = 0, moved = 0
        for f in 0...(60 * 60) {
            let t = Double(f) / 60
            let now = start.addingTimeInterval(t)
            if f % 120 == 0 && t > 1 && t < 40 { moments.addStep(at: now) }
            if f == 40 * 60 { moments.landed = now }
            runner.advance(to: t, life: moments.life(at: now))
            let field = runner.field
            // One that isn't finite makes the sum so.
            if field.count != length || !vDSP.sum(field).isFinite { bad += 1 }
            if field != first { moved += 1 }
        }
        #expect(length > 0 && bad == 0 && moved > 3000)
        for size in [size, SIMD2(402, 160), SIMD2(1, 1)] {
            let whole = vDSP.sum(simulation.settled(size: size)).isFinite
            #expect(whole)
        }
    }
}

/// The made up turns on the Animal page.
@MainActor
struct AnimalTurnTests {
    private let size = CGSize(width: 204, height: 92)
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    /// Nobody touches it: steps, then the answer, then it's over.
    @Test func itAnswersByItself() {
        let turn = AnimalTurn()
        #expect(turn.isOver(at: start) && turn.field.isEmpty)
        turn.begin(.wren, size: size, landing: false, at: start)
        for f in 0...(60 * 10) { _ = turn.step(to: start.addingTimeInterval(Double(f) / 60)) }
        #expect(turn.moments.landed == nil && turn.moments.life(at: start.addingTimeInterval(10)).steps == 2)
        _ = turn.step(to: start.addingTimeInterval(AnimalTurn.answer + 0.1))
        #expect(turn.moments.landed == start.addingTimeInterval(AnimalTurn.answer))
        #expect(!turn.isOver(at: start.addingTimeInterval(AnimalTurn.answer + AnimalTurn.stay - 0.1)))
        #expect(turn.isOver(at: start.addingTimeInterval(AnimalTurn.answer + AnimalTurn.stay)))
    }

    /// A tap: on its way already, and its ending from the first frame. Three seconds on, every
    /// animal has moved and rests. Tapped as it flies, it lands from where it is, once.
    @Test(arguments: IslandAnimal.all.map(\.id))
    func aTapPlaysTheEnding(_ id: String) {
        let turn = AnimalTurn()
        turn.begin(.named(id), size: size, landing: true, at: start)
        #expect(turn.moments.landed == start && !turn.land(at: start))
        let first = turn.field
        for f in 1...180 { _ = turn.step(to: start.addingTimeInterval(Double(f) / 60)) }
        #expect(!first.isEmpty && turn.field != first && !turn.isOver(at: start.addingTimeInterval(3)))

        turn.begin(.named(id), size: size, landing: false, at: start)
        _ = turn.step(to: start.addingTimeInterval(1))
        #expect(turn.land(at: start.addingTimeInterval(1)) && !turn.land(at: start.addingTimeInterval(2)))
    }
}

/// The wren's simulation, and the runner every animal shares.
struct WrenSimulationTests {
    private let size = SIMD2<Float>(204, 92)
    /// The field's own slots (IslandPixelWrenSim).
    private func frame(_ runner: IslandSimRunner<IslandPixelWrenSim>) -> Int { Int(runner.field[1]) }

    /// The same turn at 60 and at 120 frames a second ends on the same picture.
    @Test func itStepsAtAFixedRate() {
        func field(hz: Int) -> [Float] {
            let runner = IslandSimRunner<IslandPixelWrenSim>(size: size)
            for f in 0...(4 * hz) { runner.advance(to: Double(f) / Double(hz), life: IslandLife(open: Float(f) / Float(hz))) }
            return runner.field
        }
        #expect(field(hz: 60)[1...3] == field(hz: 120)[1...3])
    }

    /// Away for a minute, it runs a quarter second, not every step it missed.
    @Test func aLongGapIsSkipped() {
        let runner = IslandSimRunner<IslandPixelWrenSim>(perchedIn: size)
        runner.sim.cues?.flying = true
        runner.advance(to: 0, life: IslandLife())
        runner.advance(to: 60, life: IslandLife())
        #expect(runner.field[5] == 0)
    }

    /// The welcome: on its twig, off it, back on it, singing, with the twig under it each time.
    @Test func theWelcomeTakesOffAndLands() {
        let runner = IslandSimRunner<IslandPixelWrenSim>(perchedIn: size)
        var clock = 0.0
        func run(_ seconds: Double) {
            let end = clock + seconds
            while clock < end {
                runner.advance(to: clock, life: IslandLife())
                clock += 1 / 60
            }
        }
        run(1)
        let twig = runner.field[6]
        #expect(runner.field[8] == 1 && runner.field[5] == 0 && twig > 0)
        for _ in 0..<2 {
            runner.sim.cues?.flying = true
            run(3)
            #expect(runner.field[5] > 40 && runner.field[6] < -500)
            runner.sim.cues?.flying = false
            run(2)
            #expect(runner.field[5] == 0 && runner.field[6] == twig)
        }
        runner.sim.cues?.singing = true
        run(0.4)
        #expect((IslandPixelWrenSim.Pose.sing...(IslandPixelWrenSim.Pose.sing + 5)).contains(frame(runner)))
        let finite = runner.field.allSatisfy(\.isFinite)
        #expect(finite)
    }

    /// Looking at you, it still answers a takeoff at once.
    @Test func itTakesOffFromALook() {
        let runner = IslandSimRunner<IslandPixelWrenSim>(perchedIn: size)
        var clock = 0.0
        while !(IslandPixelWrenSim.Pose.facing...IslandPixelWrenSim.Pose.facingBlink).contains(frame(runner)), clock < 5 {
            runner.advance(to: clock, life: IslandLife())
            clock += 1 / 60
        }
        runner.sim.cues?.flying = true
        let end = clock + 0.7
        while clock < end {
            runner.advance(to: clock, life: IslandLife())
            clock += 1 / 60
        }
        #expect(runner.field[5] > 0)
    }

    /// The welcome's wider frame lands with its perch over the island's own, on whole art pixels.
    @MainActor
    @Test func aWideWelcomeLinesUpWithTheIsland() {
        let wide = IslandArrival(runner: IslandSimRunner(perchedIn: SIMD2(230, 92)))
        let open = CGRect(x: 0, y: 14, width: 204, height: 92)
        let offset = wide.offset(in: open)
        let own = WelcomeSim.cells(for: SIMD2(204, 92))
        #expect(Float(offset.x) / WelcomeSim.art + Float(wide.runner.sim.cells.perch) == Float(own.perch))
        #expect(offset.y == 0)
        #expect(IslandArrival(runner: IslandSimRunner(perchedIn: SIMD2(204, 92))).offset(in: open) == .zero)
    }
}

/// The question about notifications waits, comes up once, and steps aside for a message.
struct NotifyAskTests {
    @Test func aMessageSendsItBackToWaiting() {
        var ask = NotifyAsk()
        ask.show()
        #expect(!ask.isUp && !ask.isWaiting)
        ask.want()
        #expect(ask.isWaiting && !ask.isUp)
        ask.show()
        #expect(ask.isUp)
        ask.want()
        #expect(ask.isUp)
        ask.setAside()
        #expect(ask.isWaiting && !ask.isUp)
        ask.show()
        #expect(ask.isUp)
    }
}

/// The thread's title under the open island.
@MainActor
struct TitleUnderIslandTests {
    /// A title wider than the island left its first and last letters on either side of the animal.
    @Test func nothingOfALongTitleShowsRoundTheOpenIsland() async throws {
        #expect(try await inkOutsideIsland("What to plant under the downspout", covered: true) == 0)
        #expect(try await inkOutsideIsland("What to plant under the downspout", covered: false) > 100)
        // As wide as the island, it showed at its round corners. Large, it showed under its foot.
        #expect(try await inkOutsideIsland("The barrels in Spring", covered: true) == 0)
        #expect(try await inkOutsideIsland("River trip", size: 46, covered: true) == 0)
    }

    /// One the island hides whole stays as it is: the island uncovers it as it folds.
    @Test func aShortTitleIsLeftToTheIsland() async throws {
        #expect(try await pixels("River trip", size: 22, covered: true) == pixels("River trip", size: 22, covered: false))
    }

    /// Dark pixels where the open island isn't.
    private func inkOutsideIsland(_ title: String, size: CGFloat = 22, covered: Bool) async throws -> Int {
        let bytes = try await pixels(title, size: size, covered: covered)
        let island = Path(roundedRect: CGRect(x: 200 - ThinkingIsland.width / 2, y: -100, width: ThinkingIsland.width,
                                              height: 150 + ThinkingIsland.below),
                          cornerRadius: 30, style: .continuous)
        return (0..<100).reduce(0) { sum, y in
            sum + (0..<400).count { x in
                bytes[(y * 400 + x) * 4 + 1] < 128 && !island.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
            }
        }
    }

    /// The title in the middle of a white 400 by 100 strip, four bytes a point.
    private func pixels(_ title: String, size: CGFloat, covered: Bool) async throws -> [UInt8] {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: Text(title).font(.system(size: size, weight: .semibold)).lineLimit(1)
            .modifier(UnderIsland(covered: covered)).foregroundStyle(.black)
            .frame(width: 400, height: 100).background(.white).ignoresSafeArea())
        window.rootViewController = host
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 100)
        window.isHidden = false
        defer { window.isHidden = true }
        // The fade has had its time.
        try await Task.sleep(for: .milliseconds(500))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        var bytes = [UInt8](repeating: 0, count: 400 * 100 * 4)
        let context = try #require(CGContext(data: &bytes, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 1600,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: 400, height: 100))
        return bytes
    }
}
