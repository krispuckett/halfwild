import AVFoundation
import Observation
import os
import Speech

/// Speech to text on the phone, with Apple's SpeechAnalyzer. A hold or dictation sends
/// only its words; a hold locked into a voice memo keeps its audio too, written
/// as it's heard (MemoAudioWriter), and goes to the agent with the words.
@MainActor @Observable
final class Listener {
    enum Phase: Equatable { case idle, preparing, listening, paused, finishing }

    private(set) var phase: Phase = .idle
    /// Words the model has settled on, and the words still being heard (they can change).
    private(set) var settled = ""
    private(set) var hearing = ""
    /// How loud you are right now, 0 to 1.
    private(set) var level: Double = 0
    /// Why the last try didn't start, in plain words.
    private(set) var problem: String?
    /// This take records with no words: the phone has no speech to text yet, so only a memo's
    /// audio is kept and it goes without a transcript.
    private(set) var wordless = false

    /// The dots' physics, fed from the same mic tap. Made on the first take.
    private(set) var bands: VoiceBands?

    /// Settled phrases, then the tail still settling, joined by a space.
    var transcript: String {
        if hearing.isEmpty { return settled }
        return settled.isEmpty ? hearing : settled + " " + hearing
    }
    var isActive: Bool { phase != .idle }
    /// The mic is open and what's said is kept, though speech to text may still be getting ready.
    private(set) var isHearing = false
    /// The mic has opened in this take, though it may have been let go of since.
    @ObservationIgnored private(set) var hasOpened = false

    /// What the take is doing, for the field; nil with none on.
    var status: String? {
        switch phase {
        case .preparing: isHearing ? "Listening" : "One moment"
        case .listening, .finishing: "Listening"
        case .paused: "Paused"
        case .idle: nil
        }
    }

    /// Held by a talk conversation (TalkLoop): the mic keeps running between
    /// takes, so the app stays awake with the phone locked while a reply is on its way,
    /// and the next take needs no fresh start, which iOS can refuse in the background.
    /// Its session plays the replies too, so its mode is .default: .measurement plays
    /// them quietly through the speaker.
    @ObservationIgnored var holdsMic = false

    /// Holds write their audio to a file as well, so a take can become a voice memo when
    /// you lock it. Set before begin(); a take that stays a hold drops the file.
    @ObservationIgnored var recordsAudio = false
    /// The take is a locked voice memo: whatever stops the mic (a call, Siri, AirPods
    /// arriving) pauses it and it picks up again when it can, instead of ending it.
    @ObservationIgnored var keepsGoing = false
    /// Cancelled, and still letting go of the mic: nothing on screen waits for that.
    private(set) var isThrownAway = false
    /// Started away from the app (the island memo): iOS denies a background app a
    /// session that would interrupt other audio ("Cannot interrupt others", -12985),
    /// so this one ducks what's playing instead of stopping it.
    @ObservationIgnored var startsAway = false
    /// A memo that ends when the system stops the mic (a call, Siri, a new route) instead of
    /// waiting to pick up again: the island memo, whose words so far go as they are.
    @ObservationIgnored var onSystemStop: (@MainActor () async -> Void)?
    /// Told when a memo pauses or listens again, whoever did it (you, a call, Siri, a new
    /// route), so the island's clock stops and starts with the mic.
    @ObservationIgnored var onMemoPhase: (@MainActor () -> Void)?
    /// The take's recording file made: a memo locked before its mic started is kept for a rescue
    /// from here.
    @ObservationIgnored var onRecording: (@MainActor (URL) -> Void)?
    /// The memo's audio while it's being written.
    @ObservationIgnored private(set) var writer: MemoAudioWriter?
    /// A finished memo's audio, closed, for MemoRecorder to take.
    @ObservationIgnored private(set) var recording: MemoAudioWriter?
    /// Paused by you, not by the system: it waits for your Resume.
    @ObservationIgnored private var pausedByPerson = false
    @ObservationIgnored private var comeback: Task<Void, Never>?
    @ObservationIgnored private var comebackTries = MicComeback()

    // Made on first use: the composer (and this) is re-created on every redraw.
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var feed: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var tap: AudioTap?
    @ObservationIgnored private var results: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// The start's wait for speech to text, while there is one.
    @ObservationIgnored private var speechWait: Wait<Speech>?
    /// A memo's pause still settling (your Pause, a call, Siri, AirPods), kept so a Send meanwhile
    /// waits for it.
    @ObservationIgnored private var suspending: Task<Void, Never>?
    @ObservationIgnored private var rehearsal: Task<Void, Never>?
    /// Watches for whatever stops the mic under a take (a call, Siri, a new route).
    @ObservationIgnored private var watchers: [any NSObjectProtocol] = []
    /// A new route before this is the mic's own opening settling.
    @ObservationIgnored private var settlesUntil: ContinuousClock.Instant?
    /// Why the mic stopped while the take was still starting.
    @ObservationIgnored private var stoppedStarting: String?
    /// Buffers the analyzer's converter refused this take, and the first refusal, logged once
    /// when the take ends.
    @ObservationIgnored private var dropped = 0
    @ObservationIgnored private var firstDrop: String?

    /// The one audio session every take shares.
    private static let session = SharedSession()

    /// The device log (Console: subsystem Brand.appID, category Listener): how a
    /// take started, stopped and settled, in counts and reasons, never your words.
    nonisolated static let log = Logger(subsystem: Brand.appID, category: "Listener")

    /// Fetches the speech model ahead of the first use, so the first hold isn't a download.
    static func installModel() async {
        let module = await makeModule()
        try? await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
    }

    /// Apple's newer speech model with live results (the progressive transcription preset):
    /// the older dictation model wasn't as good.
    private static func makeModule() async -> SpeechTranscriber {
        let locale = await language(of: Locale.preferredLanguages.map(Locale.init(identifier:)) + [.current],
                                    supported: { await SpeechTranscriber.supportedLocale(equivalentTo: $0) })
        return SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    }

