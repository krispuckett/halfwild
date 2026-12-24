import Accelerate
import Foundation
import Metal
import simd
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

/// The night, on its way across the bar and back.
struct TalkCrossingTests {
    @Test func itCrossesOnceEachWay() {
        let columns = 281, wide = Double(columns) + TalkCrossing.edge
        #expect(TalkCrossing.at(columns: columns, open: 0, leaving: nil) == (0, 0))
        var before = -1.0
        for i in 0...60 {
            let now = TalkCrossing.at(columns: columns, open: TalkCrossing.into * Double(i) / 60, leaving: nil)
            #expect(now.opened > before && now.closed == 0)
            before = now.opened
        }
        #expect(before == wide)
        // The animal goes first, and nothing is left at the end.
        #expect(TalkCrossing.at(columns: columns, open: 9, leaving: TalkCrossing.after).closed == 0)
        #expect(TalkCrossing.at(columns: columns, open: 9, leaving: TalkCrossing.gone).closed >= wide - 0.001)
    }

    /// Stopped before the scene was all the way in: it goes out behind its own edge, never ahead of it.
    @Test func aShortTakeStillCloses() {
        for i in 0...60 {
            let left = TalkCrossing.gone * Double(i) / 60
            let now = TalkCrossing.at(columns: 281, open: 0.15 + left, leaving: left)
            #expect(now.closed <= now.opened + 0.001)
        }
    }
}

/// The animals the message bar can turn into.
struct TalkAnimalTests {
    static let ids = IslandAnimal.all.filter(\.talks).map(\.id)
    static let size = SIMD2<Float>(281, Float(TalkStage.rows)) * Float(IslandAnimal.art)

    @Test func theAppsOwnTalks() { #expect(IslandAnimal.own.talks) }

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
        // The scene's own frame, never the island's, which holds fewer numbers.
        #expect(length > Int(Self.size.x / Float(IslandAnimal.art)) * TalkStage.rows)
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
        func lit(_ field: [Float], opened: Float = 1e6, closed: Float = 0) throws -> (bright: Int, solid: Int) {
            let width = 281, height = TalkStage.rows
            let sort = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            sort.usage = [.renderTarget, .shaderRead]
            let picture = try #require(device.makeTexture(descriptor: sort))
            let night = TalkRenderer.Numbers(sun: SIMD4(-30, 1, 0, 0), moon: SIMD4(0.5, 40, 1, 0), opened: opened, closed: closed,
                                             edge: Float(TalkCrossing.edge))
            var sent: (any MTLCommandBuffer)?
            renderer.draw(field, night, into: picture) { sent = $0 }
            try #require(sent).waitUntilCompleted()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            picture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            var bright = 0, solid = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if max(pixels[i], pixels[i + 1], pixels[i + 2]) > 110 { bright += 1 }
                if pixels[i + 3] == 255 { solid += 1 }
            }
            return (bright, solid)
        }
        func after(_ voice: Float) -> [Float] {
            let runner = kind.talkRunner(size: Self.size)
            for f in 0...240 { runner.advance(to: Double(f) / 60, open: Float(f) / 60, talk: TalkCues(voice: voice)) }
            return runner.field
        }
        let quiet = try lit(after(0)), loud = try lit(after(0.9))
        #expect(quiet.bright > 100)
        #expect(loud.bright > quiet.bright * 2)
        #expect(loud.solid == 281 * TalkStage.rows)
        #expect(try lit(kind.still(talkingIn: Self.size, voice: 0.4)).bright > 100)
        #expect(try lit(after(0.9), opened: 0).solid == 0)
        #expect(try lit(after(0.9), closed: 1e6).solid == 0)
    }
}
