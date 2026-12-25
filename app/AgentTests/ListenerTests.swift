import AVFoundation
import Speech
import Testing
@testable import Agent

/// The mic's rules between takes, with no mic.
@MainActor
struct ListenerTests {
    /// A memo from the island still settling its words as a dictation starts: the session is the
    /// dictation's by then, so the memo leaves it on, and the dictation lets it go, once.
    @Test func onlyTheLastTakeLetsTheSessionGo() {
        let session = SharedSession()
        let memo = Listener(), dictation = Listener()
        #expect(!session.letGo(memo))
        session.take(memo)
        session.take(dictation)
        #expect(!session.letGo(memo))
        #expect(session.letGo(dictation))
        #expect(!session.letGo(dictation))
    }

    /// A call or a new route as the take starts is heard once it's listening; dropped, the field
    /// said Listening on a stopped mic, and a memo never tried again.
    @Test func aStopWhileStartingIsHeardOnceListening() {
        #expect(Listener.heard(stopIn: .preparing) == .onceListening)
        #expect(Listener.heard(stopIn: .listening) == .now)
        for phase in [Listener.Phase.idle, .paused, .finishing] { #expect(Listener.heard(stopIn: phase) == .never) }
    }

    /// Speech to text still getting ready with the mic open: what's said is kept, so the field says so.
    @Test func anOpenMicSaysListening() {
        let listener = Listener()
        #expect(listener.status == nil)
        listener.testing(phase: .preparing)
        #expect(listener.status == "One moment")
        listener.testing(phase: .preparing, hearing: true)
        #expect(listener.status == "Listening")
        listener.testing(phase: .paused)
        #expect(listener.status == "Paused")
    }

    /// Speech to text still downloading, with the mic open: Pause pauses the memo, Send sends it, a
    /// call pauses it and the trash ends it. Each waited minutes for the model, and Pause did nothing.
    @Test(.timeLimit(.minutes(1)), arguments: ["pause", "send", "call", "discard"])
    func aMemoDoesntWaitForTheModel(_ asked: String) async throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let listener = Listener()
        listener.testing(memo: try MemoAudioWriter(url: folder.appending(path: "memo.caf")), ready: {
            // A download that doesn't notice it was let go.
            await withCheckedContinuation { done in DispatchQueue.global().asyncAfter(deadline: .now() + 20) { done.resume() } }
        })
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        switch asked {
        case "pause":
            let pausing = Task { await listener.pause() }
            await until { !listener.isHearing }
            #expect(ContinuousClock.now - start < .seconds(1))
            await pausing.value
            #expect(listener.isPaused)
        case "send":
            _ = await listener.finish()
            #expect(listener.takeRecording() != nil && !listener.isActive)
        case "call":
            listener.testingStop()
            for _ in 0..<2 { await until { listener.isPaused } }
            #expect(listener.isPaused)
        default:
            await listener.cancel()
            #expect(!listener.isActive && listener.problem == nil)
            #expect(ContinuousClock.now - start < .seconds(1))
        }
        #expect(ContinuousClock.now - start < .seconds(8))
        await listener.cancel()
    }

    /// A try to come back that fails says why, and that goes once the memo listens again. It stayed on the card
    /// over a memo that was recording, and showed in the message bar once the memo was over.
    @Test(.timeLimit(.minutes(1))) func aMemoThatComesBackSaysNothingIsWrong() async throws {
        let folder = scratchFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let listener = Listener()
        listener.keepsGoing = true
        listener.recordsAudio = true
        listener.pretendsMicOff = true
        #expect(await listener.begin() == false)
        #expect(listener.isPaused && listener.problem == Listener.micOff)
        let paused = listener.writer
        defer { paused?.discard() }
        let (ready, isReady) = AsyncStream.makeStream(of: Void.self)
        listener.testing(memo: try MemoAudioWriter(url: folder.appending(path: "memo.caf")), ready: { for await _ in ready {} })
        // It records from here, however long speech to text takes.
        await until { listener.problem == nil }
        #expect(listener.phase == .preparing && listener.isHearing && listener.problem == nil)
        isReady.finish()
        await until { listener.phase == .listening }
        #expect(listener.phase == .listening && listener.problem == nil)
        await listener.cancel()
        #expect(listener.problem == nil)
    }