    /// What a take is heard in: the first of the phone's languages that speech to text knows, and US
    /// English when it knows none of them. English is always the US model. Everyone was heard in English,
    /// whatever they spoke.
    nonisolated static func language(of phone: [Locale], supported: @Sendable (Locale) async -> Locale?) async -> Locale {
        let english = Locale(identifier: "en_US")
        for locale in phone {
            guard let code = locale.language.languageCode, code != .english else { break }
            // Only that language: another one's model would write wrong words.
            if let found = await supported(locale), found.language.languageCode == code { return found }
        }
        return await supported(english) ?? english
    }

    /// Why a take can't start, when that's known before the mic is asked for. Said at once: the bar's scene
    /// used to come and go over these words.
    private var refusal: String? {
        #if DEBUG
        if Self.practice || standIn != nil { return nil }
        #endif
        if isMicOff { return Self.micOff }
        // A memo is audio first, as in start.
        return recordsAudio || SpeechTranscriber.isAvailable ? nil : Self.noSpeech
    }

    private var isMicOff: Bool {
        #if DEBUG
        if pretendsMicOff { return true }
        #endif
        return AVAudioApplication.shared.recordPermission == .denied
    }

    /// Starts listening; false if it couldn't (the reason is in `problem`).
    @discardableResult
    func begin() async -> Bool {
        guard phase == .idle else { return false }
        settled = ""
        hearing = ""
        // A memo locked before this ran goes on to start, and waits paused with the reason on its card: turned
        // away here, it and its island's clock ran on with nothing recording.
        problem = keepsGoing ? nil : refusal
        hasOpened = false
        guard problem == nil else { return false }
        phase = .preparing
        let bands = self.bands ?? VoiceBands()
        self.bands = bands
        pausedByPerson = false
        comebackTries.reset()
        recording = nil
        if recordsAudio { makeWriter() }
        #if DEBUG
        bands.start(practice: Self.practice)
        if Self.practice { rehearse(); return true }
        #else
        bands.start()
        #endif
        makeTap()
        #if DEBUG
        let task = Task { if let standIn { await start(with: standIn) } else { await start() } }
        #else
        let task = Task { await start() }
        #endif
        starting = task
        await task.value
        return phase == .listening
    }

    /// The take's recording file. There may be none, as with the phone's storage full: a hold still writes its
    /// words down, and a memo waits paused (start).
    private func makeWriter() {
        #if DEBUG
        if pretendsNoRoom { return }
        #endif
        writer = try? MemoAudioWriter(url: Self.newRecordingURL())
        if let writer { onRecording?(writer.url) }
    }

    /// Stops listening and returns everything heard, settled.
    func finish() async -> String {
        #if DEBUG
        if rehearsal != nil { return endRehearsal() }
        #endif
        stopHearing()
        // A memo goes without its words rather than wait on a model still downloading.
        if keepsGoing { waitForSpeechBriefly() }
        await starting?.value
        // A pause on its way lands first, and the memo ends paused, whole:
        // a Send in that second or two found it still settling and threw the whole memo away.
        await suspending?.value
        comeback?.cancel()
        // A paused memo's words are all settled already; it ends where it is.
        if phase == .paused {
            let words = transcript
            keepRecording()
            reset()
            return words
        }
        // An interruption may have ended the take already; its words are still here.
        guard phase == .listening else {
            // Nothing listening (a memo locked on a mic that never started): the take is over all
            // the same, so it's no memo any more. Left on, the next plain hold acted as a memo.
            if phase == .idle { keepsGoing = false }
            return phase == .idle ? transcript : ""
        }
        phase = .finishing
        // The mic stops, but the session stays up until the last words have settled:
        // a memo ended from the Lock Screen, the island or the Action Button let the session
        // go first, and the app could be put away with its last words still in the analyzer.
        stopAudio(keepingSession: true)
        await settle("finish")
        await results?.value
        releaseSession()
        let words = transcript
        // A hold or dictation heard nothing it could write down: say why, in the field.
        let unheard = wordless && !keepsGoing
        keepRecording()
        reset()
        if unheard { problem = Self.noSpeech }
        return words
    }

    /// Said when a memo's recording file can't be made.
    static let noRoom = "Couldn't make the recording. This phone's storage may be full."
    static let micOff = "Microphone is off for \(Brand.name) in Settings"
    /// Said when speech to text isn't on the phone and a take needed words.
    static let noSpeech = "Speech to text isn't on this phone yet. Voice memos still record: hold the mic and slide up."

    /// A memo keeps its audio for MemoRecorder; any other take drops it.
    private func keepRecording() {
        guard let writer else { return }
        self.writer = nil
        if keepsGoing {
            writer.close()
            recording = writer
        } else {
            writer.discard()
        }
    }

    /// Hands over a finished memo's audio (once).
    func takeRecording() -> MemoAudioWriter? {
        defer { recording = nil }
        return recording
    }

    // MARK: Voice memos

    /// You paused the memo: the mic stops, every word so far is kept, and so is the file.
    func pause() async {
        guard keepsGoing else { return }
        // Settling into a pause already (a call, Siri, a new route): your Pause holds it there.
        // Ignored, the mic came back on its own once the call ended.
        if phase == .finishing, let settling = suspending {
            pausedByPerson = true
            comeback?.cancel()
            await settling.value
            return
        }
        guard phase == .preparing || phase == .listening else { return }
        pausedByPerson = true
        comeback?.cancel()
        // Speech to text still getting ready: the mic stops now, and the pause lands once the start
        // is done. Ignored, it went on recording under a Pause that did nothing.
        if phase == .preparing {
            stopHearing()
            waitForSpeechBriefly()
            await starting?.value
        }
        await suspend("person paused")
    }

    /// Locked from a hold that has no recording file: paused, saying why, as a memo that starts with none is.
    func pauseWithNoFile() async {
        if writer == nil { await pause() }
    }

    /// Your Resume, or the system giving the mic back.
    func resume() {
        guard keepsGoing, phase == .paused else { return }
        pausedByPerson = false
        comeback?.cancel()
        comebackTries.reset()
        restart()
    }

