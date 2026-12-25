import Accelerate
import Foundation
import Metal
import os
import simd
import Speech
import SwiftUI
import Testing
@testable import Agent

/// The voice, as the message bar's scene hears it.
struct VoiceTraceTests {
    /// A buffer comes all at once and goes out at the pace it was said.
    @Test func aBufferPlaysOutAsItWasSaid() {
        let trace = VoiceTrace()
        trace.practice([0.1, 0.2, 0.3, 0.4, 0.5, 0.6])
        #expect(trace.take(0.0101) == 0.1)
        #expect(trace.take(0.0201) == 0.3)
        #expect(trace.take(0.001) == 0.3)
        #expect(trace.take(0.0301) == 0.6)
    }

    /// The app was away: what's old is skipped, so the scene is never behind the voice.
    @Test func whatIsOldIsSkipped() {
        let trace = VoiceTrace()
        trace.practice((0..<100).map { Float($0) / 100 })
        #expect(trace.take(0.0101) == Float(100 - VoiceTrace.most) / 100)
    }

    /// A buffer that's a little late leaves no gap. A mic that has stopped does.
    @Test func aLateBufferHoldsTheLastWord() {
        let trace = VoiceTrace()
        trace.practice([0.8])
        _ = trace.take(0.0101)
        #expect(trace.take(0.05) == 0.8)
        for _ in 0..<30 { _ = trace.take(0.02) }
        #expect(trace.take(0.02) < 0.01)
        trace.practice([0.8])
        trace.clear()
        #expect(trace.take(0.02) == 0)
    }

    /// A headset's mic gives far fewer samples a second. In the buffers the mic is asked for, its voice is
    /// the same picture: none of it is thrown away, and the scene never waits for the next.
    @Test(arguments: [24_000.0, 16_000])
    func aHeadsetsVoiceIsWhole(_ rate: Double) {
        func picture(_ rate: Double) -> [Float] {
            let trace = VoiceTrace(), buffer = Int(Listener.tenth(at: rate))
            var said = 0, drawn: [Float] = []
            for frame in 1...180 {
                // The mic hands over what's full by now, and the scene takes a sixtieth of a second.
                while Double(said + buffer) / rate <= Double(frame) / 60 {
                    let samples = (said..<said + buffer).map { i in
                        let t = Double(i) / rate
                        return Float(sin(t * 1400) * (0.02 + 0.3 * pow(sin(t * 12), 2)))
                    }
                    samples.withUnsafeBufferPointer { trace.hear($0.baseAddress!, count: $0.count, rate: rate) }
                    said += buffer
                }
                drawn.append(trace.take(1.0 / 60))
            }
            return drawn
        }
        let far = zip(picture(rate), picture(48_000)).map { abs($0 - $1) }.max() ?? 1
        #expect(far < 0.1, "\(far) from the phone's own mic")
    }

    /// A tenth of a second, whatever the rate.
    @Test func theMicIsAskedForATenthOfASecond() {
        #expect([48_000.0, 44_100, 24_000, 16_000, 11_025].map(Listener.tenth(at:)) == [4800, 4410, 2400, 1600, 1103])
    }

    /// Half a buffer of a voice, then half of quiet, come out as both.
    @Test func aBufferKeepsItsShape() {
        let trace = VoiceTrace(), rate = 48_000.0
        func sound(_ loud: Float, _ quiet: Float) -> [Float] {
            (0..<4800).map { sin(Float($0) * 0.09) * ($0 < 2400 ? loud : quiet) }
        }
        var heard: (word: Float, gap: Float) = (0, 0)
        for _ in 0..<20 {
            let buffer = sound(0.2, 0.0005)
            buffer.withUnsafeBufferPointer { trace.hear($0.baseAddress!, count: $0.count, rate: rate) }
            heard.word = trace.take(0.0401)
            heard.gap = trace.take(0.0501)
            _ = trace.take(0.0099)
        }
        #expect(heard.word > 0.7)
        #expect(heard.gap < 0.05)
    }