    /// A take is heard in the first of the phone's languages speech to text knows. An English phone is
    /// heard as it always was, and so is one whose languages aren't known.
    @Test(arguments: [
        (["es-MX", "en-US"], "es_MX"), (["de-AT", "en-US"], "de_DE"), (["ja-JP"], "ja_JP"), (["zh-Hans-CN"], "zh_CN"),
        (["eu-ES", "es-ES"], "es_ES"), (["eu-ES"], "en_US"), (["eu-ES", "en-GB", "es-ES"], "en_US"),
        (["en-US"], "en_US"), (["en-GB", "es-ES"], "en_US"), ([], "en_US"),
    ])
    func aTakeIsHeardInThePhonesLanguage(_ phone: [String], _ heard: String) async {
        let models = ["en_US", "en_GB", "es_ES", "es_MX", "de_DE", "ja_JP", "zh_CN"].map(Locale.init(identifier:))
        let locale = await Listener.language(of: phone.map(Locale.init(identifier:))) { asked in
            models.first { $0.language.languageCode == asked.language.languageCode && $0.region == asked.region }
                ?? models.first { $0.language.languageCode == asked.language.languageCode }
        }
        #expect(locale.identifier == heard)
    }

    /// A memo goes on with the phone locked: its wave rests while the app is away, and moves again once
    /// it's back.
    @Test func theWaveRestsWhileTheAppIsAway() async throws {
        let bands = VoiceBands()
        bands.isAway = { true }
        bands.start()
        defer { bands.stop() }
        bands.rawBands.withLock { $0 = [Double](repeating: 0.9, count: VoiceBands.bandCount) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(bands.heights.allSatisfy { $0 == 0 })
        bands.isAway = { false }
        await until { bands.heights.contains { $0 > 0.3 } }
        #expect(bands.heights.contains { $0 > 0.3 })
    }

    /// What was nearly ready still comes; a wait that was ended doesn't go on.
    @Test func aWaitEndsWithWhicheverIsFirst() async throws {
        let soon = Wait(for: Task<Int, any Error> { 7 })
        #expect(try await soon.value() == 7)
        let never = Wait(for: Task<Int, any Error> { try await Task.sleep(for: .seconds(60)); return 7 })
        never.end()
        await #expect(throws: CancellationError.self) { try await never.value() }
    }

    /// AirPods on their hands-free link listen at 16 or 24 kHz: an engine from before them needs
    /// replacing. A rate not known yet says nothing.
    @Test func anEngineFromAnotherMicIsStale() {
        #expect(MicSetup.isStale(hardware: 24_000, tap: 48_000))
        #expect(!MicSetup.isStale(hardware: 48_000, tap: 48_000))
        #expect(!MicSetup.isStale(hardware: 0, tap: 48_000))
        #expect(!MicSetup.isStale(hardware: 16_000, tap: 0))
    }

    /// The words before speech to text was ready reach it, ahead of the rest. AirPods connecting
    /// start the engine again at another rate, its clock back at zero: the audio still only goes
    /// forward. What the mic hears once you let go isn't kept.
    @Test func speechHearsTheWholeTakeInOrder() async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let (stream, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let tap = AudioTap(spectrum: nil, bands: nil, writer: nil) { _ in }
        func hear(_ count: Int, rate: Double, from start: Double) throws {
            for i in 0..<count {
                let buffer = try Self.silence(seconds: 0.1, rate: rate)
                tap.handle(buffer, AVAudioTime(sampleTime: AVAudioFramePosition((start + Double(i) * 0.1) * rate), atRate: rate))
            }
        }
        try hear(10, rate: 48_000, from: 3)
        let waited = await tap.hear(with: AnalyzerInputConverter(analyzerFormat: format), into: feed)
        #expect(abs(waited - 1) < 0.001)
        try hear(10, rate: 48_000, from: 4)
        try hear(10, rate: 24_000, from: 0)
        tap.close()
        try hear(10, rate: 24_000, from: 1)
        tap.flush(into: feed)
        feed.finish()

        var total = 0.0, last = 0.0
        for await input in stream {
            if let start = input.bufferStartTime?.seconds {
                #expect(start >= last)
                last = start
            }
            total += input.bufferDuration.seconds
        }
        #expect(abs(total - 3) < 0.05)
        #expect(tap.drops().0 == 0)
    }

    private static func silence(seconds: Double, rate: Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate)))
        buffer.frameLength = buffer.frameCapacity
        return buffer
    }

    /// What's said while speech to text gets ready waits for it, in the order it was said. Past a
    /// minute the oldest goes.
    @Test func earlyWordsWaitInOrder() {
        var early = EarlyAudio<Int>()
        for i in 0..<20 { early.add(i, seconds: 0.1) }
        #expect(early.items == Array(0..<20))
        #expect(abs(early.seconds - 2) < 0.001)
        for i in 20..<100 { early.add(i, seconds: 1) }
        #expect(early.items == Array(40..<100))
        #expect(abs(early.seconds - 60) < 0.001)
    }
}