    var isPaused: Bool { phase == .paused }

    /// Stops the mic under a memo without ending it: the words heard settle first, then the
    /// session goes (as finish does).
    private func suspend(_ reason: String) async {
        guard phase == .listening else { return }
        Self.log.notice("suspend: \(reason, privacy: .public), \(Int(self.writer?.seconds ?? 0))s recorded")
        phase = .finishing
        // Its own task, so a Send meanwhile waits for it.
        let pausing = Task { await settleIntoPause() }
        suspending = pausing
        await pausing.value
        suspending = nil
    }

    /// The rest of a suspend: the mic stops, the words settle, the session goes, then paused.
    private func settleIntoPause() async {
        writer?.setPaused(true)
        stopAudio(keepingSession: true)
        await settle("suspend")
        await results?.value
        releaseSession()
        settled = transcript
        hearing = ""
        unwatch()
        analyzer = nil
        feed = nil
        tap = nil
        results = nil
        level = 0
        bands?.stop()
        // Thrown away meanwhile, it has none either, and nothing to say.
        if keepsGoing, writer == nil { problem = Self.noRoom }
        phase = .paused
        memoMoved()
    }

    /// The words heard so far, settled. A failure is logged; what had settled already stays.
    private func settle(_ moment: String) async {
        do {
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            Self.log.error("finalize at \(moment, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// A memo paused or is listening again: the recorder hears of it.
    private func memoMoved() {
        guard keepsGoing else { return }
        onMemoPhase?()
    }

    /// Listens again under the same memo: a new analyzer, the same file, the words kept.
    private func restart() {
        phase = .preparing
        // None could be made before: there may be room now.
        if writer == nil { makeWriter() }
        writer?.setPaused(false)
        makeTap()
        bands?.start()
        #if DEBUG
        if Self.practice { rehearse(); return }
        #endif
        starting = Task { await start() }
    }

    /// The system stopped the mic under a memo (a call, Siri, a new route): paused, then
    /// tried again every couple of seconds until the mic comes back or you end it.
    private func comeBackWhenFree() {
        comeback?.cancel()
        comeback = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.keepsGoing, !self.pausedByPerson else { return }
                guard self.phase == .paused, self.comebackTries.another() else { return }
                self.restart()
                await self.starting?.value
                if self.phase == .listening { return }
            }
        }
    }

    private static func newRecordingURL() -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Memos/recording", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "\(UUID().uuidString).caf")
    }

    func clearProblem() { problem = nil }

    func cancel() async {
        isThrownAway = true
        defer { isThrownAway = false }
        comeback?.cancel()
        keepsGoing = false
        writer?.discard()
        writer = nil
        #if DEBUG
        if rehearsal != nil { _ = endRehearsal(); return }
        #endif
        stopHearing()
        speechWait?.end()
        await starting?.value
        // A pause on its way lands first, as it does in finish. Without it,
        // a discard during the settling pause returned while the pause was still running; the
        // phase landed on .paused afterwards with keepsGoing already false and comeback cancelled,
        // so nothing was left to reset it and every later begin failed its idle guard. Holds,
        // dictation and memos all stopped until the next launch.
        await suspending?.value
        if phase == .paused {
            reset()
            return
        }
        guard phase == .listening else { return }
        phase = .finishing
        stopAudio()
        await analyzer?.cancelAndFinishNow()
        results?.cancel()
        reset()
    }

    // MARK: Setup

    /// The transcriber and what feeds it, for a take that writes words down. Made and used on the
    /// main actor, once.
    private struct Speech: @unchecked Sendable {
        let module: SpeechTranscriber
        let analyzer: SpeechAnalyzer
        let converter: AnalyzerInputConverter
        let stream: AsyncStream<AnalyzerInput>
        let feed: AsyncStream<AnalyzerInput>.Continuation
    }