    /// A fan in the room is calm, a soft voice stands as tall as a loud one, and nothing breaks it.
    @Test func aRoomIsNoVoice() {
        func tallest(quiet: Float, loud: Float) -> (word: Float, gap: Float) {
            var hearing = VoiceHearing(), word: Float = 0, gap: Float = 0
            for i in 0..<3000 {
                let talks = i % 40 < 20, v = hearing.word(talks ? loud : quiet)
                if i > 2900 { if talks { word = max(word, v) } else { gap = max(gap, v) } }
            }
            return (word, gap)
        }
        let soft = tallest(quiet: -62, loud: -44), loud = tallest(quiet: -50, loud: -14)
        #expect(soft.word > 0.7 && loud.word > 0.7)
        #expect(soft.gap < 0.05 && loud.gap < 0.05)
        var hearing = VoiceHearing(), last: Float = 1
        for _ in 0..<6000 { last = hearing.word(-46) }
        #expect(last < 0.6)
        #expect(hearing.word(.nan) == 0 && hearing.word(-.infinity) == 0)
    }
}

/// The voice, laid along an animal's world.
struct TalkTrailTests {
    /// A word is where it was said, however far the animal has gone since.
    @Test func aColumnNeverChanges() {
        var trail = TalkTrail()
        trail.lay(0, row: 50, to: 10)
        for x in 11...20 { trail.lay(0.7, row: 48, to: x) }
        for x in 21...400 { trail.lay(0, row: 40, to: x) }
        #expect(trail.at(15)?.said == 0.7 && trail.at(15)?.row == 48)
        #expect(trail.at(30)?.said == 0)
        #expect(trail.at(9) == nil && trail.at(401) == nil)
    }

    /// Paws take the ground a few columns at a time, and what was said on the way is shared out over them.
    @Test func aStrideSharesOutWhatWasSaid() {
        var trail = TalkTrail()
        trail.lay(0, row: 50, to: 0)
        for voice: Float in [0.1, 0.1, 0.9] { trail.lay(voice, row: 50, to: 0) }
        trail.lay(0.9, row: 54, to: 4)
        #expect((1...4).map { trail.at($0)?.said } == [0.1, 0.1, 0.9, 0.9])
        #expect(trail.at(2)?.row == 52)
    }

    /// One held for hours keeps what the bar can show, and lets the rest go. A jump is no trouble either.
    @Test func itKeepsWhatTheBarShows() {
        var trail = TalkTrail()
        for x in 0...5000 { trail.lay(0.5, row: 50, to: x) }
        #expect(trail.at(5000) != nil && trail.at(5000 - 640) != nil && trail.at(100) == nil)
        trail.lay(0.2, row: 50, to: 90_000)
        #expect(trail.at(90_000)?.said == 0.2 && trail.at(5000) == nil)
    }
}

/// The night, on its way across the bar and back.
struct TalkCrossingTests {
    @Test func itCrossesOnceEachWay() {
        let columns = 281, wide = Double(columns) + TalkCrossing.edge
        #expect(TalkCrossing.at(columns: columns, open: 0, gone: 0) == (0, 0))
        var before = -1.0
        for i in 0...60 {
            let now = TalkCrossing.at(columns: columns, open: TalkCrossing.into * Double(i) / 60, gone: 0)
            #expect(now.opened > before && now.closed == 0)
            before = now.opened
        }
        #expect(before == wide)
        // Nothing is left at the end.
        #expect(TalkCrossing.at(columns: columns, open: 9, gone: 1).closed == wide)
    }

    /// Stopped before the scene was all the way in: it goes out behind its own edge, never ahead of it.
    @Test func aShortTakeStillCloses() {
        for i in 0...60 {
            let left = TalkCrossing.gone * Double(i) / 60
            let gone = TalkCrossing.way.value(at: max(left - TalkCrossing.after, 0) / TalkCrossing.out)
            let now = TalkCrossing.at(columns: 281, open: 0.15 + left, gone: gone)
            #expect(now.closed <= now.opened + 0.001)
        }
    }

