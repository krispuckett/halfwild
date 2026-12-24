import AVFoundation
import Foundation
import Observation
import SwiftUI
import UIKit

/// Talk as a conversation. With Settings > Hands-free talk on, a tap on the mic
/// listens; when you stop speaking,
/// what you said goes as a spoken turn (hold-to-talk's path, so the server voices the reply);
/// the reply plays; and it listens again. A tap on the mic, a listen that hears nothing,
/// or a call or Siri taking the audio ends it. It runs here, not in the views, so it
/// keeps going with the phone locked. The composer wears each take as a dictation
/// (TalkButton) and draws nothing new.
@MainActor
@Observable
final class TalkLoop {
    static let shared = TalkLoop()

    enum Phase: Equatable {
        case off
        /// A take is running.
        case listening
        /// What you said went; waiting for the reply and its voice.
        case waiting
        /// The reply is playing.
        case speaking
    }

    private(set) var phase = Phase.off
    var isOn: Bool { phase != .off }
    /// What the field holds outside a take: words you typed go with the first thing you
    /// say, and what a stopped take heard stays here, unsent.
    private(set) var base = ""

    /// The app, for sending into the thread on screen. Set at launch.
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var listener: Listener?
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var watchers: [any NSObjectProtocol] = []
    /// The reply's voice, claimed from SpokenAudio as it lands.
    @ObservationIgnored private var voiced: String?
    /// Send tapped mid-take: it ends now instead of at the pause.
    @ObservationIgnored private var sendsNow = false

    /// False when it can't (one is running, or the app isn't attached yet).
    @discardableResult
    func start(listener: Listener, draft: String) -> Bool {
        guard !isOn, model != nil else { return false }
        self.listener = listener
        base = draft
        phase = .listening
        listener.holdsMic = true
        AudioPlayback.shared.conversing = true
        watchers = Self.watchForInterruptions(of: self)
        run = Task { await converse() }
        return true
    }

    /// Ends the conversation. A take in progress stops with its words left in the field,
    /// unsent, like a dictation stopped; a reply being spoken stops too.
    func stop() {
        guard isOn else { return }
        if phase == .speaking { AudioPlayback.shared.stop() }
        run?.cancel()
        run = nil
        phase = .off
        // At once when no take is running: a hold may be starting on this same mic.
        guard let listener, listener.phase != .idle else { return release() }
        Task {
            if listener.phase == .preparing || listener.phase == .listening {
                let words = await listener.finish()
                // A call got there first and left its words in the take; they show from there.
                if listener.transcript.isEmpty { base = Self.joined(base, words) }
            }
            // Unless a new conversation already holds the mic.
            if !isOn { release() }
        }
    }

    /// Send tapped mid-take: what you said goes now.
    func sendNow() { sendsNow = true }

    /// A reply's voice landing. The conversation plays it itself, so it plays with the
    /// phone locked too; false when no conversation is waiting for one.
    func claim(_ messageID: String) -> Bool {
        guard phase == .waiting else { return false }
        voiced = messageID
        return true
    }

    // MARK: The loop

    private func converse() async {
        while !Task.isCancelled {
            phase = .listening
            guard let words = await take() else { break }
            guard !Task.isCancelled else {
                // Stopped while that take was ending: its words stay in the field.
                base = Self.joined(base, words)
                break
            }
            let text = Self.joined(base, words)
            base = ""
            voiced = nil
            phase = .waiting
            guard let conversation = send(text), let reply = await reply(in: conversation), !Task.isCancelled else { break }
            phase = .speaking
            guard await play(reply), !Task.isCancelled else { break }
        }
        // Cancelled: stop() is tidying up.
        guard !Task.isCancelled else { return }
        run = nil
        phase = .off
        release()
    }