    /// Speech to text, ready to listen. Throws when the phone has none yet (the simulator never
    /// has, and a new phone may still be downloading its model).
    private static func prepareSpeech() async throws -> Speech {
        guard SpeechTranscriber.isAvailable else { throw Problem(noSpeech, lasting: true) }
        let module = await makeModule()
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await install.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])
        let (stream, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        return Speech(module: module, analyzer: analyzer, converter: converter, stream: stream, feed: feed)
    }

    private func start() async {
        stoppedStarting = nil
        do {
            // With nowhere to keep it, a memo waits: it would count on, and send nothing.
            guard !keepsGoing || writer != nil else { throw Problem(Self.noRoom, lasting: true) }
            guard !isMicOff, await AVAudioApplication.requestRecordPermission() else {
                throw Problem(Self.micOff, lasting: true)
            }
            // Speech recognition is asked for too, so on-device dictation is never refused for want of it.
            _ = await Self.requestSpeechAuthorization()
            // A memo is audio first: with no speech to text it records all the same, and goes
            // without words. Any other take needs the words.
            guard writer != nil || SpeechTranscriber.isAvailable else { throw Problem(Self.noSpeech, lasting: true) }
            // Speech to text gets ready while the mic opens, and hears what was said meanwhile first
            // (AudioTap): one after the other, the first words of a take were lost.
            let preparing = Task { try await Self.prepareSpeech() }
            let wait = Wait(for: preparing)
            speechWait = wait
            defer {
                preparing.cancel()
                speechWait = nil
            }

            // Off the main actor: activation can stall for tens of milliseconds. The session
            // is MicSetup's: Talk keeps its own (AirPods play, the phone's mic listens), and
            // everything else listens through AirPods when they're in.
            // A conversation's mic is already up between takes, session and all.
            let conversing = holdsMic
            let away = startsAway
            Self.session.take(self)
            if self.engine?.isRunning != true {
                try await Task.detached(priority: .userInitiated) {
                    let session = AVAudioSession.sharedInstance()
                    var setup = MicSetup.plan(conversing: conversing, startsAway: away)
                    do {
                        try session.setCategory(.playAndRecord, mode: setup.mode, options: setup.options)
                    } catch {
                        // Bluetooth listening refused (a route or a beta that won't take it): the
                        // phone's mic as before, so the take still starts.
                        guard setup.allowsBluetoothInput else { throw error }
                        Listener.log.error("Bluetooth mic refused: \(String(describing: error), privacy: .public)")
                        setup = setup.phoneOnly
                        try session.setCategory(.playAndRecord, mode: setup.mode, options: setup.options)
                    }
                    try session.setActive(true)
                    // The session lists a Bluetooth mic only once its category allows one.
                    let bluetooth = session.availableInputs?.first {
                        MicSetup.isBluetooth($0.portType) || $0.bluetoothMicrophoneExtension != nil
                    }
                    switch setup.input(hasBluetoothInput: bluetooth != nil) {
                    case .bluetooth:
                        guard let bluetooth else { break }
                        try? session.setPreferredInput(bluetooth)
                        // The route takes a moment to move; the tap waits for it, up to a second.
                        var waited = 0
                        while session.currentRoute.inputs.first?.uid != bluetooth.uid, waited < 20 {
                            try? await Task.sleep(for: .milliseconds(50))
                            waited += 1
                        }
                    case .phone:
                        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                            try? session.setPreferredInput(builtIn)
                        }
                    }
                }.value
            }

            let format = try await openMic()
            hasOpened = true
            // Let go already: the mic stops here, and only what was said by then is written down.
            if let tap, tap.isClosed { stopHearing() } else { isHearing = true }

            try await listen(once: wait, rate: format.sampleRate)
        } catch {
            didNotStart(error)
        }
    }

    /// The mic is open: the take is listening once speech to text is ready, or once a memo has stopped
    /// waiting for it.
    private func listen(once ready: Wait<Speech>, rate: Double) async throws {
        // What kept a memo from coming back is over: its reason stayed on the card, and then in the message bar.
        // Over from here, as it's recording already: speech to text can take minutes to be ready.
        problem = nil
        // Sent or paused before the wait began.
        if keepsGoing, tap?.isClosed == true { waitForSpeechBriefly() }
        let speech: Speech?
        do {
            speech = try await ready.value()
        } catch {
            guard writer != nil else { throw error }
            Self.log.notice("no speech to text (\(String(describing: error), privacy: .public)): recording audio only")
            speech = nil
        }
        wordless = speech == nil
        if let speech {
            let module = speech.module
            results = Task { [weak self] in
                do {
                    for try await result in module.results {
                        self?.take(String(result.text.characters), final: result.isFinal)
                    }
                } catch is CancellationError {
                } catch {
                    // The transcriber gave up mid-take: the rest of it goes unheard.
                    Self.log.error("results ended early: \(String(describing: error), privacy: .public)")
                }
            }
            let early = await tap?.hear(with: speech.converter, into: speech.feed) ?? 0
            Self.log.notice("speech to text ready, \(String(format: "%.1f", early), privacy: .public)s waiting for it")
            try await speech.analyzer.start(inputSequence: speech.stream)
        } else {
            tap?.hearsNoWords()
        }

        self.analyzer = speech?.analyzer
        self.feed = speech?.feed
        phase = .listening
        comebackTries.reset()
        // Which mic it is, by kind and never by name, and whether AirPods record at full
        // quality.
        let session = AVAudioSession.sharedInstance()
        let mic = session.currentRoute.inputs.first
        let full = mic?.bluetoothMicrophoneExtension?.highQualityRecording.isEnabled ?? false
        let kind = keepsGoing ? "memo" : holdsMic ? "talk" : recordsAudio ? "hold" : "dictation"
        Self.log.notice("listening: \(kind, privacy: .public) on \(mic?.portType.rawValue ?? "no input", privacy: .public), \(Int(rate)) Hz, mode \(session.mode.rawValue, privacy: .public), high quality \(full)")
        memoMoved()
        if let reason = stoppedStarting { stopped(reason) }
    }

    private func didNotStart(_ error: any Error) {
        // Thrown away before it began isn't a failure.
        if !(error is CancellationError) {
            problem = (error as? Problem)?.message ?? "Couldn't start listening. \(error.localizedDescription)"
        }
        // In the device log, so a failure away from the app says why.
        Self.log.error("didn't start: \(String(describing: error), privacy: .public)")
        // The session goes off the main actor: deactivating can stall it.
        stopAudio(keepingSession: true)
        if !holdsMic, Self.session.letGo(self) {
            Task.detached { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
        results?.cancel()
        // A memo whose mic won't come back yet (a call still on) waits, whole. One with no file waits too: let go
        // of here, it stayed on with its island's clock running and nothing recording.
        if keepsGoing {
            analyzer = nil
            feed = nil
            tap = nil
            results = nil
            level = 0
            unwatch()
            // As in any pause: the voice's lines moved on over a memo that hears nothing.
            bands?.stop()
            writer?.setPaused(true)
            if writer == nil, problem == nil { problem = Self.noRoom }
            phase = .paused
            memoMoved()
            // Tried again only for what passes (a call still on). The mic off in Settings
            // won't change by itself: the memo waits for your Resume or Send.
            let lasting = (error as? Problem)?.lasting ?? false
            if !pausedByPerson, !lasting { comeBackWhenFree() }
            return
        }
        writer?.discard()
        writer = nil
        reset()
    }

    /// A memo sent or paused, or one a call stopped, while speech to text gets ready: ready in a
    /// moment, it still writes down what was said. A model still downloading can take minutes.
    private func waitForSpeechBriefly() {
        guard let speechWait else { return }
        Task {
            try? await Task.sleep(for: Self.briefly)
            speechWait.end()
        }
    }
    private static let briefly: Duration = .seconds(2)

    /// What this take hears with, made as it begins, so letting go can close it however far the
    /// start has come.
    private func makeTap() {
        isHearing = false
        tap = AudioTap(spectrum: bands?.spectrum, bands: bands?.rawBands, trace: bands?.trace, writer: writer) { [weak self] value in
            Task { @MainActor in self?.level = value }
        }
    }

    /// Let go while the take was still starting: nothing after this is heard. Without it, the mic
    /// went on listening until speech to text was ready.
    private func stopHearing() {
        guard phase == .preparing else { return }
        tap?.close()
        isHearing = false
        if !holdsMic { engine?.stop() }
        stoppedStarting = nil
        level = 0
    }

    // MARK: The engine

    /// How long after the mic opens a new route is taken for the opening's own.
    private static let settles: Duration = .milliseconds(1_500)

    /// The engine going and heard by this take, once the mic's format is real. Returns that format.
    private func openMic() async throws -> AVAudioFormat {
        let engine = self.engine ?? AVAudioEngine()
        self.engine = engine
        let opens = !engine.isRunning
        // A Bluetooth route can report a zero-rate format for a beat, and a tap
        // installed then crashes the app. Wait it out or decline.
        var waited = 0
        while !Self.isReal(engine.inputNode.outputFormat(forBus: 0)), waited < 8 {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 1
        }
        let format = try startEngine()
        settlesUntil = opens ? .now + Self.settles : nil
        return format
    }

    private static func isReal(_ format: AVAudioFormat) -> Bool { format.sampleRate > 0 && format.channelCount > 0 }

    /// An engine kept from before AirPods came or went can still have the old mic's rate, and iOS
    /// refuses its tap: every take after it failed until the next launch. A new engine reads the
    /// rate the mic has now.
    @discardableResult
    private func startEngine() throws -> AVAudioFormat {
        if let input = engine?.inputNode,
           MicSetup.isStale(hardware: input.inputFormat(forBus: 0).sampleRate, tap: input.outputFormat(forBus: 0).sampleRate) {
            Self.log.notice("the engine kept an old mic's rate, on a new one")
            replaceEngine()
            return try startEngineOnce()
        }
        do {
            return try startEngineOnce()
        } catch {
            Self.log.notice("the engine refused (\(String(describing: error), privacy: .public)), on a new one")
            replaceEngine()
            return try startEngineOnce()
        }
    }

    private func startEngineOnce() throws -> AVAudioFormat {
        let engine = self.engine ?? AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard Self.isReal(format), let tap else { throw Problem("The microphone didn't come up. Try again.") }
        input.removeTap(onBus: 0)
        // The analyzer's converter takes the classic buffer type, so each one is copied.
        try input.installAudioTap(onBus: 0, bufferSize: Self.tenth(at: format.sampleRate), format: format) { buffer, time in
            tap.handle(AVAudioPCMBuffer(copying: buffer), time)
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        if watchers.isEmpty { watchers = Self.watchForStops(of: engine, for: self) }
        return format
    }

    /// A tenth of a second, the bottom of the range the tap supports, at the rate the mic has. A fixed 4,800
    /// was three times that on a headset's 16,000 a second: more of the voice than the scene keeps
    /// (VoiceTrace), and more to lose at the end of a take.
    nonisolated static func tenth(at rate: Double) -> AVAudioFrameCount { AVAudioFrameCount((rate / 10).rounded(.up)) }

    private func replaceEngine() {
        if let engine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        unwatch()
        engine = AVAudioEngine()
    }

    private func unwatch() {
        for watcher in watchers { NotificationCenter.default.removeObserver(watcher) }
        watchers = []
    }

    /// Off the main actor on purpose: the system answers on a background queue, and a
    /// callback formed inside this main-actor class would trap there (Swift 6 checks).
    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
    }

    /// A call, Siri or a new route stops the engine under a take, and nothing more is heard. Leaving
    /// the app doesn't: the mic keeps going in the background, so TalkButton ends a take left
    /// running. Off the main actor on purpose, like the speech request:
    /// these arrive on whatever queue posted them, so each one hops over explicitly.
    nonisolated private static func watchForStops(of engine: AVAudioEngine, for listener: Listener) -> [any NSObjectProtocol] {
        let center = NotificationCenter.default
        // Each says why, for the device log: the kind of stop, the system's own reason
        // number, and the mic the route moved to, by kind.
        // iOS 27 reports an interruption with this one. The older interruption notice is
        // deprecated, but it's watched too in case a beta still sends only that.
        let inactive = center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: nil) { [weak listener] _ in
            Task { @MainActor in listener?.stopped("session went inactive") }
        }
        let interruption = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak listener] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            // 0 is one that's over (a call hung up): it stops nothing, least of all a memo picking up again.
            guard raw != 0 else { return }
            let type = raw.map { String($0) } ?? "-"
            let reason = (note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt).map { String($0) } ?? "-"
            Task { @MainActor in listener?.stopped("interruption, type \(type), reason \(reason)") }
        }
        let change = center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak listener] _ in
            let mic = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "no input"
            Task { @MainActor in listener?.routeChanged("route changed, now \(mic)") }
        }
        return [inactive, interruption, change]
    }

    /// A new route under the take. AirPods can finish connecting a moment after the mic opened on
    /// them, which ended the take as it began: that one starts the engine again on the new route.
    /// Any other stops the take, as a call does.
    private func routeChanged(_ reason: String) {
        if phase == .preparing || phase == .listening, tap?.isClosed != true, let settlesUntil, .now < settlesUntil {
            // Going again already.
            if engine?.isRunning == true { return }
            do {
                try startEngine()
                Self.log.notice("\(reason, privacy: .public) as the mic opened, started again")
                return
            } catch {
                Self.log.error("didn't start again on the new route: \(String(describing: error), privacy: .public)")
            }
        }
        stopped(reason)
    }

    /// What the mic stopping does to a take: a listening one ends or pauses now, a starting one once
    /// it's listening (it said Listening on a stopped mic), and one settling, paused or over has let
    /// go already.
    enum StopHeard: Equatable { case now, onceListening, never }

    nonisolated static func heard(stopIn phase: Phase) -> StopHeard {
        switch phase {
        case .listening: .now
        case .preparing: .onceListening
        case .idle, .paused, .finishing: .never
        }
    }

    /// The mic stopped under the take (the field kept saying Listening while nothing
    /// was heard). Ends it and keeps the words heard so
    /// far; TalkButton leaves them in the field, unsent.
    private func stopped(_ reason: String) {
        switch Self.heard(stopIn: phase) {
        case .now: break
        case .onceListening:
            // Let go already: the mic was done, and what was said still settles.
            guard tap?.isClosed != true else { return }
            stoppedStarting = reason
            // A memo pauses and comes back by itself; it can't while it waits on a model.
            if keepsGoing { waitForSpeechBriefly() }
            return
        case .never: return
        }
        Self.log.notice("stopped: \(reason, privacy: .public), \(self.keepsGoing ? "memo pauses" : "take ends", privacy: .public)")
        if keepsGoing {
            // The mic no longer keeps the app awake, and with the app away iOS could stop it here: the
            // island went on counting, and its memo was sent only once the app was opened.
            let time = BackgroundHold("Stopped memo")
            Task {
                await suspend(reason)
                if let onSystemStop { await onSystemStop() } else { comeBackWhenFree() }
                time.end()
            }
            return
        }
        writer?.discard()
        writer = nil
        stopAudio()
        let analyzer = self.analyzer
        Task { await analyzer?.cancelAndFinishNow() }
        results?.cancel()
        reset(keepingWords: true)
        problem = "Listening stopped"
    }

    private func take(_ words: String, final: Bool) {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if final {
            settled = settled.isEmpty ? text : settled + " " + text
            hearing = ""
        } else {
            hearing = text
        }
    }

    /// `keepingSession`: the session stays up until releaseSession(), for the words to settle
    /// first.
    private func stopAudio(keepingSession: Bool = false) {
        if let engine {
            // Held for a conversation, the mic keeps running; only this take's tap comes off.
            if engine.isRunning, !holdsMic { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        if let tap, let feed { tap.flush(into: feed) }
        if let tap {
            let (count, first) = tap.drops()
            dropped += count
            if firstDrop == nil { firstDrop = first }
        }
        feed?.finish()
        guard !keepingSession else { return }
        releaseSession()
    }

    /// The session goes, unless a conversation holds the mic (it lets go itself) or the next take
    /// has it already.
    private func releaseSession() {
        guard !holdsMic, Self.session.letGo(self) else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The conversation is over: the mic stops, unless a take is still using it (that take
    /// stops it itself), and the session goes too, unless a reply is still playing in it.
    func letGo(keepingSession: Bool) {
        holdsMic = false
        guard phase == .idle || phase == .finishing else { return }
        if let engine {
            if engine.isRunning { engine.stop() }
            engine.inputNode.removeTap(onBus: 0)
        }
        guard !keepingSession, Self.session.letGo(self) else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func reset(keepingWords: Bool = false) {
        // Once a take (a memo's pauses included), with how many and the first reason.
        if dropped > 0 {
            Self.log.error("converter refused \(self.dropped) buffers this take, first: \(self.firstDrop ?? "-", privacy: .public)")
        }
        dropped = 0
        firstDrop = nil
        keepsGoing = false
        unwatch()
        bands?.stop()
        analyzer = nil
        feed = nil
        tap = nil
        results = nil
        level = 0
        wordless = false
        if !keepingWords {
            settled = ""
            hearing = ""
        }
        phase = .idle
    }

    #if DEBUG
    /// The tests: a take at `phase`, with no mic.
    func testing(phase: Phase, hearing: Bool = false) {
        self.phase = phase
        isHearing = hearing
    }

    /// The tests: a memo with its mic open and speech to text as `ready` leaves it.
    func testing(memo writer: MemoAudioWriter, ready: @escaping @Sendable () async -> Void) {
        phase = .preparing
        keepsGoing = true
        self.writer = writer
        makeTap()
        isHearing = true
        let preparing = Task<Speech, any Error> {
            await ready()
            throw Problem(Self.noSpeech, lasting: true)
        }
        let wait = Wait(for: preparing)
        speechWait = wait
        starting = Task {
            do { try await listen(once: wait, rate: MemoAudioWriter.sampleRate) } catch { didNotStart(error) }
            preparing.cancel()
        }
    }

    func testingStop() { stopped("a call") }

    /// The tests: begin() with no mic. Speech to text is ready once `ready` is, having heard `words`,
    /// and the last of them take a moment to settle.
    struct StandIn {
        var words = "Rain barrels"
        var ready: @Sendable () async -> Void = {}
    }
    @ObservationIgnored var standIn: StandIn?
    /// The tests: the mic off for the app in Settings.
    @ObservationIgnored var pretendsMicOff = false
    /// The tests: a phone too full for a recording file.
    @ObservationIgnored var pretendsNoRoom = false

    private func start(with standIn: StandIn) async {
        isHearing = true
        hasOpened = true
        await standIn.ready()
        hearing = standIn.words
        results = Task { try? await Task.sleep(for: .milliseconds(200)) }
        phase = .listening
    }

    /// The simulator has no speech models; -demoTalk types practice words and fakes a voice.
    static let practice = ProcessInfo.processInfo.arguments.contains("-demoTalk")
        || ProcessInfo.processInfo.arguments.contains("-demoTalkLong")
        || ProcessInfo.processInfo.arguments.contains("-demoMemo")

    private func rehearse() {
        phase = .listening
        rehearsal = Task {
            // -demoTalkLong: a long take, to watch the oldest lines blur away.
            let long = ProcessInfo.processInfo.arguments.contains("-demoTalkLong")
            // -demoMemo: a rambling memo that keeps going, for the recording card.
            let memo = ProcessInfo.processInfo.arguments.contains("-demoMemo")
            let said = memo
                ? "Okay, a long one while I walk. First the garden, I keep going back and forth on whether the tomatoes go along the fence or in the raised bed, and I think it has to be the fence or they won't get the sun. Second, the potluck next week, I want to send everyone the sign-up list by Tuesday, and I need to book the room at the rec center. Third, remind me to pick up coffee, the dark one, before Friday. And then there's the letter to my sister, I think the ending needs to be shorter, less of a speech. Anyway that's most of it. One more thing, the bike needs air in the back tire, look at that tomorrow."
                : long
                ? "Okay so a few things for today. I want to finish grading before lunch, then look at the shelf again because it still leans, and after that I need to write Maya's birthday card and mail the package before the post office closes. Also remind me to call the dentist about the cleaning tomorrow morning."
                : "What's on my to-dos tomorrow, and did I send the field trip forms?"
            let words = said.split(separator: " ")
            for (i, word) in words.enumerated() {
                // The bar's scene draws the shape of each word, a hill to a syllable.
                let syllables = max(1, word.count / 3)
                for step in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(45))
                    guard !Task.isCancelled else { return }
                    level = 0.35 + 0.55 * abs(sin(Double(i * 6 + step) * 0.55))
                    bands?.trace.practice((0..<5).map { slice in
                        let t = (Double(step) + Double(slice) / 5) / 6 * Double(syllables)
                        let loud = 0.45 + 0.5 * abs(sin(Double(i) * 2.4 + floor(t) * 1.7))
                        return Float(loud * pow(sin(.pi * t.truncatingRemainder(dividingBy: 1)), 0.8) * (0.86 + 0.14 * sin(Double(i * 30 + step * 5 + slice) * 2.9)))
                    })
                    // The simulator has no mic: a quiet tone stands in, so a practice memo
                    // has real audio to time, send and play.
                    if let writer, let tone = Self.tone(level: level) { writer.write(tone) }
                }
                hearing += (hearing.isEmpty ? "" : " ") + word
                // A breath after a sentence, so the scene settles as it does for a real voice.
                if word.hasSuffix(".") { try? await Task.sleep(for: .milliseconds(900)) }
                else if word.hasSuffix(",") { try? await Task.sleep(for: .milliseconds(300)) }
            }
            level = 0.05
        }
    }

    private func endRehearsal() -> String {
        rehearsal?.cancel()
        rehearsal = nil
        let words = transcript
        keepRecording()
        reset()
        return words
    }

    /// 45 ms of a soft 220 Hz tone at 48 kHz, for practice memos.
    private static func tone(level: Double) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_160) else { return nil }
        buffer.frameLength = 2_160
        let samples = buffer.floatChannelData![0]
        for i in 0..<2_160 { samples[i] = Float(0.08 * level * sin(2 * .pi * 220 * Double(i) / 48_000)) }
        return buffer
    }
    #endif

    private struct Problem: Error {
        let message: String
        /// It won't pass by itself (the mic off in Settings, no speech to text), so trying again
        /// every couple of seconds does nothing.
        var lasting = false
        init(_ message: String, lasting: Bool = false) {
            self.message = message
            self.lasting = lasting
        }
    }
}

