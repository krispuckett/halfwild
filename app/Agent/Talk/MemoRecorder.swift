import ActivityKit
import AVFoundation
import Observation
import os

/// A voice memo, from the lock to the file that's sent: memos can run five minutes and
/// more, and a hold ended the moment the finger lifted. A hold slid up
/// locks here: the listener keeps going through calls and route changes, pauses on your
/// word, and on Send its audio becomes an AAC file kept on the phone, which the thread
/// plays without a download.
@MainActor @Observable
final class MemoRecorder {
    static let shared = MemoRecorder()

    /// The listener recording the memo; nil when there's no memo. A spoken reply that landed
    /// while it recorded plays once it's over, as one waits for the composer's mic.
    private(set) var listener: Listener? {
        didSet { if listener == nil { AudioPlayback.shared.playWaiting() } }
    }
    private(set) var sending = false
    /// A finger is on the mic: the bar's swipe up to Upcoming stands aside for it, so a
    /// slide up from the mic always means a memo.
    var micTouched = false
    /// Where the mic sits on screen: a drag that starts on it is the mic's, whichever gesture
    /// hears it first (the bar's swipe up and the mic's hold raced).
    @ObservationIgnored var micFrame: CGRect = .zero
    /// How far up the finger is during a hold, nil when no hold is on: the composer draws the
    /// lock above the mic from it, outside the bar's glass.
    var lockLift: CGFloat?
    /// The held mic's own frame, global, for the lock above it: the composer has a mic in
    /// each of its rows, and micFrame is whichever laid out last.
    var lockAnchor: CGRect = .zero
    /// The last lift seen, so the lock fades where it was when the hold ends.
    @ObservationIgnored var lockLastLift: CGFloat = 0
    /// A memo asked for (the island's Reply, when it has to open the app); the
    /// composer's mic takes it and starts the memo.
    var requested = false

    /// What the composer's mic does with Record a Voice Memo.
    enum Request: Equatable { case none, starts, waits, already }

    /// Asked for while a take is on, it waits for the take to end; with a memo recording, it's
    /// that one.
    nonisolated static func request(asked: Bool, taking: Bool, recording: Bool) -> Request {
        guard asked else { return .none }
        if recording { return .already }
        return taking ? .waits : .starts
    }
    /// Recording from the Action Button or the Control with the app away: it goes to
    /// the main thread when it ends, whichever thread is on screen.
    private(set) var fromIsland = false
    /// An island memo that answers a reply: it goes to that reply's thread instead.
    @ObservationIgnored private(set) var islandThread: String?
    var isOn: Bool { listener != nil }
    var isPaused: Bool { listener?.isPaused ?? false }

    /// Seconds recorded so far, pauses left out. Read by the card's timer on a schedule:
    /// the writer counts on the audio thread and isn't observed.
    var seconds: Double { listener?.writer?.seconds ?? 0 }

    /// What the memo's card says.
    struct Face: Equatable { var seconds: Double, paused: Bool, words: String }
    var face: Face { ended ?? Face(seconds: seconds, paused: isPaused, words: listener?.transcript ?? "") }
    /// The card as the memo ended, kept while it leaves: its clock went back to 0:00 on the way out.
    private var ended: Face?

    /// Where a finished memo goes: the thread's conversation, set by the memo card.
    @ObservationIgnored var onSend: ((MemoRecording) -> Void)?
    /// The island and Lock Screen while it records.
    @ObservationIgnored private var activity: Activity<AgentMemoAttributes>?
    /// Hands the island a state (`updates`). Nil with no island.
    @ObservationIgnored private var island: (@Sendable (AgentMemoAttributes.ContentState) async -> Void)?
    /// The island's last update on its way, so the next lands after it.
    @ObservationIgnored private var updating: Task<Void, Never>?
    /// What the island shows now: your voice rides on it without moving the clock.
    @ObservationIgnored private var shown: AgentMemoAttributes.ContentState?
    /// Your voice, for the island.
    @ObservationIgnored private let voice = MemoIslandVoice()

    /// The device log (Console: subsystem Brand.appID, category MemoRecorder):
    /// each memo's length against its words, in counts only.
    static let log = Logger(subsystem: Brand.appID, category: "MemoRecorder")