    /// What's on the scene is cut in the middle of the scene's own broken edge, and is whole at both ends.
    @Test func theWordsAreCutAtTheEdge() {
        let bar = 370.0, columns = bar / IslandAnimal.art
        for gone in [0.2, 0.5, 0.8] {
            let scene = gone * (columns + TalkCrossing.edge) - TalkCrossing.edge / 2
            #expect(abs(TalkCrossing.edge(gone: gone, across: bar) - scene * IslandAnimal.art) < 0.001)
        }
        let rect = CGRect(x: 0, y: 0, width: 300, height: 50)
        for gone in [0, 0.5, 1] {
            let night = NightEdge(side: .night, bar: bar, inset: 20, gone: gone).path(in: rect)
            let day = NightEdge(side: .day, bar: bar, inset: 20, gone: gone).path(in: rect)
            for x in stride(from: -30.0, through: 340, by: 7.3) {
                let point = CGPoint(x: x, y: 20)
                #expect(night.contains(point) != day.contains(point))
                if gone != 0.5 { #expect(day.contains(point) == (gone == 1)) }
            }
        }
    }
}

/// The bar's height as a take starts and ends.
struct TalkRowsTests {
    /// From the height it had to the height it will have, whatever the rows do on the way.
    @Test func itMovesOnce() {
        var move = TalkRows.Move(goal: 1)
        #expect(move.height(across: 1, goal: 1, rest: 133) == 133)
        move.placed(at: 133)
        var last = 133.0
        for i in 0...20 {
            // The row of buttons turns up a moment later, and where it's going changes with it.
            let now = move.height(across: 1 - Double(i) / 20, goal: 0, rest: i < 2 ? 56 : 110)
            #expect(now <= last + 0.001 || i == 2)
            #expect(now >= 110)
            move.placed(at: now)
            last = now
        }
        #expect(last == 110)
        #expect(move.height(across: 0, goal: 0, rest: 78) == 78)
    }

    /// Talking again before it has settled: it turns round where it is.
    @Test func itTurnsRoundWhereItIs() {
        var move = TalkRows.Move(goal: 1)
        move.placed(at: 133)
        let half = move.height(across: 0.5, goal: 0, rest: 56)
        move.placed(at: half)
        #expect(move.height(across: 0.5, goal: 1, rest: 133) == half)
        #expect(move.height(across: 1, goal: 1, rest: 133) == 133)
    }

    /// With Reduce Motion there's no way between.
    @Test func withNoAnimationItsThere() {
        var move = TalkRows.Move(goal: 1)
        move.placed(at: 133)
        #expect(move.height(across: 0, goal: 0, rest: 56) == 56)
    }
}

/// The animals the message bar can turn into.
struct TalkAnimalTests {
    static let ids = IslandAnimal.all.filter(\.talks).map(\.id)
    static let size = SIMD2<Float>(281, Float(TalkStage.rows)) * Float(IslandAnimal.art)