    /// One take: listens until you have said something and paused, then returns it. Nil
    /// when nothing was said, or the mic stopped under the take (its words stay in the
    /// field, as they do for a dictation).
    private func take() async -> String? {
        guard let listener else { return nil }
        sendsNow = false
        // The agent's voice stops when you talk, as it does for a hold or a dictation.
        AudioPlayback.shared.stop()
        guard await listener.begin(), !Task.isCancelled else { return nil }
        var turn = TurnTaking(at: .now)
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, listener.phase == .listening else { return nil }
            let heard: TurnTaking.Verdict = sendsNow && !listener.transcript.isEmpty
                ? .send : turn.hear(listener.transcript, level: listener.level, at: .now)
            switch heard {
            case .listen:
                continue
            case .send:
                let words = await listener.finish()
                return words.isEmpty ? nil : words
            case .end:
                await listener.cancel()
                return nil
            }
        }
        return nil
    }

    /// As a hold-to-talk send: into the thread on screen, or its queue, spoken.
    private func send(_ text: String) -> Conversation? {
        guard let model else { return nil }
        let conversation = model.currentConversation
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : Theme.spring) { model.send(text, spoken: true) }
        return conversation
    }

    /// Waits for the reply's voice. None is coming once the turn is over with no voice on
    /// its way (it failed, you stopped it, the server couldn't voice it), or while the server
    /// can't be reached and the words wait in the outbox.
    private func reply(in conversation: Conversation) async -> String? {
        while !Task.isCancelled {
            if let voiced { return voiced }
            guard let model, model.reach.sends else { return nil }
            let queued = model.queuedAsks[conversation.threadID]?.contains(where: \.spoken) ?? false
            if !conversation.isResponding, !queued, SpokenAudio.shared.voicing == 0 { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    /// Plays the reply; true once it has played to the end. Straight to play, not
    /// autoplay's wait for the mic: no take is running now, and the flag autoplay reads
    /// follows the composer, which may not update while the phone is locked.
    private func play(_ messageID: String) async -> Bool {
        guard let model, let clip = try? await AudioClips.load(.spoken(messageID), client: model.client),
              !Task.isCancelled else { return false }
        let playback = AudioPlayback.shared
        playback.play(clip)
        // The audio is taken (a call): nothing played.
        guard playback.current == clip.id else { return false }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            // Paused, it waits; played to the end, it listens again; another clip playing
            // means you took over.
            if playback.current == nil { return true }
            if playback.current != clip.id { return false }
        }
        return false
    }

    private func release() {
        for watcher in watchers { NotificationCenter.default.removeObserver(watcher) }
        watchers = []
        AudioPlayback.shared.conversing = false
        listener?.letGo(keepingSession: AudioPlayback.shared.isPlaying)
    }

    /// Mid-take the Listener ends the take itself (its words stay in the field) and the
    /// conversation ends with it; between takes it ends here.
    private func interrupted() {
        guard isOn, listener?.isActive != true else { return }
        stop()
    }

    /// A call, Siri or an alarm taking the audio: the session becomes inactive. Off the main
    /// actor on purpose, like Listener's watchers: it arrives on whatever queue posted it, so it
    /// hops over.
    nonisolated private static func watchForInterruptions(of loop: TalkLoop) -> [any NSObjectProtocol] {
        let inactive = NotificationCenter.default.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                                              object: nil, queue: nil) { [weak loop] _ in
            Task { @MainActor in loop?.interrupted() }
        }
        return [inactive]
    }

    static func joined(_ base: String, _ words: String) -> String {
        guard !words.isEmpty else { return base }
        guard !base.isEmpty else { return words }
        return base.last?.isWhitespace == true ? base + words : base + " " + words
    }
}

/// When a take is over, from what the mic hears. SpeechTranscriber gives no
/// end-of-speech signal of its own, so this goes by the words and the voice: once you have
/// said something, about 1.5 s with no new words and no voice ends the take, and a room
/// too loud to tell ends it after 4 s with no new words. Nothing said for about 8 s ends
/// the conversation.
struct TurnTaking {
    enum Verdict: Equatable {
        case listen
        /// You said something and stopped: send it.
        case send
        /// Nothing said: the conversation is over.
        case end
    }

    static let pause: TimeInterval = 1.5
    static let longestPause: TimeInterval = 4
    static let patience: TimeInterval = 8
    /// A voice's loudness on Listener's 0 to 1 (about -36 dB).
    static let voice = 0.35

    private let started: Date
    private var letters = ""
    private var lastWords: Date
    private var lastVoice = Date.distantPast

    init(at start: Date) {
        started = start
        lastWords = start
    }

    mutating func hear(_ transcript: String, level: Double, at now: Date) -> Verdict {
        // Letters only: a final result that just adds punctuation or capitals isn't new words.
        let heard = String(transcript.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
        if heard != letters {
            letters = heard
            lastWords = now
        }
        if level >= Self.voice { lastVoice = now }
        if letters.isEmpty {
            // A voice the words haven't caught up with gets a little longer.
            let waited = now.timeIntervalSince(started)
            let quiet = now.timeIntervalSince(lastVoice) >= Self.pause
            return waited >= Self.patience && (quiet || waited >= 2 * Self.patience) ? .end : .listen
        }
        let still = now.timeIntervalSince(max(lastWords, lastVoice))
        return still >= Self.pause || now.timeIntervalSince(lastWords) >= Self.longestPause ? .send : .listen
    }
}
