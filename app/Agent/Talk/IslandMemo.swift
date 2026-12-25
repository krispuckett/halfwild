import ActivityKit
import AVFoundation
import Foundation
import os
import Speech
import UIKit
import WidgetKit

/// What a press of the Action Button's Voice Memo does.
enum MemoToggle: Equatable {
    case start, stop, wait, openApp

    /// `recording`: a memo is on, from the island or the composer. `sending`: one is being
    /// finished. `islandLeftOver`: a memo island is up with no memo under it (the app was
    /// closed mid-memo), so the press is the stop you meant. `canRecordAway`: the mic (and
    /// speech) are allowed already, since iOS can only ask with the app open.
    static func next(recording: Bool, sending: Bool, islandLeftOver: Bool, canRecordAway: Bool) -> MemoToggle {
        if sending { return .wait }
        if recording || islandLeftOver { return .stop }
        return canRecordAway ? .start : .openApp
    }
}

/// The Action Button's and the Control's voice memo, without opening the app first: a press
/// starts a memo in the Dynamic Island with the app away, the next press or the island's Send
/// ends it, and it goes to the main thread.
@MainActor
enum IslandMemo {
    enum Outcome: Equatable { case started, stopped, busy, needsApp, failed }

    static func toggle() async -> Outcome {
        let recorder = MemoRecorder.shared
        let leftOver = !recorder.isOn && !Activity<AgentMemoAttributes>.activities.isEmpty
        let press = MemoToggle.next(recording: recorder.isOn, sending: recorder.sending, islandLeftOver: leftOver,
                                    canRecordAway: canRecordAway)
        let outcome: Outcome
        switch press {
        case .wait:
            outcome = .busy
        case .openApp:
            outcome = .needsApp
        case .stop:
            if recorder.isOn { await recorder.send() } else { await MemoRecorder.sweep(keeping: nil) }
            outcome = .stopped
        case .start:
            // A server without voice memos: none starts.
            guard Features.current.has(.memos) else { outcome = .failed; break }
            outcome = await recorder.recordInIsland() ? .started : .failed
        }
        let state = UIApplication.shared.applicationState == .background ? "away" : "open"
        log.notice("press: \(String(describing: press), privacy: .public) -> \(String(describing: outcome), privacy: .public), app \(state, privacy: .public)")
        return outcome
    }

    /// Each press and each send, in the device log (Console: the subsystem is Brand.appID).
    static let log = Logger(subsystem: Brand.appID, category: "IslandMemo")

    /// The mic is allowed. Speech is asked for as the app asks for it, which can't be done from
    /// the background the first time. Live Activities aren't asked here: away from the app iOS
    /// reports them off, so the island's own request answers that (a refusal opens the app).
    static var canRecordAway: Bool {
        #if DEBUG
        if Listener.practice { return true }
        #endif
        return AVAudioApplication.shared.recordPermission == .granted
            && SFSpeechRecognizer.authorizationStatus() != .notDetermined
    }

    // MARK: A reply's Reply

    /// Reply on a reply's island: a memo in the island, as the Action Button records one,
    /// sent into that reply's thread. The reply's island goes once the memo's is up. A memo that's
    /// already recording or sending is left alone.
    static func reply(in threadID: String, island activityID: String) async -> Outcome {
        log.notice("reply tapped")
        let recorder = MemoRecorder.shared
        let outcome: Outcome
        if recorder.isOn || recorder.sending {
            outcome = .busy
        } else if !Features.current.has(.memos) {
            outcome = .failed
        } else if !canRecordAway {
            outcome = .needsApp
        } else if await recorder.recordInIsland(thread: threadID) {
            await closeReplyIsland(activityID)
            outcome = .started
        } else {
            outcome = .failed
        }
        let state = UIApplication.shared.applicationState == .background ? "away" : "open"
        log.notice("reply in \(threadID, privacy: .public) -> \(String(describing: outcome), privacy: .public), app \(state, privacy: .public)")
        return outcome
    }