/// Waits for a task until it's done or the wait is ended, whichever is first. Cancelling the task
/// ends the wait only once the task notices, and a download may not.
struct Wait<Value: Sendable>: Sendable {
    private let outcome: AsyncThrowingStream<Value, any Error>
    private let ends: AsyncThrowingStream<Value, any Error>.Continuation

    init(for task: Task<Value, any Error>) {
        (outcome, ends) = AsyncThrowingStream.makeStream()
        let ends = ends
        Task {
            do {
                ends.yield(try await task.value)
                ends.finish()
            } catch {
                ends.finish(throwing: error)
            }
        }
    }

    /// Once: what the task gave, or CancellationError when the wait was ended first.
    func value() async throws -> Value {
        for try await value in outcome { return value }
        throw CancellationError()
    }

    func end() { ends.finish(throwing: CancellationError()) }
}

/// Which take has the audio session: the last to open it. The composer and the island memo each have
/// a listener of their own, and one still settling its words let the session go under the next,
/// which stopped with "Listening stopped".
@MainActor
final class SharedSession {
    private weak var holder: Listener?

    func take(_ listener: Listener) { holder = listener }

    /// Whether `listener` may turn the session off: not once another take has it.
    func letGo(_ listener: Listener) -> Bool {
        guard holder === listener else { return false }
        holder = nil
        return true
    }
}

