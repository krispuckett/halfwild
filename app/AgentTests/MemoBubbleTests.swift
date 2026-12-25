import SwiftUI
import Testing
import UIKit
@testable import Agent

/// A voice memo in the thread: its sound coming in, and a finger on its waveform.
@MainActor
@Suite(.serialized)
struct MemoBubbleTests {
    /// Quiet sound, `seconds` of it, as a WAV file's bytes.
    private func sound(seconds: Int) -> Data {
        let rate = 8000, bytes = seconds * rate * 2
        var data = Data()
        func word(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { data.append(contentsOf: $0) } }
        func half(_ n: Int) { withUnsafeBytes(of: UInt16(n).littleEndian) { data.append(contentsOf: $0) } }
        data.append(Data("RIFF".utf8)); word(36 + bytes); data.append(Data("WAVEfmt ".utf8))
        word(16); half(1); half(1); word(rate); word(rate * 2); half(2); half(16)
        data.append(Data("data".utf8)); word(bytes)
        for i in 0..<(seconds * rate) { half(Int(UInt16(bitPattern: Int16(200 * sin(Double(i) * 0.3))))) }
        return data
    }

    private func clip(seconds: Int = 10) async throws -> AudioClip {
        let client = StandInClient()
        await client.set(photo: sound(seconds: seconds))
        return try await AudioClips.load(.path("/app/v1/attachments/\(UUID().uuidString)"), client: client)
    }

    @MainActor @Observable fileprivate final class Shown {
        var source: AudioBubble.Source
        init(_ source: AudioBubble.Source) { self.source = source }
    }

    fileprivate struct Bubble: View {
        let shown: Shown
        var body: some View { AudioBubble(source: shown.source) }
    }

    /// A memo asked for with the Mac out of reach is asked for again once it's back, and only then. It said
    /// "Couldn't load" until its row was made again.
    @Test func aMemoComesInWhenTheMacIsBack() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = StandInClient()
        await client.set(away: true)
        let model = AppModel(client: client, offlineFolder: folder)
        model.heard(URLError(.cannotConnectToHost))
        let path = "/app/v1/attachments/\(UUID().uuidString)"
        // First as the phone's own file, which is gone, then by the server's path.
        let shown = Shown(.local("\(UUID().uuidString).m4a"))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Bubble(shown: shown).environment(model))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        func asked() async -> Int { await client.log.count { $0 == "photo \(path)" } }
        #expect(await asked() == 0)
        shown.source = .path(path)
        await until { await asked() == 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await asked() == 1)

        await client.set(photo: sound(seconds: 1))
        await client.set(away: false)
        model.heard(nil)
        await until { await asked() == 2 }
        #expect(await asked() == 2)
        // In already, it isn't asked for again. Read with a Mac out of reach, which has nothing to give: with
        // this one it was asked for a third time when it wasn't in yet.
        let none = StandInClient()
        func kept() async -> Double? { try? await AudioClips.load(.path(path), client: none).duration }
        await until { await kept() == 1 }
        #expect(await kept() == 1)
        model.heard(URLError(.cannotConnectToHost))
        model.heard(nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await asked() == 2)
    }

    /// A finger along a memo that isn't playing moves it, and it stays quiet. Play starts from there.
    @Test func aQuietMemoStaysQuietUnderAFinger() async throws {
        let playback = AudioPlayback.shared, clip = try await clip()
        defer { playback.stop() }
        for played in [false, true] {
            playback.stop()
            if played {
                playback.play(clip)
                playback.pause()
            }
            playback.scrub(clip, to: 0.2)
            #expect(playback.current == clip.id && playback.elapsed == 2 && !playback.isPlaying)
            playback.scrub(clip, to: 0.5)
            #expect(playback.elapsed == 5)
            playback.endScrub(clip)
            #expect(playback.elapsed == 5 && !playback.isPlaying)
            playback.toggle(clip)
            #expect(playback.isPlaying && playback.elapsed >= 5 && playback.elapsed < 6)
        }
    }

    /// One that's playing holds where the finger is, and plays on from where it lifts.
    @Test func aPlayingMemoPlaysOnFromTheFinger() async throws {
        let playback = AudioPlayback.shared, clip = try await clip()
        defer { playback.stop() }
        playback.play(clip)
        playback.scrub(clip, to: 0.5)
        try await Task.sleep(for: .milliseconds(300))
        #expect(playback.elapsed == 5 && playback.isPlaying)
        playback.endScrub(clip)
        try await Task.sleep(for: .milliseconds(400))
        #expect(playback.isPlaying && playback.elapsed > 5 && playback.elapsed < 7)
        // Past its end, it's over.
        playback.scrub(clip, to: 1.4)
        playback.endScrub(clip)
        #expect(playback.current == nil && !playback.isPlaying)
    }

    /// A reply waiting for the mic is still said after a finger goes along another memo.
    @Test func aReplyWaitingForTheMicOutlastsAFinger() async throws {
        let playback = AudioPlayback.shared, memo = try await clip(), reply = try await clip()
        defer {
            playback.listening = false
            playback.stop()
        }
        playback.stop()
        playback.listening = true
        playback.autoplay(reply)
        playback.scrub(memo, to: 0.2)
        playback.endScrub(memo)
        #expect(playback.waiting == reply && playback.elapsed == 2)
        playback.listening = false
        #expect(playback.current == reply.id && playback.isPlaying)
    }

    /// Only a mostly sideways move is the waveform's. The rest is the thread's scroll.
    @Test func aSwipeUpIsTheThreads() {
        #expect(WaveScrub.isSideways(CGPoint(x: 300, y: 40)) && WaveScrub.isSideways(CGPoint(x: -300, y: -100)))
        #expect(!WaveScrub.isSideways(CGPoint(x: 10, y: 700)) && !WaveScrub.isSideways(CGPoint(x: 300, y: 300)) && !WaveScrub.isSideways(.zero))
    }
}