    /// The reply's island, ended under the memo's: one island at a time, and the server is told, as
    /// the sweep tells it, so the answer to an island it thinks is up isn't kept quiet.
    private static func closeReplyIsland(_ activityID: String) async {
        for activity in Activity<AgentTurnAttributes>.activities where activity.id == activityID {
            let clientID = activity.attributes.clientID ?? IslandTurns.clientID(for: activity.id)
            await activity.end(nil, dismissalPolicy: .immediate)
            log.notice("reply island ended")
            guard let clientID else { continue }
            do {
                try await BrainSource.makeClient().endActivity(clientId: clientID)
            } catch {
                log.error("the server didn't hear the island end: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: To the server

    /// A finished island memo to its thread (the main thread unless it answers a reply): kept on
    /// the phone until the server has it, its audio up first, then the send, marked as from away so
    /// the server pushes the answer.
    static func deliver(_ recording: MemoRecording, to threadID: String? = nil) {
        let memo = PendingIslandMemo(clientID: recording.clientID, transcript: recording.transcript,
                                     seconds: recording.seconds, recorded: .now, threadID: threadID)
        IslandMemoQueue.add(memo)
        log.notice("memo \(recording.clientID, privacy: .public) kept for \(threadID ?? AppModel.messagesThreadID, privacy: .public), \(Int(recording.seconds), privacy: .public)s")
        let client = BrainSource.makeClient()
        // One made in practice data goes to practice data, and nowhere else.
        if client is FixtureBrainClient { go([memo], to: client, defaults: .standard) } else { flush(client: client) }
    }

    /// A memo from the composer, kept on the phone until the server has it, as an island memo is:
    /// kept only in its thread's memory, one that didn't reach the server was gone with the app.
    /// Its thread sends it this launch; one still here at the next launch goes with the island's.
    static func keep(_ recording: MemoRecording, in threadID: String, defaults: UserDefaults = .standard) {
        IslandMemoQueue.add(PendingIslandMemo(clientID: recording.clientID, transcript: recording.transcript,
                                              seconds: recording.seconds, recorded: .now, threadID: threadID), in: defaults)
        inThreads.insert(recording.clientID)
    }

    /// The thread that was sending these is gone, with a new pairing.
    static func letGo(of memos: some Sequence<String>) { inThreads.subtract(memos) }

    /// The memos waiting for the server that nothing in this launch is sending already, oldest first.
    static func unsent(in defaults: UserDefaults = .standard) -> [PendingIslandMemo] {
        IslandMemoQueue.all(in: defaults).filter { !inFlight.contains($0.clientID) && !inThreads.contains($0.clientID) }
    }

    /// Memos the server hasn't taken yet, sent now: after each memo, each time the app opens, and when
    /// the server is back within reach.
    /// Never to practice data, which takes anything: a memo that waits is for the person's own agent.
    static func flush(client: any BrainClient, defaults: UserDefaults = .standard) {
        guard !(client is FixtureBrainClient) else { return }
        go(unsent(in: defaults), to: client, defaults: defaults)
    }

    private static func go(_ waiting: [PendingIslandMemo], to client: any BrainClient, defaults: UserDefaults) {
        guard !waiting.isEmpty else { return }
        for memo in waiting { inFlight.insert(memo.clientID) }
        // The mic is off now, so nothing else keeps the app awake while it uploads.
        let hold = BackgroundHold("Island memo")
        Task {
            for memo in waiting { await send(memo, client: client, defaults: defaults) }
            hold.end()
        }
    }

    private static var inFlight: Set<String> = []
    /// Composer memos this launch's threads are sending themselves.
    private static var inThreads: Set<String> = []

    private static func send(_ memo: PendingIslandMemo, client: any BrainClient, defaults: UserDefaults) async {
        defer { inFlight.remove(memo.clientID) }
        let thread = memo.threadID ?? AppModel.messagesThreadID
        guard let file = MemoRecorder.localFile(clientID: memo.clientID) else {
            // Its audio is gone from the phone: nothing left to send.
            log.error("memo \(memo.clientID, privacy: .public) has no audio left, dropped")
            IslandMemoQueue.remove(memo.clientID, in: defaults)
            return
        }
        var delivered = false
        do {
            var ref = memo.ref
            if ref == nil {
                // Retried twice, as the thread retries a memo's upload.
                var tries = 0
                while ref == nil {
                    do {
                        ref = try await client.uploadAudio(clientID: memo.clientID, file: file)
                    } catch BrainError.notFound {
                        Features.report(.memos)
                        throw BrainError.notFound
                    } catch {
                        tries += 1
                        if tries >= 3 || Task.isCancelled { throw error }
                        try await Task.sleep(for: .seconds(Double(tries * 2)))
                    }
                }
                IslandMemoQueue.update(memo.clientID, in: defaults) { $0.ref = ref }
                log.notice("memo \(memo.clientID, privacy: .public) audio is up")
            }
            let request = SendRequest(text: "", clientId: memo.clientID,
                                      memo: .init(ref: ref, transcript: memo.transcript, seconds: memo.seconds),
                                      fromNotification: true, timeZone: memo.timeZone ?? TimeZone.current.identifier)
            for try await event in client.send(request, threadID: thread) {
                switch event {
                case .accepted:
                    if !delivered {
                        delivered = true
                        IslandMemoQueue.remove(memo.clientID, in: defaults)
                        log.notice("memo \(memo.clientID, privacy: .public) is with the server, \(thread, privacy: .public)")
                    }
                case .error(let message, _) where !delivered:
                    throw IslandMemoError(message: message)
                default:
                    break
                }
            }
            // The stream ended with no answer at all: still kept for the next try, and logged, where
            // it had waited without a line.
            if !delivered { log.error("memo \(memo.clientID, privacy: .public) not sent yet: the server never said it had it") }
        } catch {
            // Kept for the next try; the server takes a clientId once however often it comes.
            if !delivered { log.error("not sent yet: \(String(describing: error), privacy: .public)") }
        }
    }

    private struct IslandMemoError: Error {
        let message: String
    }
}

/// An island memo the server doesn't have yet. Its audio is MemoRecorder's file by clientId.
struct PendingIslandMemo: Codable, Equatable, Sendable {
    let clientID: String
    let transcript: String
    let seconds: Double
    let recorded: Date
    /// The server's upload ref once the audio is up; the send goes next.
    var ref: String?
    /// The reply's thread it answers; nil for the main thread, and for any memo kept
    /// before this field existed.
    var threadID: String? = nil
    /// The zone it was said in, which goes with it from wherever it's sent; nil in one kept before this field.
    var timeZone: String? = TimeZone.current.identifier
}

/// The island memos waiting for the server, oldest first, kept across launches.
enum IslandMemoQueue {
    private static let key = "islandMemos"

    static func all(in defaults: UserDefaults = .standard) -> [PendingIslandMemo] {
        guard let data = defaults.data(forKey: key),
              let memos = try? JSONDecoder().decode([PendingIslandMemo].self, from: data) else { return [] }
        return memos.sorted { $0.recorded < $1.recorded }
    }

    static func add(_ memo: PendingIslandMemo, in defaults: UserDefaults = .standard) {
        save(all(in: defaults).filter { $0.clientID != memo.clientID } + [memo], in: defaults)
    }

    static func update(_ clientID: String, in defaults: UserDefaults = .standard, _ change: (inout PendingIslandMemo) -> Void) {
        var memos = all(in: defaults)
        guard let index = memos.firstIndex(where: { $0.clientID == clientID }) else { return }
        change(&memos[index])
        save(memos, in: defaults)
    }

    static func remove(_ clientID: String, in defaults: UserDefaults = .standard) {
        save(all(in: defaults).filter { $0.clientID != clientID }, in: defaults)
    }

    /// Unpaired: what waits for this server goes with it, recordings and all. A memo still recording isn't here yet.
    static func forget(in defaults: UserDefaults = .standard) {
        for memo in all(in: defaults) {
            if let file = MemoRecorder.localFile(clientID: memo.clientID) { try? FileManager.default.removeItem(at: file) }
        }
        defaults.removeObject(forKey: key)
    }

    private static func save(_ memos: [PendingIslandMemo], in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(memos), forKey: key)
    }
}

/// A memo while it records, by its recording's file name and the thread it started in.
struct MemoUnderway: Codable, Equatable, Sendable {
    let file: String
    let threadID: String
    let started: Date
    /// The zone it's being said in; nil in one from before this field.
    var timeZone: String? = TimeZone.current.identifier
}

/// A memo the app died under, sent at the next launch to the thread it started in. Its audio
/// is the recording file, readable up to the last buffer written (MemoAudioWriter); its words
/// were only in memory, so the server reads them from the audio.
@MainActor
enum MemoRescue {
    private static let key = "memosUnderway"
    static let log = Logger(subsystem: Brand.appID, category: "MemoRescue")

    static func started(_ file: URL, in threadID: String, timeZone: String = TimeZone.current.identifier, defaults: UserDefaults = .standard) {
        let memo = MemoUnderway(file: file.lastPathComponent, threadID: threadID, started: .now, timeZone: timeZone)
        save(underway(in: defaults).filter { $0.file != memo.file } + [memo], in: defaults)
    }

    /// Sent or thrown away: nothing to rescue.
    static func ended(_ file: String?, defaults: UserDefaults = .standard) {
        guard let file else { return }
        save(underway(in: defaults).filter { $0.file != file }, in: defaults)
    }

    static func underway(in defaults: UserDefaults = .standard) -> [MemoUnderway] {
        guard let data = defaults.data(forKey: key),
              let memos = try? JSONDecoder().decode([MemoUnderway].self, from: data) else { return [] }
        return memos
    }

    /// Every memo underway but the one recording now, made into a file in Memos and waiting for
    /// the server in its thread, by when it started. One too short or only the room is thrown away,
    /// as an island memo is.
    @discardableResult
    static func rescue(keeping current: String?, folder: URL = MemoRecorder.folder,
                       defaults: UserDefaults = .standard) async -> [PendingIslandMemo] {
        let dead = underway(in: defaults).filter { $0.file != current }
        guard !dead.isEmpty else { return [] }
        // Off the list before the first wait, so a second launch's run can't send one twice.
        save(underway(in: defaults).filter { $0.file == current }, in: defaults)
        var rescued: [PendingIslandMemo] = []
        for memo in dead {
            let source = folder.appending(path: "recording/\(memo.file)")
            guard let (seconds, voiced) = await measured(source), MemoTake.worthSending(seconds: seconds, voiced: voiced) else {
                log.notice("rescue: \(memo.file, privacy: .public) has nothing worth sending")
                try? FileManager.default.removeItem(at: source)
                continue
            }
            let clientID = UUID().uuidString
            var file = folder.appending(path: "\(clientID).m4a")
            do {
                try await MemoRecorder.encode(source, to: file)
                try? FileManager.default.removeItem(at: source)
            } catch {
                file = folder.appending(path: "\(clientID).caf")
                try? FileManager.default.moveItem(at: source, to: file)
            }
            let pending = PendingIslandMemo(clientID: clientID, transcript: "", seconds: seconds, recorded: memo.started,
                                            threadID: memo.threadID, timeZone: memo.timeZone ?? TimeZone.current.identifier)
            IslandMemoQueue.add(pending, in: defaults)
            rescued.append(pending)
            log.notice("rescue: \(Int(seconds), privacy: .public)s memo, \(String(format: "%.1f", voiced), privacy: .public)s voiced, kept for \(memo.threadID, privacy: .public)")
        }
        return rescued
    }

    /// `measure` on a thread of its own: it reads the whole recording, and the app is coming to the
    /// front, where a long memo held the screen still.
    nonisolated private static func measured(_ url: URL) async -> (seconds: Double, voiced: Double)? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: measure(url)) }
        }
    }

    /// A recording's seconds, and how many were your voice, counted as MemoAudioWriter counts them.
    nonisolated static func measure(_ url: URL) -> (seconds: Double, voiced: Double)? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2_400) else { return nil }
        var voiced: AVAudioFramePosition = 0
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer, frameCount: 2_400)) != nil, buffer.frameLength > 0 else { break }
            if MemoTake.isVoice(decibels: MemoAudioWriter.decibels(of: buffer)) { voiced += AVAudioFramePosition(buffer.frameLength) }
        }
        let rate = file.processingFormat.sampleRate
        return (Double(file.length) / rate, Double(voiced) / rate)
    }

    private static func save(_ memos: [MemoUnderway], in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(memos), forKey: key)
    }
}

/// Background time while a memo uploads, or settles and becomes a file, given back
/// when it's done or when iOS asks.
@MainActor
final class BackgroundHold {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