/// The mic's session for a take (walk memos, AirPods in and the phone in a pocket,
/// came through at -31 to -47 dB and the transcriber lost most of them). Memos, holds and
/// dictation listen through a Bluetooth mic when one is there: AirPods at full quality where
/// they can, hands-free quality where they can't. Talk keeps its own setup, AirPods playing
/// the replies and the phone's mic listening. Every take is in .default mode: AirPods' full
/// quality takes no other, and the phone's mic gets the system's gain, where .measurement left
/// a pocket memo too faint.
struct MicSetup: Equatable {
    enum Input: Equatable { case phone, bluetooth }

    var mode: AVAudioSession.Mode
    var options: AVAudioSession.CategoryOptions

    /// `conversing`: a Talk conversation's take. `startsAway`: the island memo, which ducks
    /// what's playing (a background app may not interrupt it).
    static func plan(conversing: Bool, startsAway: Bool) -> MicSetup {
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if startsAway { options.insert(.duckOthers) }
        // Full quality falls back to hands-free on AirPods that can't; A2DP stays for
        // output-only headphones and speakers.
        if !conversing { options.formUnion([.allowBluetoothHFP, .bluetoothHighQualityRecording]) }
        return MicSetup(mode: .default, options: options)
    }

    /// Which mic to prefer once the session lists its inputs (it lists a Bluetooth one only
    /// when the category allows it).
    func input(hasBluetoothInput: Bool) -> Input {
        allowsBluetoothInput && hasBluetoothInput ? .bluetooth : .phone
    }

