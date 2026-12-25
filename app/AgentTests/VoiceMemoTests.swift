import ActivityKit
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Agent

/// A voice memo on its way to the server, and on the island while it records.
@Suite(.serialized)
@MainActor
struct VoiceMemoTests {
    /// iOS holds an app to a few islands, and the turns other tests ran leave theirs up.
    nonisolated static func roomForAnIsland() async {
        for activity in Activity<AgentTurnAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// A folder and defaults of this test's own.
    private func alone(_ body: @MainActor (URL, UserDefaults) async throws -> Void) async throws {
        let name = "memo-tests-" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        try await body(folder, defaults)
    }

    /// Stopped before the server took it, a memo's copy goes too: left in the queue, it was sent at
    /// the next launch and answered with a push.
    @Test(arguments: [true, false])
    func aStoppedMemoStaysStopped(uploads: Bool) async throws {
        try await alone { folder, defaults in
            let conversation = Conversation(threadID: "messages", client: QuietServer(uploads: uploads),
                                            offline: OfflineStore(folder: folder), defaults: defaults)
            let memo = MemoRecording(clientID: UUID().uuidString, file: folder.appending(path: "memo.m4a"),
                                     transcript: "Rain barrels", seconds: 3)
            conversation.sendMemo(memo)
            #expect(IslandMemoQueue.all(in: defaults).map(\.clientID) == [memo.clientID])
            try await Task.sleep(for: .milliseconds(200))
            conversation.stop()
            #expect(IslandMemoQueue.all(in: defaults).isEmpty)
        }
    }

    /// Turned down, then tried again behind another reply: it goes when that one is done, and Stop
    /// then still stops it for good. Nothing of it is left for the next launch to send or show.
    @Test func aMemoTriedAgainBehindAReplyCanStillBeStopped() async throws {
        try await alone { folder, defaults in
            let offline = OfflineStore(folder: folder)
            let client = StandInClient()
            await client.set(send: .fails(BrainError.server(status: 500, message: "It broke")))
            let conversation = Conversation(threadID: "messages", client: client, offline: offline, defaults: defaults)
            let memo = MemoRecording(clientID: UUID().uuidString, file: folder.appending(path: "memo.m4a"),
                                     transcript: "Rain barrels", seconds: 3)
            conversation.sendMemo(memo)
            await until { !conversation.isResponding }
            #expect(IslandMemoQueue.all(in: defaults).map(\.clientID) == [memo.clientID])

            await client.set(send: .hangs)
            conversation.send("Water the beans", clientID: "beans")
            conversation.retry(replyID: "pending-" + memo.clientID)
            await until { await client.sent.count == 2 }
            #expect(await client.sent.map(\.clientId) == [memo.clientID, "beans"])
            conversation.stop()
            await until { await client.sent.count == 3 }
            #expect(await client.sent.last?.clientId == memo.clientID)
            conversation.stop()
            #expect(!conversation.isResponding)
            #expect(IslandMemoQueue.all(in: defaults).isEmpty)
            #expect(offline.failed("messages").isEmpty)
        }
    }

    /// The app closed under a long memo: at the next launch it waits for the server with its length,
    /// read off the main thread, and the zone it was said in. A tap on and off is thrown away.
    @Test func aMemoTheAppClosedUnderIsRescued() async throws {
        try await alone { folder, defaults in
            let recordings = folder.appending(path: "recording", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
            let long = recordings.appending(path: "long.caf"), brush = recordings.appending(path: "brush.caf")
            try ClipTests.tone(seconds: 2, to: long)
            try ClipTests.tone(seconds: 0.2, to: brush)
            MemoRescue.started(long, in: "t1", timeZone: "Asia/Kathmandu", defaults: defaults)
            MemoRescue.started(brush, in: "t2", defaults: defaults)
            let rescued = await MemoRescue.rescue(keeping: nil, folder: folder, defaults: defaults)
            #expect(rescued.map(\.threadID) == ["t1"])
            #expect(rescued.map(\.timeZone) == ["Asia/Kathmandu"])
            let older = Data(#"{"file":"old.caf","threadID":"t1","started":0}"#.utf8)
            #expect(try JSONDecoder().decode(MemoUnderway.self, from: older).timeZone == nil)
            #expect(abs((rescued.first?.seconds ?? 0) - 2) < 0.01)
            #expect(IslandMemoQueue.all(in: defaults) == rescued)
            #expect(MemoRescue.underway(in: defaults).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: recordings.path).isEmpty)
        }
    }

    /// The island's voice and its clock go one after the other: a voice update slow on its way when
    /// you paused landed after the pause, and the clock ran on under a paused memo.
    @Test func aPauseLandsAfterTheVoiceBeforeIt() async throws {
        let recorder = MemoRecorder()
        let listener = Listener()
        recorder.lock(listener)
        let landed = Landed()
        recorder.testing { state in
            if state.runningSince != nil {
                await landed.begin()
                try? await Task.sleep(for: .milliseconds(200))
            }
            await landed.add(state.runningSince == nil ? "paused" : "voice")
        }
        let voice = Task { await recorder.testing(voice: [1, 2, 3]) }
        for _ in 0..<400 where !(await landed.begun) { try await Task.sleep(for: .milliseconds(5)) }
        listener.testing(phase: .paused)
        listener.onMemoPhase?()
        await voice.value
        for _ in 0..<100 where await landed.order.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await landed.order == ["voice", "paused"])
        await recorder.discard()
    }

    /// Send, or Pause, on the memo's island before speech to text is ready: what was said is kept, and the
    /// memo counts as started. It was thrown away, and the app opened by itself on a second memo.
    @Test(.timeLimit(.minutes(1)), arguments: ["send", "pause"])
    func aMemoEndedBeforeSpeechIsReadyIsKept(_ asked: String) async throws {
        await Self.roomForAnIsland()
        let recorder = MemoRecorder(), listener = Listener()
        let (ready, isReady) = AsyncStream.makeStream(of: Void.self)
        listener.standIn = .init(ready: { for await _ in ready {} })
        let starting = Task { await recorder.recordInIsland(thread: "t1", with: listener) }
        await until { listener.isHearing }
        // Kept for a rescue from here, however long speech to text takes.
        let file = try #require(listener.writer?.url)
        #expect(recorder.underwayFile == file.lastPathComponent)
        listener.writer?.write(try Self.voice(seconds: 1))

        let sending = asked == "send" ? Task { await recorder.finish() } : nil
        let pausing = asked == "pause" ? Task { await recorder.pause() } : nil
        await until { !listener.isHearing }
        isReady.finish()
        #expect(await starting.value)
        await pausing?.value
        if asked == "pause" {
            #expect(recorder.isPaused && recorder.isOn)
        }
        let memo = try #require(sending == nil ? await recorder.finish() : await sending?.value)
        defer { try? FileManager.default.removeItem(at: memo.file) }
        #expect(memo.transcript == "Rain barrels" && abs(memo.seconds - 1) < 0.1)
        #expect(FileManager.default.fileExists(atPath: memo.file.path))
        #expect(!recorder.isOn && recorder.underwayFile == nil)
    }

    /// Home, or the phone locked, with a dictation running: it ends, its words in the field, unsent. It
    /// went on listening until you came back. A permission alert, which makes the app inactive, leaves it
    /// on, and a memo goes on recording.
    @Test(arguments: ["home", "alert", "memo"])
    func aDictationLeftRunningEnds(_ left: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        // Only this test's button on screen: with the app paired, its own took the memo and asked for the mic,
        // and the tests waited on that question for good. Let go, so it isn't listening behind either.
        // Not the keyboard's window, which comes up once a test has typed: it only takes its own.
        for window in scene.windows where window.windowLevel == .normal { window.rootViewController = UIViewController() }
        try await Task.sleep(for: .milliseconds(100))
        let listener = Listener(), field = Field(), recorder = MemoRecorder.shared
        listener.standIn = .init(words: "after lunch")
        if left == "memo" { recorder.requested = true } else { field.asked = true }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Mic(listener: listener, field: field))
        window.isHidden = false
        defer { window.isHidden = true }
        let words = left == "memo" ? "Call Sam" : "Call Sam after lunch"
        await until { listener.phase == .listening && field.text == words && recorder.isOn == (left == "memo") }
        #expect(field.text == words && recorder.isOn == (left == "memo"))

        field.phase = left == "alert" ? .inactive : .background
        if left == "home" {
            await until { !listener.isActive }
            #expect(!listener.isActive)
        } else {
            try await Task.sleep(for: .milliseconds(400))
            #expect(listener.isActive)
        }
        #expect(field.text == words && field.sent == 0)
        await recorder.discard()
        await listener.cancel()
    }

    @MainActor @Observable fileprivate final class Field {
        var text = "Call Sam"
        var phase = ScenePhase.active
        var sent = 0
        var asked = false
    }

    fileprivate struct Mic: View {
        let listener: Listener
        @Bindable var field: Field
        var body: some View {
            TalkButton(listener: listener, text: $field.text, threadID: "t1", cancelArmed: .constant(false), isResponding: false,
                       canSend: false, willTalk: {}, onSend: { field.sent += 1 }, onStop: {},
                       talkRequested: field.asked, consumeTalkRequest: { field.asked = false })
                .environment(\.scenePhase, field.phase)
        }
    }

    /// Reply on an island with a voice still playing, or a conversation on: both stop first. The memo
    /// recorded the voice, and the clip's end took the mic from it.
    @Test func aMemoStopsWhatsPlaying() async throws {
        await Self.roomForAnIsland()
        try await alone { folder, _ in
            let file = folder.appending(path: "clip.wav"), playback = AudioPlayback.shared
            try ClipTests.tone(seconds: 20, to: file)
            playback.play(AudioClip(id: "clip", url: file, duration: 20, levels: AudioClip.placeholder))
            try #require(playback.isPlaying)
            let model = AppModel(client: StandInClient(), offlineFolder: folder), talking = Listener()
            talking.standIn = .init()
            let before = TalkLoop.shared.model
            TalkLoop.shared.model = model
            defer { TalkLoop.shared.model = before }

            let recorder = MemoRecorder(), listener = Listener()
            listener.standIn = .init()
            #expect(await recorder.recordInIsland(with: listener))
            #expect(!playback.isPlaying && playback.current == nil)
            await recorder.discard()

            #expect(TalkLoop.shared.start(listener: talking, draft: ""))
            await until { talking.phase == .listening }
            let again = Listener()
            again.standIn = .init()
            #expect(await recorder.recordInIsland(with: again))
            #expect(!TalkLoop.shared.isOn)
            await until { !talking.isActive }
            #expect(!talking.isActive && again.isActive)
            await recorder.discard()
        }
    }

    /// Unpairs, and puts back what the phone itself keeps of its pairing: the tests run in the real app.
    private func unpair(_ model: AppModel) {
        let phone = UserDefaults.standard, keys = [BrainSource.key, BrainSource.chosenKey, LiveBrainClient.hostKey]
        let settings = keys.map { phone.object(forKey: $0) }
        let accounts = [LiveBrainClient.tokenAccount, Keychain.hostAccount], kept = accounts.map { Keychain.load(account: $0) }
        ReminderHandover.$suite.withValue("memo-tests-unpairing") { model.unpair() }
        for (key, value) in zip(keys, settings) { phone.set(value, forKey: key) }
        for (account, value) in zip(accounts, kept) { if let value { Keychain.store(value, account: account) } }
    }

    /// A memo on the phone, waiting for the server: its audio, and its place in the queue.
    private func waitingMemo(in defaults: UserDefaults) throws -> (PendingIslandMemo, URL) {
        let memo = PendingIslandMemo(clientID: UUID().uuidString, transcript: "Rain barrels", seconds: 3, recorded: .now)
        try FileManager.default.createDirectory(at: MemoRecorder.folder, withIntermediateDirectories: true)
        let audio = MemoRecorder.folder.appending(path: "\(memo.clientID).m4a")
        try Data("audio".utf8).write(to: audio)
        IslandMemoQueue.add(memo, in: defaults)
        return (memo, audio)
    }

    /// A memo from the island with the Mac out of reach goes when the Mac is back, once, with the app
    /// open all along. It waited until the app was next opened.
    @Test func aKeptMemoGoesWhenTheMacIsBack() async throws {
        try await alone { folder, defaults in
            let client = StandInClient()
            let model = AppModel(client: client, offlineFolder: folder, defaults: defaults)
            model.heard(URLError(.notConnectedToInternet))
            let (memo, audio) = try waitingMemo(in: defaults)
            defer { try? FileManager.default.removeItem(at: audio) }
            await model.probe()
            await until { await !client.sent.isEmpty && IslandMemoQueue.all(in: defaults).isEmpty }
            try await Task.sleep(for: .milliseconds(100))
            #expect(await client.sent.map(\.clientId) == [memo.clientID])
            #expect(IslandMemoQueue.all(in: defaults).isEmpty)
        }
    }

    /// A memo goes with the zone it was said in, wherever the phone is by then. One kept by an older build
    /// has none, and goes with the phone's.
    @Test func aKeptMemoGoesWithItsOwnZone() async throws {
        try await alone { _, defaults in
            let client = StandInClient()
            let (memo, audio) = try waitingMemo(in: defaults)
            defer { try? FileManager.default.removeItem(at: audio) }
            #expect(memo.timeZone == TimeZone.current.identifier)
            IslandMemoQueue.update(memo.clientID, in: defaults) { $0.timeZone = "Asia/Kathmandu" }
            IslandMemo.flush(client: client, defaults: defaults)
            await until { await !client.sent.isEmpty && IslandMemoQueue.all(in: defaults).isEmpty }
            #expect(await client.sent.map(\.timeZone) == ["Asia/Kathmandu"])
            let older = Data(#"{"clientID":"old","transcript":"Rain barrels","seconds":3,"recorded":0}"#.utf8)
            #expect(try JSONDecoder().decode(PendingIslandMemo.self, from: older).timeZone == nil)
        }
    }

    /// Unpairing says how many memos would go with it, then takes them, words and audio: kept, they
    /// went to the next Mac this phone was paired with.
    @Test func aKeptMemoGoesWithThePairing() async throws {
        try await alone { folder, defaults in
            let model = AppModel(client: StandInClient(), offlineFolder: folder, defaults: defaults)
            let (_, audio) = try waitingMemo(in: defaults)
            defer { try? FileManager.default.removeItem(at: audio) }
            #expect(model.unsentBeforeUnpair == "1 voice memo hasn't reached \(Brand.name)")
            #expect(AppModel.unsent(messages: 2, memos: 1, todos: 0) == "2 messages and 1 voice memo haven't reached \(Brand.name)")
            unpair(model)
            #expect(IslandMemoQueue.all(in: defaults).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: audio.path))
            #expect(model.unsentBeforeUnpair == nil)
        }
    }

    /// Practice data takes anything, so a memo for the person's own Mac isn't given to it.
    @Test func practiceDataLeavesAKeptMemoAlone() async throws {
        try await alone { _, defaults in
            let (memo, audio) = try waitingMemo(in: defaults)
            defer { try? FileManager.default.removeItem(at: audio) }
            IslandMemo.flush(client: FixtureBrainClient(), defaults: defaults)
            try await Task.sleep(for: .seconds(1))
            #expect(IslandMemoQueue.all(in: defaults) == [memo])
        }
    }

    /// A memo left in practice data goes with it: it went to the first Mac the phone was paired with.
    @Test func aPracticeMemoStaysInPracticeData() async throws {
        try await alone { folder, defaults in
            let phone = UserDefaults.standard, keys = [BrainSource.key, BrainSource.chosenKey, LiveBrainClient.hostKey]
            let settings = keys.map { phone.object(forKey: $0) }
            defer { for (key, value) in zip(keys, settings) { phone.set(value, forKey: key) } }
            phone.removeObject(forKey: LiveBrainClient.hostKey)
            let model = AppModel(client: FixtureBrainClient(), offlineFolder: folder, defaults: defaults)
            let (_, audio) = try waitingMemo(in: defaults)
            defer { try? FileManager.default.removeItem(at: audio) }
            model.usePracticeData(false)
            #expect(IslandMemoQueue.all(in: defaults).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: audio.path))
        }
    }

    /// Paired again with the same Mac, a memo its thread was still to send is left for the queue to send:
    /// the thread is gone, and it waited for the next launch.
    @Test func aMemoOutlivesItsThread() async throws {
        try await alone { folder, defaults in
            let client = StandInClient()
            await client.set(send: .fails(URLError(.cannotConnectToHost)))
            let model = AppModel(client: client, offlineFolder: folder, defaults: defaults)
            let (memo, audio) = try waitingMemo(in: defaults)
            defer { try? FileManager.default.removeItem(at: audio) }
            model.currentConversation.sendMemo(MemoRecording(clientID: memo.clientID, file: audio, transcript: "Rain barrels", seconds: 3))
            await until { await !client.sent.isEmpty && !model.currentConversation.isResponding }
            #expect(IslandMemo.unsent(in: defaults).isEmpty)
            model.connect(client)
            #expect(IslandMemo.unsent(in: defaults).map(\.clientID) == [memo.clientID])
        }
    }

    /// Two presses, one right after the other: one memo. The second started another over the first, and
    /// what was said into the first was lost. A memo that can't start leaves the next one free to.
    @Test(.timeLimit(.minutes(1))) func aSecondPressDoesntStartOverTheFirst() async throws {
        await Self.roomForAnIsland()
        let recorder = MemoRecorder(), first = Listener(), second = Listener()
        first.standIn = .init()
        second.standIn = .init()
        // Begun here and now, so it's the first: two let go side by side began in either order.
        let one = Task.immediate { await recorder.recordInIsland(thread: "t1", with: first) }
        #expect(await recorder.recordInIsland(thread: "t2", with: second) == false)
        #expect(await one.value)
        #expect(first.isActive && !second.isActive)
        await recorder.discard()

        // Ended while the last memo's island was on its way out: nothing of it stays.
        let third = Listener()
        third.standIn = .init()
        let starting = Task { await recorder.recordInIsland(with: third) }
        await until { recorder.isOn }
        await recorder.discard()
        _ = await starting.value
        #expect(!recorder.isOn && !third.isActive && recorder.activityID == nil)

        let fourth = Listener()
        fourth.standIn = .init()
        #expect(await recorder.recordInIsland(with: fourth))
        await recorder.discard()
    }

    /// Ten seconds on or back, and never past an end: VoiceOver had only Play from where it was.
    @Test func aClipSkipsTenSeconds() async throws {
        try await alone { folder, _ in
            let file = folder.appending(path: "clip.wav"), playback = AudioPlayback()
            try ClipTests.tone(seconds: 25, to: file)
            let clip = AudioClip(id: "clip", url: file, duration: 25, levels: AudioClip.placeholder)
            playback.play(clip)
            playback.pause()
            let start = playback.elapsed
            playback.skip(clip, by: 10)
            #expect(playback.isPlaying && abs(playback.elapsed - start - 10) < 0.5)
            playback.pause()
            playback.skip(clip, by: -10)
            #expect(abs(playback.elapsed - start) < 0.5)
            playback.pause()
            playback.skip(clip, by: -10)
            #expect(playback.elapsed < 0.2)
            playback.stop()
        }
    }

    /// Forward past the end is the end. Paused near it, or never played and shorter than ten seconds, a
    /// memo started again from the top, and so did one dragged to its end.
    @Test func aClipSkippedPastItsEndIsOver() async throws {
        try await alone { folder, _ in
            let playback = AudioPlayback()
            @MainActor func clip(_ seconds: Double) throws -> AudioClip {
                let file = folder.appending(path: "clip-\(Int(seconds)).wav")
                try ClipTests.tone(seconds: seconds, to: file)
                return AudioClip(id: "clip-\(Int(seconds))", url: file, duration: seconds, levels: AudioClip.placeholder)
            }
            let long = try clip(25), short = try clip(6)
            for toTheEnd in [{ playback.skip(long, by: 10) }, { playback.seek(long, to: 1) }] {
                playback.seek(long, to: 0.8)
                playback.pause()
                toTheEnd()
                #expect(!playback.isPlaying && playback.current == nil && playback.elapsed == 0)
            }
            playback.skip(short, by: 10)
            #expect(!playback.isPlaying)
            // One further back still plays on from there.
            playback.seek(long, to: 0.4)
            playback.skip(long, by: 10)
            #expect(playback.isPlaying && playback.elapsed > 19)
            playback.stop()
        }
    }

    /// A clip that ends turns the audio session off only when no mic has it.
    @Test func aClipThatEndsLeavesTheMicItsSession() async {
        let playback = AudioPlayback()
        #expect(!playback.sessionIsTaken)
        playback.listening = true
        #expect(playback.sessionIsTaken)
        playback.listening = false
        playback.conversing = true
        #expect(playback.sessionIsTaken)
        playback.conversing = false
        MemoRecorder.shared.lock(Listener())
        #expect(playback.sessionIsTaken)
        await MemoRecorder.shared.discard()
        #expect(!playback.sessionIsTaken)
    }

    private static func voice(seconds: Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: MemoAudioWriter.sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * MemoAudioWriter.sampleRate)))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = Float(0.2 * sin(Double(i) * 0.06)) }
        return buffer
    }

    private actor Landed {
        private(set) var order: [String] = []
        private(set) var begun = false
        func begin() { begun = true }
        func add(_ update: String) { order.append(update) }
    }
}