    @Test func everyAnimalTalks() { #expect(Self.ids == IslandAnimal.all.map(\.id)) }

    private static func kind(_ id: String) throws -> any TalkSimulation.Type {
        try #require(IslandAnimal.named(id).simulation as? any TalkSimulation.Type)
    }

    /// Half a minute of talking with breaths in it, then off. Every frame is whole, and as long as the first.
    @Test(arguments: ids) func aLongTakeStaysFinite(_ id: String) throws {
        let runner = try Self.kind(id).talkRunner(size: Self.size)
        let length = runner.field.count
        var bad = 0
        for f in 0...(60 * 31) {
            let t = Double(f) / 60, talks = Int(t) % 5 != 4
            runner.advance(to: t, open: Float(t), talk: TalkCues(voice: talks ? Float(abs(sin(t * 11))) : 0, leaving: t > 30))
            if runner.field.count != length || !vDSP.sum(runner.field).isFinite { bad += 1 }
        }
        // As wide as the bar, never the island's own width.
        #expect(length > (try Self.kind(id)).talkRunner(size: Self.size * SIMD2(0.6, 1)).field.count)
        #expect(bad == 0)
    }

    /// Bars of every width, a phone's narrowest and one held sideways, and one with no room at all.
    @Test(arguments: ids) func anyBarWillDo(_ id: String) throws {
        let kind = try Self.kind(id)
        for columns in [1, 120, 281, 640] {
            let size = SIMD2(Float(columns), Float(TalkStage.rows)) * Float(IslandAnimal.art)
            let runner = kind.talkRunner(size: size)
            for f in 0...240 { runner.advance(to: Double(f) / 60, open: Float(f) / 60, talk: TalkCues(voice: 0.8)) }
            #expect(vDSP.sum(runner.field).isFinite, "\(columns) columns")
            #expect(vDSP.sum(kind.still(talkingIn: size, voice: 0.5)).isFinite, "\(columns) columns, still")
        }
    }

    /// Drawn for real: the voice shows, the still picture is lit, and nothing is left once it has gone.
    @Test(arguments: ids) func itDrawsTheVoice(_ id: String) throws {
        let kind = try Self.kind(id), device = try #require(MTLCreateSystemDefaultDevice())
        let library = try #require(device.makeDefaultLibrary())
        let renderer = try #require(TalkRenderer(device: device, library: library, shader: IslandAnimal.named(id).shader))
        func lit(_ field: [Float], opened: Float = 1e6, closed: Float = 0) throws -> (bright: Int, solid: Int, foot: Int) {
            let width = 281, height = TalkStage.rows
            let sort = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            sort.usage = [.renderTarget, .shaderRead]
            let picture = try #require(device.makeTexture(descriptor: sort))
            let night = TalkRenderer.Numbers(sun: SIMD4(-30, 1, 0, 0), moon: SIMD4(0.5, 40, 1, 0), top: -Float(kind.lift), opened: opened, closed: closed,
                                             edge: Float(TalkCrossing.edge))
            var sent: (any MTLCommandBuffer)?
            renderer.draw(field, night, into: picture) { sent = $0 }
            try #require(sent).waitUntilCompleted()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            picture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            var bright = 0, solid = 0, foot = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if max(pixels[i], pixels[i + 1], pixels[i + 2]) > 110 {
                    bright += 1
                    if i / 4 / width >= height - 3 { foot += 1 }
                }
                if pixels[i + 3] == 255 { solid += 1 }
            }
            return (bright, solid, foot)
        }
        func after(_ voice: Float) -> [Float] {
            let runner = kind.talkRunner(size: Self.size)
            for f in 0...240 { runner.advance(to: Double(f) / 60, open: Float(f) / 60, talk: TalkCues(voice: voice)) }
            return runner.field
        }
        let quiet = try lit(after(0)), loud = try lit(after(0.9))
        #expect(quiet.bright > 100)
        #expect(loud.bright > quiet.bright + 150)
        #expect(loud.solid == 281 * TalkStage.rows)
        #expect(try lit(kind.still(talkingIn: Self.size, voice: 0.4)).bright > 100)
        // As loud as it gets, nothing but a fin is near the bar's foot, wherever the animal is on its way.
        let runner = kind.talkRunner(size: Self.size), silent = kind.talkRunner(size: Self.size)
        for f in 0...900 {
            runner.advance(to: Double(f) / 60, open: Float(f) / 60, talk: TalkCues(voice: 1))
            silent.advance(to: Double(f) / 60, open: Float(f) / 60, talk: TalkCues(voice: 0))
            if f > 60, f % 15 == 0 { #expect(try lit(runner.field).foot <= lit(silent.field).foot, "\(f)") }
        }
        #expect(try lit(after(0.9), opened: 0).solid == 0)
        #expect(try lit(after(0.9), closed: 1e6).solid == 0)
    }
}

/// The words in the bar go light once the night is behind them, and never without it.
@MainActor
@Suite(.serialized)
struct TalkNightTests {
    @Observable final class Bar { var talking = false; var night = TalkBar.Night() }

    private struct Host: View {
        @Bindable var bar: Bar
        let bands: VoiceBands
        var body: some View {
            TalkBar(talking: bar.talking, bands: bands, night: $bar.night)
                .frame(width: 370, height: TalkBar.height)
                .coordinateSpace(TalkBar.bar)
                // A window of its own has no scene to tell it the app is in front.
                .environment(\.scenePhase, .active)
        }
    }

    @Test func theWordsWaitForALateScene() {
        let began = ContinuousClock.now
        #expect(TalkBar.dark(began: began, drawn: began + .milliseconds(30)) == began + .milliseconds(120), "as it was")
        #expect(TalkBar.dark(began: began, drawn: began + .milliseconds(400)) > began + .milliseconds(400))
    }