    var allowsBluetoothInput: Bool { options.contains(.allowBluetoothHFP) }

    /// The same without listening to Bluetooth, for a session that refuses it.
    var phoneOnly: MicSetup {
        MicSetup(mode: mode, options: options.subtracting([.allowBluetoothHFP, .bluetoothHighQualityRecording]))
    }

    /// An engine's tap still has another mic's rate than the one the hardware gives it now.
    static func isStale(hardware: Double, tap: Double) -> Bool {
        hardware > 0 && tap > 0 && hardware != tap
    }

    static func isBluetooth(_ port: AVAudioSession.Port) -> Bool {
        port == .bluetoothHFP || port == .bluetoothLE
    }
}

/// Runs on the audio thread: converts mic buffers for the analyzer, feeds the dots'
/// spectrum, and measures loudness for the button.
final class AudioTap: @unchecked Sendable {
    /// Nil until speech to text is ready, and for a memo recorded without it.
    private var converter: AnalyzerInputConverter?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    /// What the mic heard before speech to text was ready. Nil once that's settled.
    private var early: EarlyAudio<(AVAudioPCMBuffer, AVAudioTime)>? = EarlyAudio()
    private var closed = false
    /// When the last buffer the converter took began, by its engine's clock. Nil once an engine has
    /// started again.
    private var clock: Double? = 0
    private let spectrum: SpectrumAnalyzer?
    private let bands: OSAllocatedUnfairLock<[Double]>?
    private let trace: VoiceTrace?
    private let onLevel: @Sendable (Double) -> Void
    private let writer: MemoAudioWriter?
    private let lock = NSLock()
    /// Buffers the converter refused, and the first reason; the analyzer never heard them, and
    /// this says so instead of dropping them without a word.
    private var refused = 0
    private var firstRefusal: String?