    /// A hold slid up: from here on it's a memo.
    func lock(_ listener: Listener) {
        listener.keepsGoing = true
        listener.onMemoPhase = { [weak self] in self?.listenerMoved() }
        ended = nil
        self.listener = listener
        // The hold is over as a hold: locked from the open bar, the mic goes
        // with the bar's row mid-touch and never cleared these, so the swipe up to Upcoming stayed
        // refused and the lock could linger over the composer.
        micTouched = false
        lockLift = nil
        startActivity()
        // Kept for the thread on screen, should the app die under it. Locked before its
        // mic started (a flick, the island's Reply, VoiceOver's action), it has
        // no recording yet, and it's kept once the recording is made.
        let thread = IntentInbox.model?.currentThreadID ?? AppModel.messagesThreadID
        lockedThread = thread
        if let file = listener.writer?.url {
            underway(file, in: thread)
        } else {
            keepOnceRecording(listener, in: thread)
            Task { await listener.pauseWithNoFile() }
        }
    }

    private func keepOnceRecording(_ listener: Listener, in threadID: String) {
        listener.onRecording = { [weak self, weak listener] file in
            guard let self, let listener, self.listener === listener else { return }
            listener.onRecording = nil
            self.underway(file, in: threadID)
        }
    }

    /// The recording's file name while it's kept for a rescue (MemoRescue).
    @ObservationIgnored private(set) var underwayFile: String?
    /// The thread on screen when the memo locked: where it goes if no memo card is there to send it.
    @ObservationIgnored private var lockedThread: String?

    private func underway(_ file: URL, in threadID: String) {
        underwayFile = file.lastPathComponent
        MemoRescue.started(file, in: threadID)
    }

    private func notUnderway() {
        MemoRescue.ended(underwayFile)
        underwayFile = nil
    }

    func pause() async {
        await listener?.pause()
        updateActivity()
    }

    func resume() {
        listener?.resume()
        updateActivity()
    }

    func togglePause() async {
        if isPaused { resume() } else { await pause() }
    }

    /// Ends the memo and hands it to the thread: the card's Send, and the island's. An island
    /// memo goes to the main thread, unless it was too short or only the room.
    /// It runs as its own task under background time: ended from the Lock Screen, the
    /// island or the Action Button, iOS could cancel the intent or put the app away before the
    /// last words settled and the file was made.
    func send() async {
        let hold = BackgroundHold("Voice memo")
        await Task { await self.finishAndSend() }.value
        hold.end()
    }

    private func finishAndSend() async {
        let island = fromIsland
        let thread = islandThread
        let started = lockedThread
        guard let recording = await finish() else {
            if island { IslandMemo.log.notice("send: nothing recorded") }
            return
        }
        // Your words never, only their count against the seconds: a long memo with few
        // characters is one the transcriber lost.
        let destination = island ? (thread == nil ? "the main thread" : "a reply's thread") : onSend == nil ? "the thread it started in" : "the thread"
        let perSecond = Double(recording.transcript.count) / max(recording.seconds, 1)
        Self.log.notice("send: \(Int(recording.seconds))s memo, \(String(format: "%.1f", recording.voiced), privacy: .public)s voiced, \(recording.transcript.count) chars (\(String(format: "%.1f", perSecond), privacy: .public) a second), to \(destination, privacy: .public)")
        guard island else {
            if let onSend { return onSend(recording) }
            // Sent with no memo card on screen to take it (from the island or the Lock Screen,
            // the composer gone): it went nowhere, its file left behind. It goes as an island memo
            // does, to the thread it started in.
            guard MemoTake.worthSending(seconds: recording.seconds, voiced: recording.voiced) else {
                try? FileManager.default.removeItem(at: recording.file)
                return
            }
            IslandMemo.deliver(recording, to: started)
            return
        }
        guard MemoTake.worthSending(seconds: recording.seconds, voiced: recording.voiced) else {
            IslandMemo.log.notice("send: \(Int(recording.seconds), privacy: .public)s with \(String(format: "%.1f", recording.voiced), privacy: .public)s voiced, not sent")
            try? FileManager.default.removeItem(at: recording.file)
            return
        }
        IslandMemo.deliver(recording, to: thread)
    }

    /// Throws the memo away, audio and words.
    func discard() async {
        guard let listener, !sending else { return }
        ended = face
        self.listener = nil
        fromIsland = false
        islandThread = nil
        lockedThread = nil
        notUnderway()
        endActivity()
        await listener.cancel()
    }