    /// With no scene there's no night: the bar and its words stay as they are, and the voice is in lines.
    @Test(arguments: [true, false]) func aPhoneThatCantDrawItKeepsTheLines(_ draws: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let was = TalkStage.maker.withLock { $0 }, picked = UserDefaults.standard.string(forKey: IslandAnimal.key)
        // One no other test has drawn: what's made is kept.
        UserDefaults.standard.set(draws ? "wolf" : "lion", forKey: IslandAnimal.key)
        if !draws { TalkStage.maker.withLock { $0 = { _ in Thread.sleep(forTimeInterval: 0.3); return nil } } }
        defer {
            TalkStage.maker.withLock { $0 = was }
            UserDefaults.standard.set(picked, forKey: IslandAnimal.key)
        }
        let bar = Bar(), bands = VoiceBands()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(bar: bar, bands: bands))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        bar.talking = true
        await until { draws ? bar.night.dark : bar.night.up }
        if draws { return #expect(bar.night == TalkBar.Night(up: true, dark: true)) }
        #expect(!bands.isDrawn)
        try await Task.sleep(for: .milliseconds(200))
        #expect(bar.night.up && !bar.night.dark, "still waiting for the scene")
        await until { !bar.night.up }
        #expect(bar.night == TalkBar.Night() && bands.isDrawn)
    }
}

/// A take that can't start, known before it's tried.
@MainActor
@Suite(.serialized)
struct RefusedTakeTests {
    /// With no speech to text the reason is all there is: the bar never opens for a take. The scene came
    /// and went over the words.
    @Test(.enabled(if: !SpeechTranscriber.isAvailable)) func theBarStaysAsItIs() async {
        let listener = Listener()
        let opened = Flag()
        withObservationTracking { _ = listener.isActive } onChange: { opened.isUp.withLock { $0 = true } }
        #expect(await listener.begin() == false)
        #expect(listener.problem?.isEmpty == false)
        #expect(!opened.isUp.withLock { $0 })
        // The next try starts from the same place, and Dismiss works.
        listener.clearProblem()
        #expect(listener.problem == nil && !listener.isActive)
    }

    /// The mic off in Settings, and a memo locked at once (a flick up, VoiceOver's action, the island's Reply):
    /// it waits paused, saying why, and nothing counts. It ran on, recording nothing.
    @Test(.timeLimit(.minutes(1)), arguments: ["send", "discard"])
    func aLockedMemoWaitsPaused(_ ended: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        // Only this test's button on screen, as in aDictationLeftRunningEnds.
        for window in scene.windows where window.windowLevel == .normal { window.rootViewController = UIViewController() }
        try await Task.sleep(for: .milliseconds(100))
        let listener = Listener(), recorder = MemoRecorder.shared
        listener.pretendsMicOff = true
        recorder.requested = true
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Mic(listener: listener))
        window.isHidden = false
        defer { window.isHidden = true }
        await until { recorder.isPaused }
        #expect(recorder.isOn && recorder.isPaused && recorder.face.paused && recorder.seconds == 0)
        #expect(listener.problem == Listener.micOff)
        // Resume can't help yet: paused again, still saying why.
        recorder.resume()
        #expect(!recorder.isPaused)
        await until { recorder.isPaused }
        #expect(recorder.isPaused && listener.problem == Listener.micOff)

        // The voice's lines rest with it: they went on moving, as if it heard.
        let bands = try #require(listener.bands), still = bands.heights
        try await Task.sleep(for: .milliseconds(300))
        #expect(bands.heights == still)

        if ended == "send" { #expect(await recorder.finish() == nil) } else { await recorder.discard() }
        #expect(!recorder.isOn && !listener.isActive && !listener.keepsGoing)
        // The next hold is a hold.
        listener.recordsAudio = true
        #expect(await listener.begin() == false)
        #expect(!listener.isActive && listener.problem == Listener.micOff)
    }