    init(spectrum: SpectrumAnalyzer?, bands: OSAllocatedUnfairLock<[Double]>?, trace: VoiceTrace? = nil,
         writer: MemoAudioWriter?, onLevel: @escaping @Sendable (Double) -> Void) {
        self.spectrum = spectrum
        self.bands = bands
        self.trace = trace
        self.writer = writer
        self.onLevel = onLevel
    }

    func handle(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime) {
        guard !isClosed else { return }
        writer?.write(buffer)
        if let spectrum, let bands, let channel = buffer.floatChannelData, buffer.frameLength > 0 {
            let n = Int(buffer.frameLength)
            let dt = Float(n) / Float(max(buffer.format.sampleRate, 1))
            let normalized = spectrum.analyze(channel[0], count: n, dt: dt)
            bands.withLock { $0 = normalized }
            trace?.hear(channel[0], count: n, rate: buffer.format.sampleRate)
        }
        lock.withLock {
            if converter != nil {
                convert(buffer, time)
            } else {
                early?.add((buffer, time), seconds: Double(buffer.frameLength) / max(buffer.format.sampleRate, 1))
            }
        }
        onLevel(Self.loudness(of: buffer))
    }

    /// Speech to text is ready: it hears what waited for it, in order, then the mic itself. Returns
    /// the seconds that waited. Off the main thread, since each buffer is converted.
    @concurrent
    func hear(with converter: AnalyzerInputConverter, into feed: AsyncStream<AnalyzerInput>.Continuation) async -> Double {
        lock.withLock {
            self.converter = converter
            self.feed = feed
            let waiting = early
            early = nil
            for (buffer, time) in waiting?.items ?? [] { convert(buffer, time) }
            return waiting?.seconds ?? 0
        }
    }

    /// No speech to text for this take: nothing waits for it.
    func hearsNoWords() { lock.withLock { early = nil } }

    /// The take is over: what the mic hears after this isn't part of it.
    func close() { lock.withLock { closed = true } }
    var isClosed: Bool { lock.withLock { closed } }

    func flush(into feed: AsyncStream<AnalyzerInput>.Continuation) {
        lock.withLock {
            guard let converter else { return }
            do {
                for input in try converter.flush() { feed.yield(input) }
            } catch {
                refuse(error)
            }
        }
    }

    /// Called with the lock held. An engine started again under the take (a new route) counts from
    /// zero, and the transcriber gives up on audio that goes back in time: from there each buffer
    /// follows the last, with no time of its own.
    private func convert(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime) {
        guard let converter, let feed else { return }
        let began = Double(time.sampleTime) / time.sampleRate
        if let last = clock { clock = began < last ? nil : began }
        do {
            for input in try converter.convert(buffer, at: clock == nil ? nil : time) { feed.yield(input) }
        } catch {
            refuse(error)
        }
    }

    /// How many buffers the converter refused, and the first reason.
    func drops() -> (Int, String?) {
        lock.withLock { (refused, firstRefusal) }
    }

    /// Called with the lock held.
    private func refuse(_ error: any Error) {
        refused += 1
        if firstRefusal == nil { firstRefusal = String(describing: error) }
    }

    /// RMS in decibels, mapped so a quiet room is near 0 and a clear voice near 1.
    private static func loudness(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let decibels = 20 * log10(max(sqrt(sum / Float(count)), 0.000_01))
        return Double(min(max((decibels + 50) / 40, 0), 1))
    }
}

/// The audio a take hears before speech to text is ready for it, oldest first. A first take can wait
/// on the model's download, so past `limit` seconds the oldest goes.
struct EarlyAudio<Buffer> {
    static var limit: Double { 60 }
    private var kept: [(buffer: Buffer, seconds: Double)] = []
    private(set) var seconds = 0.0

    var items: [Buffer] { kept.map(\.buffer) }

    mutating func add(_ buffer: Buffer, seconds length: Double) {
        kept.append((buffer, length))
        seconds += length
        while seconds > Self.limit, kept.count > 1 { seconds -= kept.removeFirst().seconds }
    }
}

/// The tries to get the mic back under a memo the system stopped (a call, Siri, a new route): one
/// every 2 s, 20 minutes in all. Counted across restarts that fail, since each failure starts the
/// wait again: with a count of its own per wait it never ran out, and with the mic off in
/// Settings or a long call it tried every 2 s with no end.
struct MicComeback {
    static let limit = 600
    private(set) var tried = 0

    /// One more try, if any are left.
    mutating func another() -> Bool {
        guard tried < Self.limit else { return false }
        tried += 1
        return true
    }

    /// The mic is back, or you asked for it: the full 20 minutes again.
    mutating func reset() { tried = 0 }
}