    /// Starts a memo with the app away, for the Action Button and the Control: the
    /// island first, then the mic, since iOS lets an audio recording intent take the mic from
    /// the background only under its Live Activity. A call or Siri ends it and what was said
    /// goes. False if it couldn't start; nothing is left behind then. `thread`: a reply's thread,
    /// which the memo answers instead of going to the main thread. `listener`: a test's own.
    func recordInIsland(thread: String? = nil, with listener: Listener = Listener()) async -> Bool {
        guard self.listener == nil, !sending else { return false }
        // As the composer's mic does: a voice still playing was recorded into the memo, and its end took
        // the session from under it, and a conversation heard and sent the same words.
        TalkLoop.shared.stop()
        AudioPlayback.shared.stop()
        listener.recordsAudio = true
        listener.keepsGoing = true
        listener.startsAway = true
        listener.onSystemStop = { [weak self] in await self?.send() }
        listener.onMemoPhase = { [weak self] in self?.listenerMoved() }
        ended = nil
        // This memo's from before the first wait: a second tap during the sweep found no memo on, and
        // started another over this one, with what had been said.
        self.listener = listener
        // Kept for a rescue from its first word: speech to text can take minutes to be ready.
        keepOnceRecording(listener, in: thread ?? AppModel.messagesThreadID)
        fromIsland = true
        islandThread = thread
        await Self.sweep(keeping: nil)
        // Ended while the old islands went, by a second press: that put everything back. Said to have
        // failed, it opened the app on a memo nobody asked for.
        guard self.listener === listener, !sending else { return true }
        startActivity(away: true)
        IslandMemo.log.notice("island up: \(self.activity != nil, privacy: .public)")
        if activity != nil {
            let listening = await listener.begin()
            // Sent or paused before speech to text was ready, it isn't listening by now, and it's a memo
            // all the same: taken for one that never started, what was said was thrown away.
            if listening || listener.hasOpened { return true }
        }
        IslandMemo.log.error("didn't start: island \(self.activity != nil, privacy: .public), mic \(listener.problem ?? "-", privacy: .public)")
        // Ended already, by you: that puts everything back itself.
        guard self.listener === listener, !sending else { return false }
        self.listener = nil
        fromIsland = false
        islandThread = nil
        notUnderway()
        endActivity()
        await listener.cancel()
        return false
    }