    /// The phone too full for a recording file, with the mic off besides, and a memo locked at once: it waits
    /// paused, saying why. Resume makes the file once there's room, and then the mic is what's said to be wrong.
    @Test(.timeLimit(.minutes(1))) func aLockedMemoWithNoFileWaitsPaused() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        for window in scene.windows where window.windowLevel == .normal { window.rootViewController = UIViewController() }
        try await Task.sleep(for: .milliseconds(100))
        let listener = Listener(), recorder = MemoRecorder.shared
        listener.pretendsMicOff = true
        listener.pretendsNoRoom = true
        recorder.requested = true
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Mic(listener: listener))
        window.isHidden = false
        defer { window.isHidden = true }
        await until { recorder.isPaused }
        #expect(recorder.isOn && recorder.isPaused && recorder.face.paused && recorder.seconds == 0)
        #expect(listener.problem == Listener.noRoom && recorder.underwayFile == nil)
        listener.pretendsNoRoom = false
        recorder.resume()
        #expect(!recorder.isPaused)
        await until { recorder.isPaused }
        #expect(recorder.isPaused && listener.problem == Listener.micOff)
        // Kept for a rescue from here, as any memo is.
        #expect(recorder.underwayFile != nil && recorder.underwayFile == listener.writer?.url.lastPathComponent)
        await recorder.discard()
        #expect(!recorder.isOn && !listener.isActive && !listener.keepsGoing)
    }

    /// A hold with no file still hears its words, so it's only once it's locked that nothing would be kept. One
    /// that has its file, and one that was never locked, go on.
    @Test(.timeLimit(.minutes(1))) func aHoldWithNoFileLocksPaused() async throws {
        for (room, locked) in [(false, true), (true, true), (false, false)] {
            let listener = Listener(), recorder = MemoRecorder()
            listener.standIn = .init()
            listener.recordsAudio = true
            listener.pretendsNoRoom = !room
            #expect(await listener.begin())
            if locked { recorder.lock(listener) }
            if !room, locked { await until { listener.isPaused } } else { try await Task.sleep(for: .milliseconds(100)) }
            #expect(listener.isPaused == (!room && locked) && listener.transcript == "Rain barrels")
            #expect(listener.problem == (!room && locked ? Listener.noRoom : nil))
            if locked { await recorder.discard() } else { await listener.cancel() }
            #expect(!listener.isActive)
        }

        // Thrown away as it pauses, a memo's file is gone too, and nothing was wrong.
        let listener = Listener(), recorder = MemoRecorder()
        listener.standIn = .init()
        listener.recordsAudio = true
        #expect(await listener.begin())
        recorder.lock(listener)
        // Begun here and now, so it's pausing by the next line, however busy the Mac is.
        let pausing = Task.immediate { await recorder.pause() }
        #expect(listener.phase == .finishing)
        await recorder.discard()
        await pausing.value
        #expect(!listener.isActive && listener.problem == nil)
    }

    /// The same for a memo that starts in the island, which leaves nothing behind, and a conversation, which ends.
    @Test(.timeLimit(.minutes(1))) func theIslandAndAConversationEnd() async {
        let recorder = MemoRecorder(), away = Listener(), talking = Listener(), loop = TalkLoop.shared
        away.pretendsMicOff = true
        // With no room for its island it ends before it gets to the mic, and this tried nothing.
        await VoiceMemoTests.roomForAnIsland()
        #expect(await recorder.recordInIsland(with: away) == false)
        #expect(away.problem == Listener.micOff)
        #expect(!recorder.isOn && recorder.underwayFile == nil && recorder.activityID == nil)
        #expect(!away.isActive && !away.keepsGoing)

        talking.pretendsMicOff = true
        let before = loop.model, model = AppModel(client: StandInClient())
        loop.model = model
        defer { loop.model = before }
        #expect(loop.start(listener: talking, draft: "Call Sam"))
        await until { !loop.isOn }
        #expect(!loop.isOn && !talking.isActive && !talking.holdsMic && talking.problem == Listener.micOff)
    }

    private struct Mic: View {
        let listener: Listener
        var body: some View {
            TalkButton(listener: listener, text: .constant(""), threadID: "t1", cancelArmed: .constant(false), isResponding: false,
                       canSend: false, willTalk: {}, onSend: {}, onStop: {})
        }
    }

    private final class Flag: Sendable {
        let isUp = OSAllocatedUnfairLock(initialState: false)
    }
}