    /// Ends memo islands no memo is recording under: the app was closed or crashed mid-memo,
    /// and its island would count on forever. Run on coming back to the app, before
    /// an island memo starts, and on a press of the control with no memo under its island.
    nonisolated static func sweep(keeping current: String?) async {
        for activity in Activity<AgentMemoAttributes>.activities where activity.id != current {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// The id of the island this memo is recording under, for the sweep.
    var activityID: String? { activity?.id }

    /// The app is being closed under a memo: its island goes with it, as best it can in the
    /// moment there is. A memo island the sweep missed would count on forever.
    func endIslandBeforeExit() {
        guard let activity else { return }
        nonisolated(unsafe) let live = activity
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await live.end(nil, dismissalPolicy: .immediate)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    // MARK: The island

    private var activityState: AgentMemoAttributes.ContentState {
        let seconds = self.seconds
        return .init(runningSince: isPaused ? nil : Date.now.addingTimeInterval(-seconds), seconds: seconds)
    }

    /// `away`: from the Action Button, with the app in the background, where iOS reports Live
    /// Activities as off even though the audio recording intent may start one; the request
    /// itself says.
    private func startActivity(away: Bool = false) {
        guard away || ActivityAuthorizationInfo().areActivitiesEnabled, activity == nil else { return }
        let state = activityState
        do {
            activity = try Activity.request(attributes: AgentMemoAttributes(), content: .init(state: state, staleDate: nil),
                                            pushType: nil)
        } catch {
            IslandMemo.log.error("no island: \(String(describing: error), privacy: .public)")
        }
        island = activity.map(Self.updates)
        shown = state
        listenForVoice()
    }

    /// What hands `activity` a state. ActivityKit's update and end are nonisolated and Activity
    /// isn't Sendable.
    private static func updates(_ activity: Activity<AgentMemoAttributes>) -> @Sendable (AgentMemoAttributes.ContentState) async -> Void {
        nonisolated(unsafe) let live = activity
        return { await live.update(ActivityContent(state: $0, staleDate: nil)) }
    }

    #if DEBUG
    /// The tests' island, in place of ActivityKit's.
    func testing(island: @escaping @Sendable (AgentMemoAttributes.ContentState) async -> Void) {
        self.island = island
        shown = activityState
    }

    func testing(voice bars: [Int]) async { await sendVoice(bars) }
    #endif

    /// The island hears you while it records, and rests while paused.
    private func listenForVoice() {
        guard activity != nil, !isPaused else {
            voice.stop()
            return
        }
        voice.start(level: { [weak self] in self?.listener?.level ?? 0 },
                    send: { [weak self] bars in await self?.sendVoice(bars) })
    }

    /// Only the voice changes: the clock's start stays put, so it never jumps a second.
    private func sendVoice(_ bars: [Int]) async {
        guard var state = shown, state.runningSince != nil else { return }
        state.voice = bars
        guard let sending = show(state) else { return }
        await sending.value
    }

    /// The island's next update, on its way once the one before it has landed: two on their way at
    /// once could land out of order, and a voice update after a pause ran the clock on. Nil with no
    /// island.
    @discardableResult
    private func show(_ state: AgentMemoAttributes.ContentState) -> Task<Void, Never>? {
        guard let island else { return nil }
        shown = state
        let before = updating
        let sending = Task {
            await before?.value
            await island(state)
        }
        updating = sending
        return sending
    }

    /// The memo paused or picked up again by itself (a call, Siri, a new route) or on your
    /// word: the island's clock stops and starts with the mic, so it never counts through a
    /// call while nothing records. Only a change goes to the island.
    private func listenerMoved() {
        guard Self.islandIsBehind(shown, paused: isPaused) else { return }
        updateActivity()
    }

    /// The island's clock disagrees with the mic: running while the memo is paused, or stopped
    /// while it records.
    nonisolated static func islandIsBehind(_ shown: AgentMemoAttributes.ContentState?, paused: Bool) -> Bool {
        guard let shown else { return false }
        return (shown.runningSince == nil) != paused
    }

    private func updateActivity() {
        guard show(activityState) != nil else { return }
        listenForVoice()
    }

    private func endActivity() {
        voice.stop()
        guard let activity else { return }
        self.activity = nil
        island = nil
        shown = nil
        nonisolated(unsafe) let live = activity
        Task { await live.end(nil, dismissalPolicy: .immediate) }
    }

    /// Ends the memo and makes the file to send. Nil if nothing was recorded.
    func finish() async -> MemoRecording? {
        guard let listener, !sending else { return nil }
        ended = face
        sending = true
        defer {
            sending = false
            self.listener = nil
            fromIsland = false
            islandThread = nil
            lockedThread = nil
            notUnderway()
        }
        endActivity()
        let words = await listener.finish()
        guard let writer = listener.takeRecording(), writer.seconds > 0.5 else {
            Self.log.notice("finish: nothing recorded")
            return nil
        }
        let clientID = UUID().uuidString
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var file = folder.appending(path: "\(clientID).m4a")
        do {
            try await Self.encode(writer.url, to: file)
            try? FileManager.default.removeItem(at: writer.url)
        } catch {
            // AAC didn't come out: the PCM file goes as it is (bigger, never lost).
            Self.log.error("AAC didn't come out, the PCM goes: \(String(describing: error), privacy: .public)")
            file = folder.appending(path: "\(clientID).caf")
            try? FileManager.default.moveItem(at: writer.url, to: file)
        }
        return MemoRecording(clientID: clientID, file: file, transcript: words, seconds: writer.seconds, voiced: writer.voiced)
    }

    /// Where memos live on the phone: Application Support/Memos.
    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Memos", directoryHint: .isDirectory)
    }

    /// A memo already on the phone, by the clientId its upload was named from.
    nonisolated static func localFile(clientID: String) -> URL? {
        for ext in ["m4a", "caf"] {
            let url = folder.appending(path: "\(clientID).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static func encode(_ source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try await export.export(to: destination, as: .m4a)
    }
}

/// A finished memo, ready to send.
struct MemoRecording: Sendable, Equatable {
    let clientID: String
    let file: URL
    let transcript: String
    let seconds: Double
    /// Seconds of it that were your voice over the room.
    var voiced: Double = 0
}

/// Whether a take is worth sending, so a tap on and off doesn't send blank audio: long
/// enough to be more than a brush of the button, and your voice above the room, about
/// -36 dB, for more than a moment.
enum MemoTake {
    static let voiceDecibels: Double = -36
    /// A brush of the button, not a take.
    static let shortest: Double = 0.6
    /// How much voice makes a take worth sending.
    static let heard: Double = 0.15

    static func isVoice(decibels: Double) -> Bool { decibels >= voiceDecibels }

    static func worthSending(seconds: Double, voiced: Double) -> Bool {
        seconds >= shortest && voiced >= heard
    }
}
