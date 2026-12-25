import Foundation
import Observation
import os
import SwiftUI
import UIKit

/// A reply's state: live while it streams, and made again from a stored message once it's done
/// (`init(stored:)`).
struct Turn: Equatable {
    enum Phase: Equatable {
        case sending
        case queued(behind: String)
        case working
        case writing
        case done(durationMs: Int)
        case failed(message: String, retryable: Bool)
        case stopped
    }

    struct Step: Equatable, Identifiable {
        let id = UUID()
        let text: String
        let tool: String?
        let at: Date
    }

    var phase: Phase = .sending
    var steps: [Step] = []
    var startedAt = Date.now
    var isActive: Bool {
        switch phase {
        case .sending, .queued, .working, .writing: true
        default: false
        }
    }

    var currentStatus: String? { steps.last?.text }

    init() {}

    /// A finished turn rebuilt from what the server stored, so the trail survives a refresh.
    init?(stored message: Message) {
        guard message.role == .agent, let durationMs = message.durationMs else { return nil }
        phase = .done(durationMs: durationMs)
        startedAt = message.at.addingTimeInterval(-Double(durationMs) / 1000)
        steps = (message.steps ?? []).map { Step(text: $0.text, tool: $0.tool, at: $0.at) }
    }
}

/// One row in a thread: a stored or local message, plus live turn state when it streamed here.
struct ChatEntry: Identifiable, Equatable {
    let id: String
    var message: Message
    var turn: Turn?
    /// For your messages: the request, kept so a failed turn can resend it.
    var request: SendRequest?

    static func == (lhs: ChatEntry, rhs: ChatEntry) -> Bool {
        lhs.id == rhs.id && lhs.message == rhs.message && lhs.turn == rhs.turn
    }
}

@MainActor
@Observable
final class Conversation {
    let threadID: String
    private(set) var entries: [ChatEntry] = [] {
        didSet { settleTurn() }
    }
    /// The reply in flight, and whether the agent is still on it. Stored, and set only when they
    /// change: computed from `entries`, every streamed word redrew the header, the
    /// composer, the island and the threads panel along with the reply.
    private(set) var activeTurn: Turn?
    private(set) var isResponding = false
    /// The reply that finished last, by its row's id, for VoiceOver to read out: a queued
    /// message goes next within the same update, so the turn was never seen done.
    private(set) var doneReplyID: String?
    /// That reply is being voiced, since you asked out loud: VoiceOver leaves it to the
    /// voice, which played the same words over the announcement a second or two in.
    private(set) var doneReplyIsVoiced = false
    /// The reply that failed last, for VoiceOver to say why.
    private(set) var failure: Failure?
    struct Failure: Equatable {
        let reason: String
        /// Counted, so the same reason again is said again.
        let count: Int
    }
    /// No rows at all, for the empty thread; stored for the same reason.
    private(set) var isEmpty = true
    private(set) var isLoading = false
    private(set) var hasOlder = false
    private(set) var loadError: String?
    /// The last older-page load failed. The spinner gives way to a Try again row,
    /// so a failure can't restart the load in a loop.
    private(set) var olderFailed = false
    /// Bumped when you send, so the list returns to the bottom.
    private(set) var sendCount = 0
    /// The first page has landed, so an empty thread really is empty.
    private(set) var loaded = false
    /// The message you chose Reply on: shown over the field until you send or let it
    /// go, and sent with your next words. Each thread keeps its own.
    private(set) var replyingTo: MessageQuote?
    private let client: any BrainClient
    private var olderCursor: String?
    /// Bumped by every reload so a slower, older page load can't land on top of it.
    private var generation = 0
    /// Bumped when a move, its Undo or a follow-up changes the thread here: a refresh
    /// asked before it brings the thread as it was, and merged after it the moved messages
    /// came back beside their "Moved to" row.
    @ObservationIgnored private var edits = 0
    /// Tapbacks on their way, by message: each one's latest tap, and the reaction the server has.
    @ObservationIgnored private var reactions = TapTokens<String>()
    @ObservationIgnored private var reacting: [String: String?] = [:]
    private var streamTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var activeReplyID: String? {
        didSet { settleTurn() }
    }
    private var reloadAfterTurn = false
    /// An earlier message's reply may have come in meanwhile: the newest page is merged in once this one is
    /// done. Older pages stay, where a reload lets them go.
    private var looksAfterTurn = false
    /// The island's Live Activity for the turn in flight, shown while the agent thinks. iOS hides an app's
    /// own Live Activity while the app is open, so it shows only once you leave mid-reply; the
    /// app draws its own (ThinkingIsland).
    private var liveTurn: TurnLiveActivity?
    /// Background time for the reply in flight: leaving the app mid-reply suspended it
    /// within seconds, the island froze, and it went stale ("!") while the server
    /// finished anyway. About 30 seconds covers most replies.
    private var backgroundTime: ReplyTime?
    var onTurnFinished: (() -> Void)?
    /// The server has your message, before the reply begins.
    var onAccepted: (() -> Void)?
    /// The reply that just finished carried a to-do card (the agent added, completed or moved one),
    /// so the to-do list has changed on the server. Read by onTurnFinished.
    private(set) var finishedWithTodoCard = false
    /// The turn that just finished ended in a reply, not a failure or Stop. Read by onTurnFinished.
    private(set) var finishedWithReply = false
    /// Told what each request to the server showed: an answer (nil) or a failure.
    var onReach: ((Error?) -> Void)?
    /// What to type on the Mac to start the server.
    var macCommand: () -> String = { "./halfwild" }
    /// A send that never reached the server because the server couldn't be reached, with whether
    /// it was said aloud. The app keeps it in the outbox and sends it again.
    var onUnsent: ((SendRequest, Bool) -> Void)?
    /// Told of follow-up answers on a page from the server, so every open thread can let go
    /// of the row of a follow-up that has run.
    var onFollowUpAnswers: (([Message]) -> Void)?
    /// Whether they're looking at this thread, for what it loads by itself: that counts as read only then.
    var isOnScreen: () -> Bool = { true }
    /// Words came in that nobody has seen: the thread wasn't on screen, or the threads were over it.
    var onLeftUnread: (() -> Void)?
    /// The phone's copy of this thread's newest page.
    private let offline: OfflineStore?
    /// Where a memo waiting for the server is kept: the standard defaults unless one is passed in.
    private let defaults: UserDefaults

    init(threadID: String, client: any BrainClient, offline: OfflineStore? = nil, defaults: UserDefaults = .standard) {
        self.threadID = threadID
        self.client = client
        self.offline = offline
        self.defaults = defaults
        // Shown at once, before the server answers or with no signal at all; the first page
        // from the server replaces it. No older pages until then.
        if let page = offline?.page(threadID) {
            entries = page.messages.map { ChatEntry(id: $0.id, message: $0, turn: Turn(stored: $0)) }
        }
        restoreFailed()
        keptStopped = offline?.stopped(threadID) ?? []
        restoreStopped()
        // An initializer's assignments skip didSet.
        isEmpty = entries.isEmpty
    }

    /// Brings the stored turn state up to date with `entries`, touching each only when its
    /// value moved, so a word added to the reply changes none of them.
    private func settleTurn() {
        // The reply in flight is at or near the end.
        let turn = activeReplyID.flatMap { id in entries.last { $0.id == id }?.turn }
        if turn != activeTurn { activeTurn = turn }
        let responding = turn?.isActive ?? false
        if responding != isResponding { isResponding = responding }
        if entries.isEmpty != isEmpty { isEmpty = entries.isEmpty }
    }

    // MARK: Loading

    /// The first load, shared by everyone who asks and its own task, so none of them takes it along when
    /// they're let go: opened from a search, the screen and the jump each loaded, only the later one's
    /// page was kept, and that one let go left the thread empty.
    @ObservationIgnored private var firstLoad: Task<Void, Never>?

    /// Just made, so there's nothing to fetch: the screen stayed blank until the server had said so.
    func startsEmpty() { loaded = true }

    /// `readable`: as in reload.
    func loadIfNeeded(readable: @escaping () -> Bool = { true }) async {
        guard !loaded else { return }
        let load = firstLoad ?? Task {
            await reload(readable: readable)
            firstLoad = nil
        }
        firstLoad = load
        await load.value
    }

    /// Refetches the newest page. While a reply is streaming it waits for the turn
    /// to finish, so the placeholder the stream writes into isn't thrown away.
    /// `readable`: whether what lands counts as read, asked once it's in.
    func reload(readable: () -> Bool = { true }) async {
        guard !isResponding else { reloadAfterTurn = true; return }
        generation += 1
        let current = generation
        let edited = edits
        isLoading = true
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await client.messages(threadID: threadID, before: nil, limit: 50)
            guard current == generation else { return }
            guard !isResponding else { reloadAfterTurn = true; return }
            // Moved or put back while it was on its way: the page is from before, so ask again.
            guard edited == edits else { return await reload(readable: readable) }
            // Keep turns that streamed this session; their trail isn't stored on the server.
            let turns = Dictionary(entries.compactMap { e in e.turn.map { (e.message.id, $0) } }, uniquingKeysWith: { a, _ in a })
            let shown = Dictionary(entries.map { ($0.message.id, $0.message) }, uniquingKeysWith: { a, _ in a })
            var fresh = page.messages.map {
                ChatEntry(id: $0.id, message: Self.keepingLocalPhotos($0, over: shown[$0.id]),
                          turn: turns[$0.id] ?? Turn(stored: $0))
            }
            // A message that never reached the server isn't on the page. Keep it, with its
            // photos, failure and Try again, instead of losing it to a refresh. The newest first: a
            // failure can be later than the next message, which then went in above it.
            for unsent in unsentMessages(notIn: page.messages).reversed() {
                let at = fresh.firstIndex { $0.message.at > unsent[0].message.at } ?? fresh.endIndex
                fresh.insert(contentsOf: unsent, at: at)
            }
            // One the server has but never answered keeps what went wrong and its Try again, or what it
            // had said when you stopped it, right under it: the next message answered brought the page in,
            // and they were gone.
            for (sent, reply) in unansweredFailures(on: page.messages) {
                guard let at = fresh.firstIndex(where: { $0.message.id == sent.message.id }) else { continue }
                fresh[at] = ChatEntry(id: sent.id, message: fresh[at].message, turn: fresh[at].turn, request: sent.request)
                fresh.insert(reply, at: at + 1)
            }
            entries = fresh
            olderCursor = page.before
            hasOlder = page.before != nil
            olderFailed = false
            loaded = true
            loadError = nil
            onReach?(nil)
            remember()
            answered(page.messages)
        } catch {
            // Let go as they switched threads: nothing failed.
            guard !Self.isCancel(error) else { return }
            onReach?(error)
            if current == generation { loadError = Reach.why(error, command: macCommand()) }
            return
        }
        if readable() { try? await client.markRead(threadID: threadID) } else { onLeftUnread?() }
    }

    /// A request let go, by its task or its URLSession call.
    nonisolated static func isCancel(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    /// The newest page as it stands, kept on the phone for a cold launch. Only
    /// what the server stored: an unsent message waits in the outbox instead.
    private func remember() {
        guard let offline else { return }
        let stored = entries.map(\.message).filter { !$0.id.hasPrefix("local-") && !$0.id.hasPrefix("pending-") }
        let page = stored.suffix(50).map { message in
            var message = message
            // A photo sent from here: the server's copy, since the preview goes with the app.
            message.images = message.images?.compactMap { $0.hasPrefix("local://") ? LocalImageStore.storedPath(for: $0) : $0 }
            return message
        }
        offline.save(page: MessagePage(messages: Array(page), before: nil), for: threadID)
        keepFailed()
        keepStopped()
    }

    /// What the file of stopped and failed replies holds, so it's written only when that changes.
    @ObservationIgnored private var keptStopped: [StoppedReply] = []

    /// The words of each reply you stopped, and of each that failed once the server had your message, with
    /// why and its Try again, to disk: the server stores nothing of either (CONTRACT.md, Stop), so they
    /// went at the next launch. Its cards don't stay: nothing says what came of them.
    /// One whose message is on a page that isn't loaded is kept as it was, and so is one tried again
    /// until the server has that; from then its answer is on its way, so it no longer says why it failed.
    /// One tried again from the outbox is kept until then too.
    private func keepStopped() {
        guard let offline else { return }
        let loaded = Set(entries.map(\.message.id))
        let sending = Set(entries.filter { $0.turn?.phase == .sending }.map(\.id))
        let rows = Set(entries.map(\.id))
        let kept = keptStopped.filter {
            sending.contains($0.reply.id) || ($0.waiting == nil ? !loaded.contains($0.sent) : !rows.contains($0.reply.id))
        }
        let now = kept + entries.compactMap { entry -> StoppedReply? in
            guard let turn = entry.turn else { return nil }
            if turn.isActive, turn.phase != .sending, let again = keptStopped.first(where: { $0.reply.id == entry.id }) {
                let reply = Message(id: entry.id, role: .agent, via: .app, at: turn.startedAt, markdown: "")
                return StoppedReply(sent: again.sent, reply: reply, reason: Self.noReplyYet, request: again.request)
            }
            guard let sent = sentMessage(of: entry) else { return nil }
            var reply = Message(id: entry.id, role: .agent, via: .app, at: turn.startedAt, markdown: entry.message.markdown)
            reply.steps = turn.steps.map { StoredStep(text: $0.text, tool: $0.tool, at: $0.at) }
            guard case .failed(let reason, let retryable) = turn.phase else { return StoppedReply(sent: sent.message.id, reply: reply) }
            // The look for a dropped one ends with the app.
            return StoppedReply(sent: sent.message.id, reply: reply, reason: reason == Self.lookingForReply ? Self.noReplyYet : reason,
                                request: retryable ? sent.request : nil)
        }
        guard now != keptStopped else { return }
        keptStopped = now
        offline.save(stopped: now, for: threadID)
    }

    /// A message of yours taken back out of the outbox. One the server had already, waiting there to be tried
    /// again, is back in the thread with why it failed and its Try again.
    func tookBack(_ clientID: String) {
        guard let at = keptStopped.firstIndex(where: { $0.reply.id == "pending-" + clientID }), let message = keptStopped[at].waiting else { return }
        keptStopped[at].waiting = nil
        offline?.save(stopped: keptStopped, for: threadID)
        if !entries.contains(where: { $0.message.id == message.id }) {
            Self.remakePreviews(of: message, from: keptStopped[at].request)
            entries.insert(ChatEntry(id: message.id, message: message), at: entries.firstIndex { $0.message.at > message.at } ?? entries.endIndex)
        }
        restoreStopped()
        remember()
    }

    private static let lookingForReply = "The connection dropped. Checking for the reply."
    private static let noReplyYet = "The connection dropped and no reply has arrived yet. Pull to refresh, or try again."

    /// The ones kept, back under your messages that are here. One answered since has the whole reply
    /// instead, and one waiting in the outbox shows there.
    private func restoreStopped() {
        let stored = entries.map(\.message).filter(\.isStored)
        for stopped in keptStopped where stopped.waiting == nil {
            guard let at = entries.firstIndex(where: { $0.message.id == stopped.sent }), !Self.isAnswered(stopped.sent, on: stored),
                  !entries.contains(where: { $0.id == stopped.reply.id }) else { continue }
            // Its row's id again, which pairs the two (sentMessage).
            entries[at] = ChatEntry(id: "local-" + stopped.reply.id.dropFirst("pending-".count), message: entries[at].message,
                                    request: stopped.request)
            var turn = Turn()
            turn.startedAt = stopped.reply.at
            turn.steps = (stopped.reply.steps ?? []).map { Turn.Step(text: $0.text, tool: $0.tool, at: $0.at) }
            turn.phase = stopped.reason.map { .failed(message: $0, retryable: stopped.request != nil) } ?? .stopped
            entries.insert(ChatEntry(id: stopped.reply.id, message: stopped.reply, turn: turn), at: at + 1)
        }
    }

    /// Sends turned down for good, by clientId (too big, say): not kept.
    @ObservationIgnored private var unkept: Set<String> = []
    /// What the file holds, each one's reason by clientId, so the same photos aren't written out again.
    @ObservationIgnored private var keptFailed: [String: String] = [:]

    private static func reasons(_ failed: [FailedSend]) -> [String: String] {
        Dictionary(failed.map { ($0.request.clientId, $0.reason) }, uniquingKeysWith: { a, _ in a })
    }

    /// Each message the server turned down before taking it, to disk with its photos and files, so
    /// its Try again outlives the app. Never sent again by itself. A memo has its own copy.
    private func keepFailed() {
        guard let offline else { return }
        var failed: [FailedSend] = []
        for entry in entries where entry.message.id.hasPrefix("local-") {
            guard let request = entry.request, request.memo == nil, !unkept.contains(request.clientId) else { continue }
            let turn = entries.first { $0.id == "pending-" + request.clientId }?.turn
            let reason: String
            if case .failed(let why, _)? = turn?.phase { reason = why }
            // Tried again and on its way: kept until the server has it, so it outlives the app here too.
            else if turn?.isActive == true, let why = keptFailed[request.clientId] { reason = why }
            else { continue }
            failed.append(FailedSend(message: entry.message, request: request, reason: reason))
        }
        let now = Self.reasons(failed)
        guard now != keptFailed else { return }
        keptFailed = now
        offline.save(failed: failed, for: threadID)
    }

    /// The ones kept, back as they were: your message, its photos and Try again.
    private func restoreFailed() {
        let kept = offline?.failed(threadID) ?? []
        keptFailed = Self.reasons(kept)
        for failed in kept where !entries.contains(where: { $0.id == failed.message.id }) {
            Self.remakePreviews(of: failed.message, from: failed.request)
            var turn = Turn()
            turn.startedAt = failed.message.at
            turn.phase = .failed(message: failed.reason, retryable: true)
            let replyID = "pending-" + failed.request.clientId
            let reply = Message(id: replyID, role: .agent, via: .app, at: failed.message.at, markdown: "")
            let at = entries.firstIndex { $0.message.at > failed.message.at } ?? entries.endIndex
            entries.insert(contentsOf: [ChatEntry(id: failed.message.id, message: failed.message, request: failed.request),
                                        ChatEntry(id: replyID, message: reply, turn: turn)], at: at)
        }
    }

    /// The previews of photos sent from here live in memory only: made again from the photos themselves.
    private static func remakePreviews(of message: Message, from request: SendRequest?) {
        for (key, photo) in zip(message.images ?? [], request?.images ?? []) where key.hasPrefix("local://") && LocalImageStore.get(key) == nil {
            if let preview = Data(base64Encoded: photo).flatMap(UIImage.init) { LocalImageStore.put(preview, key: key) }
        }
    }

    /// Your messages the server never accepted (they still carry their `local-` id), each with its
    /// reply row, which a Try again leaves at the end of the thread. One the server stored after all
    /// (a stop or a drop just before `accepted`) is on the page already, so it isn't kept twice.
    private func unsentMessages(notIn page: [Message]) -> [[ChatEntry]] {
        entries.compactMap { entry in
            guard entry.message.id.hasPrefix("local-") else { return nil }
            guard !page.contains(where: { Self.isCopy($0, of: entry.message) }) else { return nil }
            let replyID = "pending-" + entry.id.dropFirst("local-".count)
            return [entry] + entries.filter { $0.id == replyID }
        }
    }

    /// The rows of your messages the server stored after all though the app never saw `accepted`,
    /// with their reply rows: a message new on the page has your words, so it stands in for them.
    /// One new message for each, so the same words sent before and shown already stay apart.
    private func storedAfterAll(in page: [Message]) -> Set<String> {
        let shown = Set(entries.map(\.message.id))
        var copies = page.filter { !shown.contains($0.id) }
        var ids = Set<String>()
        for entry in entries where entry.message.id.hasPrefix("local-") {
            guard let copy = copies.firstIndex(where: { Self.isCopy($0, of: entry.message) }) else { continue }
            copies.remove(at: copy)
            ids.insert(entry.id)
            ids.insert("pending-" + entry.id.dropFirst("local-".count))
        }
        return ids
    }

    /// The server's copy of a message of yours: your words and as many photos, stored within two
    /// minutes of when it was sent from here. Words alone let a later photo from the share sheet or
    /// another device stand in for a failed photo here, which then lost its Try again.
    static func isCopy(_ stored: Message, of local: Message) -> Bool {
        stored.role == .person && (stored.text ?? "") == (local.text ?? "")
            && (stored.images?.count ?? 0) == (local.images?.count ?? 0)
            && abs(stored.at.timeIntervalSince(local.at)) <= 120
    }

    /// Your photos, once a reply ends: the server's paths for them now, learned before only
    /// from a later refresh, which a thread with no poll may not run for a long while; a
    /// preview let go showed "Photo unavailable", and the copy kept for a cold launch had none.
    private func learnPhotoPaths(ofReply replyID: String) {
        let sentID = "local-" + replyID.dropFirst("pending-".count)
        guard let sent = entries.first(where: { $0.id == sentID })?.message,
              sent.images?.contains(where: { $0.hasPrefix("local://") }) == true else { return }
        Task { await learnPhotoPaths(of: sent) }
    }

    /// The server's paths for photos sent from here, read off the newest page: noted for the
    /// previews, and the copy kept on the phone saved again with them. The rows are left as they are.
    private func learnPhotoPaths(of sent: Message) async {
        guard let page = try? await client.messages(threadID: threadID, before: nil, limit: 10),
              let stored = page.messages.first(where: { $0.id == sent.id }) else { return }
        _ = Self.keepingLocalPhotos(stored, over: sent)
        remember()
    }

    /// The server's copy of a photo sent from here keeps the local preview, so the bubble
    /// doesn't flash or empty when it merges in. The server's path is noted for
    /// when the preview has been let go.
    private static func keepingLocalPhotos(_ message: Message, over shown: Message?) -> Message {
        guard let local = shown?.images, local.contains(where: { $0.hasPrefix("local://") }) else { return message }
        for (key, path) in zip(local, message.images ?? []) { LocalImageStore.remember(path, for: key) }
        var merged = message
        merged.images = local
        return merged
    }

    /// Merges the newest page into what's on screen without disturbing older
    /// pages or the scroll position: updates known messages (edits), adds new
    /// ones in time order. Returns whether anything changed, so the home thread's regular check
    /// can ease off. `readable`: as in reload.
    @discardableResult
    func refreshLatest(readable: () -> Bool = { true }) async -> Bool {
        guard loaded, !isLoading, !isResponding else { return false }
        let current = generation
        let edited = edits
        let page: MessagePage
        do {
            page = try await client.messages(threadID: threadID, before: nil, limit: 50)
            onReach?(nil)
        } catch {
            if !Self.isCancel(error) { onReach?(error) }
            return false
        }
        guard current == generation, !isResponding else { return false }
        guard !page.messages.isEmpty else { return false }
        // Moved or put back while it was on its way: the page is from before; the next
        // refresh brings it as it is now.
        guard edited == edits else { return false }
        // More than a page arrived since (a long time away): merging would leave a gap
        // paging can't fill, so start over from the newest page.
        let known = Set(entries.map(\.message.id))
        if page.before != nil, !page.messages.contains(where: { known.contains($0.id) }) {
            await reload(readable: readable)
            return true
        }
        let ids = Set(page.messages.map(\.id))
        let before = entries.count
        // A message the server kept though the stream dropped before `accepted`: its failed bubble and
        // Try again go, as a reload lets them go, since the server's copy and its reply come in below.
        // Kept, the message showed twice.
        let keptAfterAll = storedAfterAll(in: page.messages)
        if !keptAfterAll.isEmpty { entries.removeAll { keptAfterAll.contains($0.id) } }
        var index = Dictionary(entries.enumerated().map { ($1.message.id, $0) }, uniquingKeysWith: { a, _ in a })
        var inserted = false
        var changed = entries.count != before
        for message in page.messages {
            if let i = index[message.id] {
                let merged = Self.keepingLocalPhotos(message, over: entries[i].message)
                if entries[i].message != merged { entries[i].message = merged; changed = true }
                continue
            }
            let entry = ChatEntry(id: message.id, message: message, turn: Turn(stored: message))
            let at = entries.firstIndex { $0.message.at > message.at } ?? entries.endIndex
            entries.insert(entry, at: at)
            index = Dictionary(entries.enumerated().map { ($1.message.id, $0) }, uniquingKeysWith: { a, _ in a })
            inserted = true
        }
        // A reply the server finished after the connection dropped past `accepted`, stored on this
        // page: its "checking for the reply" row goes, as a reload lets it go. Recovery gave up
        // after 93 seconds, or the next send cancelled it, and the poll brought the reply in
        // beside the row.
        let answeredDrops = entries.filter { isAnsweredDrop($0, on: page.messages, ids: ids) }.map(\.id)
        if !answeredDrops.isEmpty {
            entries.removeAll { answeredDrops.contains($0.id) }
            changed = true
        }
        if inserted || changed { remember() }
        answered(page.messages)
        // Seen arriving while the thread was open: read.
        if inserted {
            if readable() { try? await client.markRead(threadID: threadID) } else { onLeftUnread?() }
        }
        return inserted || changed
    }

    /// Asks for what's new while the thread is on screen: every 6 seconds after something lands, easing to
    /// every 30 while nothing does. `always`: the home thread. Any other asks only while it ends with a
    /// message of yours that waits for its answer: with the app closed mid-reply and the thread opened
    /// again before the reply was stored, nothing brought it in.
    func follow(always: Bool, every pace: Duration = .seconds(6)) async {
        var wait = pace
        while !Task.isCancelled {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, always || !loaded || awaitsAnswer() else { return }
            let landed = await refreshLatest(readable: isOnScreen)
            wait = landed || !loaded ? pace : min(wait * 2, pace * 5)
        }
    }

    /// The last message the server has here is yours, past anything the agent said by itself, sent or tried
    /// again in the last few minutes, and nothing says it won't be answered: it may be on its way. Not asked of the one in row `sending`.
    private func awaitsAnswer(besides sending: String? = nil) -> Bool {
        guard !isResponding, let at = entries.lastIndex(where: { $0.message.isStored && !$0.message.saidByItself }) else { return false }
        let last = entries[at], after = entries[(at + 1)...]
        let since = after.compactMap(\.turn?.startedAt).reduce(last.message.at, max)
        guard last.id != sending, last.message.role == .person, since.timeIntervalSinceNow > -Self.answerWait else { return false }
        return !after.contains {
            switch $0.turn?.phase {
            case .stopped: true
            case .failed: !Self.wasDropped($0)
            default: false
            }
        }
    }

    /// How long after a message of yours the thread still looks for its answer.
    private static let answerWait: TimeInterval = 600

    /// A reply row left failed or stopped after `accepted` (its message has the server's id), whose
    /// reply is on the page after all.
    private func isAnsweredDrop(_ entry: ChatEntry, on page: [Message], ids: Set<String>) -> Bool {
        guard let sent = sentMessage(of: entry), ids.contains(sent.message.id) else { return false }
        return Self.isAnswered(sent.message.id, on: page)
    }

    /// Your message the server took whose reply row failed, or was stopped with words in it, for that row.
    private func sentMessage(of reply: ChatEntry) -> ChatEntry? {
        guard reply.id.hasPrefix("pending-") else { return nil }
        switch reply.turn?.phase {
        case .failed: break
        case .stopped where reply.message.markdown?.isEmpty == false: break
        default: return nil
        }
        let sentID = "local-" + reply.id.dropFirst("pending-".count)
        return entries.first { $0.id == sentID && !$0.message.id.hasPrefix("local-") }
    }

    /// The failed and stopped reply rows whose message is on the page with no answer, each with that message.
    private func unansweredFailures(on page: [Message]) -> [(sent: ChatEntry, reply: ChatEntry)] {
        entries.compactMap { reply in
            guard let sent = sentMessage(of: reply), page.contains(where: { $0.id == sent.message.id }),
                  !Self.isAnswered(sent.message.id, on: page) else { return nil }
            return (sent, reply)
        }
    }

    /// Whether the page has the reply to your message `id`: the agent speaks next after it, or, with
    /// more of yours sent since, there's a reply for each. The reply to a later message isn't its own, and
    /// what the agent says by itself is no reply at all.
    static func isAnswered(_ id: String, on page: [Message]) -> Bool {
        guard let at = page.firstIndex(where: { $0.id == id }) else { return false }
        let after = page[(at + 1)...].filter { $0.moved == nil && !$0.saidByItself }
        guard let next = after.first else { return false }
        if next.role == .agent { return true }
        return after.filter { $0.role == .agent }.count > after.filter { $0.role == .person }.count
    }

    /// A drop past `accepted` whose reply hasn't come in yet: the server is still finishing it. One the
    /// server said it couldn't give isn't on its way.
    private var awaitsDroppedReply: Bool {
        entries.contains { Self.wasDropped($0) && sentMessage(of: $0) != nil }
    }

    /// Failed with the connection, which says nothing of whether the server went on.
    private static func wasDropped(_ entry: ChatEntry) -> Bool {
        guard case .failed(let reason, _)? = entry.turn?.phase else { return false }
        return reason == lookingForReply || reason == noReplyYet
    }

    /// What a failed reply's row says. The server's reason was true when it came: once something sent later
    /// has been answered, or a day has gone by, it's mended or it's over ("signed out", "comes back at
    /// 3:45 PM"), so the row says only that this one wasn't answered.
    static func failureWords(_ reply: ChatEntry, in entries: [ChatEntry], now: Date = .now) -> String? {
        guard case .failed(let reason, let retryable)? = reply.turn?.phase else { return nil }
        let sentID = "local-" + reply.id.dropFirst("pending-".count)
        // One that can't be tried again is about that reply alone, and one the server never had didn't send.
        guard retryable, reason != lookingForReply, let failed = reply.turn?.startedAt,
              entries.contains(where: { $0.id == sentID && $0.message.isStored }) else { return reason }
        let answeredSince = entries.contains {
            $0.message.role == .agent && $0.message.isStored && $0.message.moved == nil && !$0.message.saidByItself && $0.message.at > failed
        }
        guard answeredSince || !Calendar.current.isDate(failed, inSameDayAs: now) else { return reason }
        return reply.message.body.isEmpty ? "This one wasn't answered." : "This one wasn't finished."
    }

    /// Pages back until `messageID` is loaded (or history runs out). For jumping to a search result.
    func loadUntil(messageID: String, maxPages: Int = 20) async {
        await loadIfNeeded()
        var pages = 0
        var waited = Duration.zero
        // Another load took the first one's place (the thread had something unread).
        while !loaded, isLoading, waited < Self.waitForLoad {
            waited += .milliseconds(50)
            try? await Task.sleep(for: .milliseconds(50))
        }
        while !entries.contains(where: { $0.message.id == messageID }), hasOlder, !olderFailed, pages < maxPages {
            // A load already in flight makes loadOlder return at once: wait for that load
            // instead of spending a page on it, so the pages reach the message and highlight it.
            if isLoading {
                guard waited < Self.waitForLoad else { return }
                waited += .milliseconds(50)
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            await loadOlder()
            pages += 1
        }
    }

    /// How long a jump waits on a load it did not start before it gives up.
    static let waitForLoad = Duration.seconds(5)

    func loadOlder() async {
        guard hasOlder, !isLoading, let cursor = olderCursor else { return }
        let current = generation
        isLoading = true
        olderFailed = false
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await client.messages(threadID: threadID, before: cursor, limit: 50)
            guard current == generation else { return }
            entries.insert(contentsOf: page.messages.map { ChatEntry(id: $0.id, message: $0, turn: Turn(stored: $0)) }, at: 0)
            restoreStopped()
            keepStopped()
            olderCursor = page.before
            hasOlder = page.before != nil
        } catch {
            // Not loadError: its Try again reloads the newest page and drops the older ones.
            if current == generation, !Self.isCancel(error) { olderFailed = true }
        }
    }

    // MARK: Replying to one message

    /// Reply on a message: its quote waits over the field. Only a message the server has stored,
    /// since the server keeps a quote only by an id it knows.
    func reply(to message: Message) {
        guard message.isStored else { return }
        replyingTo = MessageQuote.of(message)
    }

    /// The quote let go without sending.
    func cancelReply() { replyingTo = nil }

    /// Your messages whose quote is unfolded to the whole message, by id. Kept here, so a
    /// row rebuilt as the thread scrolls stays as you left it.
    private(set) var unfolded: Set<String> = []

    /// A quote is unfolding or folding: the thread holds still above it while its bubble
    /// grows or shrinks, instead of keeping to the bottom.
    private(set) var folding = false
    @ObservationIgnored private var foldingEnds: Task<Void, Never>?

    /// A tap on a sent message's quote: unfolded, or folded back to two lines.
    func toggleQuote(on messageID: String) {
        folding = true
        foldingEnds?.cancel()
        foldingEnds = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.folding = false
        }
        if unfolded.remove(messageID) == nil { unfolded.insert(messageID) }
    }

    /// A reminder deck folding back: how far the thread scrolls up as it folds, so the
    /// deck forms under your finger, where its Collapse was. Mid-thread, it formed near the top,
    /// half under the header. `id` tells one fold from the next.
    struct FoldShift: Equatable {
        let id: Int
        let by: CGFloat
        /// A pinch folding the deck under your fingers: `by` counts from where the thread
        /// was when that pinch began, and moves with the fingers, not on a spring.
        var pinch: Int? = nil
        var animated = true
    }
    private(set) var foldShift: FoldShift?

    func shiftUp(by distance: CGFloat) {
        foldShift = FoldShift(id: (foldShift?.id ?? 0) + 1, by: distance)
    }

    /// A number for a pinch beginning on a deck in this thread, never one given before.
    /// Each deck counted its own from 1, and so did a deck rebuilt as the thread scrolled: the
    /// thread took a second deck's first pinch for the last one it followed and moved from where
    /// that one began, a jump to another part of the thread.
    func nextPinch() -> Int {
        pinchCount += 1
        return pinchCount
    }
    @ObservationIgnored private var pinchCount = 0

    /// The thread up by `distance` from where it was when this pinch began.
    func shiftUp(by distance: CGFloat, pinch: Int, animated: Bool) {
        foldShift = FoldShift(id: (foldShift?.id ?? 0) + 1, by: distance, pinch: pinch, animated: animated)
    }

    /// A reminder deck fanning open, closing or turning a card: the thread holds still
    /// above it while it grows or shrinks, as it does for a quote.
    func holdStill() {
        folding = true
        foldingEnds?.cancel()
        foldingEnds = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.folding = false
        }
    }

    /// The quoted message's whole words, when it's in the thread on screen; its excerpt otherwise.
    /// A passage you asked about is only its own words: unfolded, it's the passage, not
    /// the whole message around it.
    func quotedWords(_ quote: MessageQuote) -> String {
        if quote.isPassage { return quote.excerpt }
        return entries.first { $0.message.id == quote.id }.map { MessageQuote.whole($0.message) } ?? quote.excerpt
    }

    /// The quote for the words going now, cleared from the field.
    func takeReply() -> MessageQuote? {
        defer { replyingTo = nil }
        return replyingTo
    }

    // MARK: Sending

    /// You sent something that waits its turn: the thread goes to it, as for one that goes at once.
    func countSend() { sendCount += 1 }

    /// `clientID`: a queued message's own retry key, so a send from the outbox that the server
    /// got before is taken once. `fromNotification`: typed into a notification's Reply.
    /// `quote`: the message you're replying to. `timeZone`: the one it was written in, for one from the outbox.
    /// False when it didn't go (nothing to send, or a reply still out): the caller keeps it. The
    /// outbox once took it out of line first and lost it then, without a word.
    @discardableResult
    func send(_ text: String, attachments: [PendingAttachment] = [], spoken: Bool = false,
              clientID: String? = nil, fromNotification: Bool = false, quote: MessageQuote? = nil,
              timeZone: String = TimeZone.current.identifier) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty, !isResponding else { return false }
        let queued = clientID != nil
        let clientID = clientID ?? UUID().uuidString
        var photos: [String] = []
        /// The words on each photo, in its order (PhotoWords): the server keeps them beside
        /// the message, so later turns can read them.
        var photoWords: [String] = []
        var files: [SendRequest.FilePayload] = []
        var localImages: [String] = []
        for (index, attachment) in attachments.enumerated() {
            switch attachment.kind {
            case .photo(let jpeg):
                photos.append(jpeg.base64EncodedString())
                photoWords.append(attachment.readText ?? "")
                if let preview = attachment.preview {
                    let key = "local://\(clientID)/\(index)"
                    LocalImageStore.put(preview, key: key)
                    localImages.append(key)
                }
            case .file(let name, let data):
                files.append(.init(name: name, data: data.base64EncodedString()))
            }
        }
        var request = SendRequest(text: trimmed, images: photos.isEmpty ? nil : photos,
                                  imageText: photoWords.contains(where: { !$0.isEmpty }) ? photoWords : nil,
                                  clientId: clientID, files: files.isEmpty ? nil : files,
                                  fromNotification: fromNotification ? true : nil, timeZone: timeZone)
        // The message you're replying to, by its id.
        request.carry(quote)
        // Matches what the server stores, so a refresh doesn't change the bubble.
        let attached = files.isEmpty ? "" : "Attached: " + files.map(\.name).joined(separator: ", ")
        let shown = [trimmed, attached].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let local = Message(id: "local-" + request.clientId, role: .person, via: .app, at: .now,
                            text: shown, images: localImages.isEmpty ? nil : localImages, quote: quote)
        entries.append(ChatEntry(id: local.id, message: local, request: request))
        // One from the queue was counted as it was queued: counted as it goes, it pulled the thread to
        // the bottom while you were reading further up.
        if !queued { sendCount += 1 }
        start(request)
        if spoken, let replyID = activeReplyID { spokenReplies.insert(replyID) }
        return true
    }

    /// A voice memo: your bubble shows at once with the audio from the phone;
    /// the audio uploads before the message goes, so a turn never starts without it. Sent
    /// after the reply in flight, if there is one.
    func sendMemo(_ memo: MemoRecording) {
        let request = SendRequest(text: "", clientId: memo.clientID,
                                  memo: .init(ref: nil, transcript: memo.transcript, seconds: memo.seconds))
        memoFiles[memo.clientID] = memo.file
        // Kept on the phone until the server has it: kept only here, one that didn't reach
        // the server was gone with the app. A live server's only, as the thread's copy is.
        if offline != nil { IslandMemo.keep(memo, in: threadID, defaults: defaults) }
        let local = Message(id: "local-" + memo.clientID, role: .person, via: .app, at: .now,
                            text: memo.transcript.isEmpty ? "Voice memo" : "Voice memo: \(memo.transcript)", audio: "local:\(memo.file.lastPathComponent)",
                            audioSeconds: memo.seconds)
        entries.append(ChatEntry(id: local.id, message: local, request: request))
        sendCount += 1
        guard isResponding else {
            start(request)
            return
        }
        // It waits its turn behind any memo before it, and goes when the reply finishes:
        // each one polled on its own went in whichever order its poll woke, and
        // after words you queued later.
        waitingMemos.append((request, local.at))
    }

    /// Memos waiting on their upload, by clientId: the file on the phone.
    private var memoFiles: [String: URL] = [:]

    /// Memos made while a reply was on its way, oldest first, each with when you made it.
    private var waitingMemos: [(request: SendRequest, at: Date)] = []

    /// A memo waits here that you made before `date`: it goes before words queued then.
    func hasMemo(madeBefore date: Date) -> Bool {
        waitingMemos.first.map { $0.at < date } ?? false
    }

    /// Replies to hold-to-talk sends: voiced when they land, played in the thread.
    private var spokenReplies: Set<String> = []

    /// The reply in the agent's voice: the server's own when it has one (feature `speech`), else
    /// read out on the phone (PhoneVoice). A server that answers 404 or fails is voiced on the
    /// phone too; only a phone that can't voice it leaves the words as they are. False when there
    /// are no words to voice.
    private func voice(_ markdown: String, messageID: String) -> Bool {
        let text = PlainReply.from(markdown)
        guard !text.isEmpty else { return false }
        // Counted while on its way, so a talk conversation knows to wait for it.
        SpokenAudio.shared.voicing += 1
        let client = client
        let serverSpeaks = Features.current.has(.speech)
        Task {
            defer { SpokenAudio.shared.voicing -= 1 }
            if serverSpeaks {
                do {
                    let data = try await client.speak(text: text)
                    SpokenAudio.shared.store(data, for: messageID, play: true)
                    return
                } catch BrainError.notFound {
                    Features.report(.speech)
                } catch {
                    PhoneVoice.log.failed("the server didn't voice the reply, so the phone does", error)
                }
            }
            guard let data = await PhoneVoice.speak(text) else { return }
            SpokenAudio.shared.store(data, for: messageID, play: true)
        }
        return true
    }

    /// Resends with the same clientId; the server treats it as the same message.
    func retry(replyID: String) {
        // Your message by its clientId: a memo that waited for a reply isn't the row before
        // its own.
        let sentID = "local-" + replyID.dropFirst("pending-".count)
        guard let index = entries.firstIndex(where: { $0.id == replyID }),
              let request = entries.first(where: { $0.id == sentID })?.request else { return }
        // Another reply is on its way: this goes when it's done, as a memo does.
        guard !isResponding else {
            if !waitingRetries.contains(replyID) { waitingRetries.append(replyID) }
            return
        }
        waitingRetries.removeAll { $0 == replyID }
        entries.remove(at: index)
        start(request)
        keepFailed()
    }

    /// Try again tapped while another reply was on its way, by the failed row's id, in the order tapped.
    @ObservationIgnored private var waitingRetries: [String] = []

    /// Stops the turn on the server too (Stop once only stopped the app listening, and the
    /// server finished the turn, marked it unread and pushed it). An older server without
    /// the route, or one out of reach, may still finish the reply; the thread keeps
    /// checking for it then.
    func stop() {
        guard let replyID = activeReplyID, isResponding else { return }
        streamTask?.cancel()
        streamTask = nil
        update(replyID) { $0.turn?.phase = .stopped }
        finish(replyID)
        remember()
        let clientID = String(replyID.dropFirst("pending-".count))
        // A memo stopped before the server took it stays stopped: the copy kept for the server went
        // by itself at the next launch, and was answered with a push.
        if offline != nil, memoFiles[clientID] != nil { IslandMemoQueue.remove(clientID, in: defaults) }
        let threadID = threadID
        let client = client
        // Its own task, so a send right after can't cancel the stop on its way to the server.
        Task { [weak self] in
            let stopped = (try? await client.stop(threadID: threadID, clientId: clientID)) ?? false
            // A newer send owns the thread now, as it did before there was a stop route.
            guard !stopped, let self, self.activeReplyID == replyID else { return }
            self.recover(replyID, whileWaiting: nil)
        }
    }

    func leave() {
        streamTask?.cancel()
        streamTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        firstLoad?.cancel()
        // Nothing here sends its memos any more, so the ones still waiting go the island's way.
        IslandMemo.letGo(of: memoFiles.keys)
        if let replyID = activeReplyID, isResponding { update(replyID) { $0.turn?.phase = .stopped } }
        endLiveTurn(reply: "Stopped.", failed: true)
    }

    private func start(_ request: SendRequest) {
        hungUp = false
        streamTask?.cancel()
        // The look for a dropped reply stops for this send; the thread reads the server's page
        // once this reply is done instead, so a work thread, which has no poll, still shows it.
        // The same for one that was on its way when the app closed.
        if awaitsDroppedReply || awaitsAnswer(besides: "local-" + request.clientId) { looksAfterTurn = true }
        recoveryTask?.cancel()
        let replyID = "pending-" + request.clientId
        let placeholder = Message(id: replyID, role: .agent, via: .app, at: .now, markdown: "")
        entries.append(ChatEntry(id: replyID, message: placeholder, turn: Turn()))
        activeReplyID = replyID
        beginLiveTurn(request.memo != nil ? "Voice memo" : request.text, clientID: request.clientId)

        let client = client
        let threadID = threadID
        let memoFile = memoFiles[request.clientId]
        streamTask = Task { [weak self] in
            var accepted = false
            var request = request
            do {
                // A memo's audio goes up first, retried twice; once up, a retry reuses the ref.
                if var memo = request.memo, memo.ref == nil, let memoFile {
                    var tries = 0
                    while true {
                        do {
                            memo.ref = try await client.uploadAudio(clientID: request.clientId, file: memoFile)
                            break
                        } catch BrainError.notFound {
                            // A server without voice memos: the mic's memo goes, and this one says why.
                            Features.report(.memos)
                            throw BrainError.server(status: 404, message: "This server doesn't take voice memos.")
                        } catch {
                            tries += 1
                            if tries >= 3 || Task.isCancelled { throw error }
                            try await Task.sleep(for: .seconds(Double(tries * 2)))
                        }
                    }
                    request.memo = memo
                    self?.uploaded(request)
                }
                let stream = client.send(request, threadID: threadID)
                for try await event in stream {
                    guard !Task.isCancelled, let self else { return }
                    if case .accepted = event { accepted = true }
                    self.apply(event, to: replyID)
                }
                guard !Task.isCancelled else { return }
                self?.finishIfOpen(replyID, accepted: accepted)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.dropped(replyID, accepted: accepted, error: error)
            }
        }
    }

    /// The memo's upload is done: its ref goes on the request kept for a retry.
    private func uploaded(_ request: SendRequest) {
        let sentID = "local-" + request.clientId
        if let index = entries.firstIndex(where: { $0.id == sentID }) { entries[index].request = request }
        // And on the copy kept for the server, so a later launch's send doesn't upload it again.
        if offline != nil, let ref = request.memo?.ref { IslandMemoQueue.update(request.clientId, in: defaults) { $0.ref = ref } }
    }

    private func apply(_ event: StreamEvent, to replyID: String) {
        guard replyID == activeReplyID else { return }
        switch event {
        case .accepted(let id):
            onReach?(nil)
            onAccepted?()
            update(replyID) { $0.turn?.phase = .working }
            // The server has the memo: the copy kept for it goes.
            let clientID = String(replyID.dropFirst("pending-".count))
            if offline != nil, memoFiles[clientID] != nil { IslandMemoQueue.remove(clientID, in: defaults) }
            // Your message now has the server's id, so later refreshes recognize it. Found by its
            // clientId: a memo that waited for a reply isn't the row before its own.
            if let index = entries.firstIndex(where: { $0.id == "local-" + clientID }), entries[index].request != nil {
                entries[index].message = entries[index].message.withID(id)
                showOnce(id, in: entries[index].id)
            }
            keepFailed()
            keepStopped()
        case .queued(let behind):
            update(replyID) { $0.turn?.phase = .queued(behind: behind) }
        case .status(let text, let tool):
            if let liveTurn { Task { await liveTurn.status(text) } }
            update(replyID) {
                $0.turn?.steps.append(Turn.Step(text: text, tool: tool, at: .now))
                switch $0.turn?.phase {
                case .writing: break
                default: $0.turn?.phase = .working
                }
            }
        case .delta(let markdown, let replace):
            update(replyID) {
                $0.message.markdown = replace ? markdown : ($0.message.markdown ?? "") + markdown
                if !markdown.isEmpty { $0.turn?.phase = .writing }
            }
        case .card(let card):
            update(replyID) {
                $0.message.cards = ($0.message.cards ?? []) + [card]
            }
        case .done(let id, let durationMs, let images, let suggestions):
            ParsedMarkdown.carry(from: replyID, to: id)
            update(replyID) {
                $0.turn?.phase = .done(durationMs: durationMs)
                // The reply's pictures come with done; before, they showed only after a reload.
                $0.message = Message(id: id, role: .agent, via: .app, at: .now,
                                     markdown: $0.message.markdown, images: images, cards: $0.message.cards,
                                     suggestions: suggestions)
            }
            doneReplyID = replyID
            doneReplyIsVoiced = false
            if spokenReplies.remove(replyID) != nil,
               let markdown = entries.first(where: { $0.id == replyID })?.message.markdown {
                doneReplyIsVoiced = voice(markdown, messageID: id)
            }
            showOnce(id, in: replyID)
            // Answered, so no resend: the base64 photos and files kept for one can go.
            let sentID = "local-" + replyID.dropFirst("pending-".count)
            if let index = entries.firstIndex(where: { $0.id == sentID }) { entries[index].request = nil }
            remember()
            learnPhotoPaths(ofReply: replyID)
            finish(replyID)
        case .error(let message, let retryable):
            update(replyID) { $0.turn?.phase = .failed(message: message, retryable: retryable) }
            remember()
            learnPhotoPaths(ofReply: replyID)
            finish(replyID)
        case .reaction(let id, let reaction):
            // The agent's tapback on the message it's answering, which has the server's id by now.
            if let index = entries.firstIndex(where: { $0.message.id == id }) {
                entries[index].message.reaction = reaction
            }
        case .gist(let id, let gist):
            // The memo's one line, under the server's id by now.
            if let index = entries.firstIndex(where: { $0.message.id == id }) {
                entries[index].message.gist = gist
            }
        }
    }

    /// A message the server had before this send, its `accepted` lost on the way here, may be on a page
    /// that's in already: only `row`, the one this send is in, stays. The thread is read again after the
    /// reply, for where the server has it.
    private func showOnce(_ id: String, in row: String) {
        let isCopy = { (entry: ChatEntry) in entry.message.id == id && entry.id != row }
        guard entries.contains(where: isCopy) else { return }
        entries.removeAll(where: isCopy)
        reloadAfterTurn = true
    }

    /// Your tapback on a reply, or nil to take it back. Shown at once; put back
    /// if the server didn't take it.
    func react(messageID: String, reaction: String?) {
        guard let index = entries.firstIndex(where: { $0.message.id == messageID }) else { return }
        // What the server has: the reaction before the first tap still on its way.
        let before = reacting[messageID] ?? entries[index].message.reaction
        reacting[messageID] = .some(before)
        let token = reactions.tap(messageID)
        entries[index].message.reaction = reaction
        // A refresh already on its way read the page before the server had it: counted as an edit, so
        // that page isn't merged over it and the tapback doesn't blink off.
        edits += 1
        Task {
            do {
                try await client.react(threadID: threadID, messageID: messageID, reaction: reaction)
                edits += 1
                if reactions.isLatest(token, for: messageID) {
                    reactions.finish(token, for: messageID)
                    reacting[messageID] = nil
                } else {
                    reacting[messageID] = .some(reaction)
                }
                remember()
            } catch {
                if error as? BrainError == .notFound { Features.report(.reactions) }
                // Only the latest tap's failure puts the row back, to what the server has: a first
                // tap's failure put it back over a second.
                guard reactions.isLatest(token, for: messageID) else { return }
                reactions.finish(token, for: messageID)
                let fromBrain = reacting[messageID] ?? before
                reacting[messageID] = nil
                if let index = entries.firstIndex(where: { $0.message.id == messageID }) {
                    entries[index].message.reaction = fromBrain
                }
            }
        }
    }

    /// A work thread branched off a message; the message is marked with it.
    func branch(messageID: String) async throws -> ThreadSummary {
        let thread = try await client.branch(threadID: threadID, messageID: messageID)
        if let index = entries.firstIndex(where: { $0.message.id == messageID }) {
            entries[index].message.branches = (entries[index].message.branches ?? [])
                + [Message.Branch(threadId: thread.id, title: thread.title)]
        }
        remember()
        return thread
    }

    // MARK: Message actions

    /// The exchange moved to another thread: its messages leave this one, and the row the server
    /// keeps in their place takes the first one's spot.
    func move(messageID: String, to threadID: String) async throws -> MoveResult {
        let result = try await client.move(threadID: self.threadID, messageID: messageID, to: threadID)
        apply(result)
        return result
    }

    /// What the server moved leaves the thread, and its row takes the first one's spot.
    private func apply(_ result: MoveResult) {
        let gone = Set(result.moved.map(\.id))
        let at = entries.firstIndex { gone.contains($0.message.id) }
            ?? entries.firstIndex { $0.message.at > result.marker.at } ?? entries.endIndex
        let before = entries[..<at].filter { !gone.contains($0.message.id) }.count
        // Never twice: a refresh may have brought the row in while the batch faded.
        var kept = entries.filter { !gone.contains($0.message.id) && $0.message.id != result.marker.id }
        kept.insert(ChatEntry(id: result.marker.id, message: result.marker), at: min(before, kept.count))
        entries = kept
        edits += 1
        remember()
    }

    /// Undo on a "Moved to" row: the messages come back where they were and the row goes. A
    /// second tap while the first is on its way does nothing, since the server no longer has
    /// the move. Each comes back at its own time, among the others.
    /// `animation` (a batch's Undo): the thread opens room for them in it, then they
    /// fade in where they were, so nothing passes over them on the way.
    func undoMove(markerID: String, animation: Animation? = nil) async throws {
        guard undoing.insert(markerID).inserted else { return }
        defer { undoing.remove(markerID) }
        let back = try await client.undoMove(threadID: threadID, markerID: markerID)
        guard let at = entries.firstIndex(where: { $0.message.id == markerID }) else { return }
        let ids = Set(back.map(\.id))
        var kept = entries
        kept.remove(at: at)
        kept.removeAll { ids.contains($0.message.id) }
        for message in back {
            let index = kept.firstIndex { $0.message.at > message.at } ?? kept.endIndex
            kept.insert(ChatEntry(id: message.id, message: message, turn: Turn(stored: message)), at: index)
        }
        edits += 1
        if let animation {
            faded.formUnion(ids)
            withAnimation(animation) { entries = kept }
            try? await Task.sleep(for: Self.roomBeat)
            withAnimation(Theme.content) { faded.subtract(ids) }
        } else {
            entries = kept
        }
        remember()
    }

    /// Rows drawn clear for a moment: a batch fading out before the thread closes up
    /// over it, or fading in once the thread has made room.
    private(set) var faded: Set<String> = []
    /// How long the thread takes to make room or close up before the rows fade, in the house spring.
    private static let roomBeat: Duration = .milliseconds(280)

    // MARK: Selecting several (bulk move)

    /// You chose Select on a message: each message wears a mark, a tap picks or lets go of its
    /// exchange, and a bar takes the composer's place until you move them or cancel.
    private(set) var selecting = false
    /// The messages picked, by id: whole exchanges, as a move takes them.
    private(set) var selected: Set<String> = []
    /// The picked messages on their way to the server.
    private(set) var movingSelected = false
    /// The most one move takes, as the server holds it.
    static let selectionLimit = 200

    /// Select from a message's menu: the thread starts selecting with that message's exchange.
    func beginSelecting(with messageID: String) {
        selected = Set(exchangeIDs(of: messageID))
        selecting = true
    }

    /// A tap on a message while selecting: its exchange is picked, or let go if it was. False
    /// when picking it would pass the limit.
    @discardableResult
    func toggleSelected(_ messageID: String) -> Bool {
        let exchange = exchangeIDs(of: messageID)
        if selected.contains(messageID) {
            selected.subtract(exchange)
            return true
        }
        let next = selected.union(exchange)
        guard next.count <= Self.selectionLimit else { return false }
        selected = next
        return true
    }

    func endSelecting() {
        guard selecting || !selected.isEmpty else { return }
        selecting = false
        selected = []
    }

    /// A row that can be picked: a message the server has stored whose exchange is all in, not a row
    /// marking a move and not a reply still coming.
    func isSelectable(_ entry: ChatEntry) -> Bool {
        guard entry.message.isStored, entry.message.moved == nil, entry.turn?.isActive != true else { return false }
        let ids = Set(exchangeIDs(of: entry.message.id))
        return !entries.contains { ids.contains($0.message.id) && ($0.turn?.isActive == true || !$0.message.isStored) }
    }

    /// The exchange a message belongs to, as the server finds it: your
    /// message and the run of answers after it; an answer brings your message before it; a line
    /// the agent posted on its own goes alone. In the thread's order.
    func exchangeIDs(of messageID: String) -> [String] {
        guard let index = entries.firstIndex(where: { $0.message.id == messageID }), entries[index].message.moved == nil else { return [] }
        func answers(after person: Int) -> [Int] {
            var run: [Int] = []
            var next = person + 1
            while next < entries.count, run.count < 6 {
                let message = entries[next].message
                guard message.role == .agent, message.via != .system, message.moved == nil else { break }
                run.append(next)
                next += 1
            }
            return run
        }
        let message = entries[index].message
        let indices: [Int]
        if message.role == .person {
            indices = [index] + answers(after: index)
        } else if message.via == .system {
            indices = [index]
        } else {
            var back = index - 1
            while back >= 0, entries[back].message.role == .agent, entries[back].message.via != .system,
                  entries[back].message.moved == nil { back -= 1 }
            if back >= 0, entries[back].message.role == .person {
                let pair = [back] + answers(after: back)
                indices = pair.contains(index) ? pair : [index]
            } else {
                indices = [index]
            }
        }
        return indices.map { entries[$0].message.id }
    }

    /// The picked messages moved to another thread in one go: the server moves them all or none,
    /// and keeps one row for the batch where the first one was. The thread stops selecting once
    /// they've gone; on a refusal it keeps the selection, so you can change it.
    /// `animation`: the batch fades where it is, then the thread closes up over it and the bar
    /// goes back to the field in one motion, so nothing slides through words still fading.
    func moveSelected(to threadID: String, animation: Animation? = nil) async throws -> MoveResult {
        let ids = entries.map(\.message.id).filter(selected.contains)
        movingSelected = true
        defer { movingSelected = false }
        let result = try await client.moveMessages(threadID: self.threadID, messageIDs: ids, to: threadID)
        // A refresh already on its way brings the thread from before the move: it waits for the next.
        edits += 1
        if animation != nil {
            let gone = Set(result.moved.map(\.id))
            withAnimation(Theme.content) { faded.formUnion(gone) }
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(animation) {
                apply(result)
                endSelecting()
            }
            faded.subtract(gone)
        } else {
            apply(result)
            endSelecting()
        }
        return result
    }

    /// The "Moved to" rows whose Undo is on its way to the server.
    @ObservationIgnored private var undoing: Set<String> = []

    /// A follow-up on a message at a natural moment; its row shows under the message.
    func followUp(messageID: String, moment: FollowUpMoment) async throws {
        let booked = try await client.followUp(threadID: threadID, messageID: messageID, moment: moment)
        if let index = entries.firstIndex(where: { $0.message.id == messageID }) { entries[index].message.followUp = booked }
        edits += 1
        remember()
    }

    /// The follow-up let go at once; put back if the server didn't take it.
    func cancelFollowUp(messageID: String) {
        guard let index = entries.firstIndex(where: { $0.message.id == messageID }) else { return }
        let before = entries[index].message.followUp
        entries[index].message.followUp = nil
        edits += 1
        Task {
            do {
                try await client.cancelFollowUp(threadID: threadID, messageID: messageID)
                edits += 1
                remember()
            } catch {
                if let index = entries.firstIndex(where: { $0.message.id == messageID }) { entries[index].message.followUp = before }
            }
        }
    }

    /// Follow-up answers on a page from the server: handed to every open thread, this one too.
    private func answered(_ messages: [Message]) {
        let answers = messages.filter { $0.followUpOf != nil }
        guard !answers.isEmpty else { return }
        if let onFollowUpAnswers { onFollowUpAnswers(answers) } else { followUpsRan(answers) }
    }

    /// A follow-up that has run lets go of its row: the server clears it on the message, but tells
    /// only of the answer, so a message the thread holds from before kept "Follow-up today,
    /// 8 AM" and its Cancel. One booked again since, for later than the answer, stays.
    func followUpsRan(_ answers: [Message]) {
        var changed = false
        for answer in answers {
            guard let id = answer.followUpOf,
                  let index = entries.firstIndex(where: { $0.message.id == id }),
                  let followUp = entries[index].message.followUp,
                  followUp.at <= answer.at.addingTimeInterval(60) else { continue }
            entries[index].message.followUp = nil
            changed = true
        }
        if changed { remember() }
    }

    /// The stream ended without done or error. Whether the server has the message
    /// depends on `accepted`; before it, nothing is working there.
    private func finishIfOpen(_ replyID: String, accepted: Bool) {
        guard entries.first(where: { $0.id == replyID })?.turn?.isActive == true else { return }
        dropped(replyID, accepted: accepted, error: nil)
    }

    /// Before `accepted`, nothing reached the server. After it, the contract says the
    /// reply still completes and is stored, so look for it.
    private func dropped(_ replyID: String, accepted: Bool, error: Error?) {
        guard replyID == activeReplyID else { return }
        if let error { onReach?(error) }
        // The server couldn't be reached, so it never got it: into the outbox, sent again when
        // the server is back, instead of a failure to retry by hand.
        let sentID = "local-" + replyID.dropFirst("pending-".count)
        // A memo stays in the thread with Retry: the outbox keeps text, and would lose its audio.
        // Nothing reached the server: either it couldn't be reached, or the stream was closed from
        // here, out of background time, with no error at all. Both go to the outbox and are sent
        // again, instead of a failed row that only lives in memory and dies with the app. One the server
        // closed with nothing in it does fail: it couldn't take the message, and sent again at once, the
        // message came straight back, over and over.
        if !accepted, error.map({ Reach.down(for: $0) != nil }) ?? hungUp, let onUnsent,
           let request = entries.first(where: { $0.id == sentID })?.request, request.memo == nil {
            let spoken = spokenReplies.remove(replyID) != nil
            // Tried again after the server had it: it shows in the outbox now, and nowhere else.
            let had = entries.first { $0.id == sentID && $0.message.isStored }?.message
            entries.removeAll { $0.id == sentID || $0.id == replyID }
            onUnsent(request, spoken)
            if let had {
                if let at = keptStopped.firstIndex(where: { $0.reply.id == replyID }) {
                    keptStopped[at].waiting = had
                    offline?.save(stopped: keptStopped, for: threadID)
                }
                remember()
            }
            keepFailed()
            finish(replyID)
            return
        }
        if !accepted {
            let reason = error.map { Reach.why($0, command: macCommand()) } ?? "The connection closed."
            update(replyID) { $0.turn?.phase = .failed(message: "Didn't send. \(reason)", retryable: true) }
            if case .server(400..<500, _)? = error as? BrainError { unkept.insert(String(replyID.dropFirst("pending-".count))) }
            keepFailed()
            // One the server had before this try is kept as those are.
            keepStopped()
            finish(replyID)
            return
        }
        update(replyID) { $0.turn?.phase = .failed(message: Self.lookingForReply, retryable: true) }
        remember()
        finish(replyID)
        recover(replyID, whileWaiting: Self.noReplyYet)
    }

    /// Polls with backoff until the reply shows up, then reloads. For a message the server may not have,
    /// that's any reply newer than the send.
    private func recover(_ replyID: String, whileWaiting giveUpMessage: String?) {
        let since = (entries.first { $0.id == replyID }?.message.at ?? .now).addingTimeInterval(-2)
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            for delay in [3.0, 6, 12, 24, 48] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                guard let page = try? await self.client.messages(threadID: self.threadID, before: nil, limit: 20) else { continue }
                let sentID = "local-" + replyID.dropFirst("pending-".count)
                let sent = self.entries.first { $0.id == sentID }?.message.id
                let answered = if let sent, page.messages.contains(where: { $0.id == sent }) {
                    Self.isAnswered(sent, on: page.messages)
                } else {
                    page.messages.contains { $0.role == .agent && !$0.saidByItself && $0.at >= since }
                }
                if answered {
                    await self.reload(readable: self.isOnScreen)
                    return
                }
            }
            guard !Task.isCancelled, let giveUpMessage else { return }
            self?.update(replyID) { $0.turn?.phase = .failed(message: giveUpMessage, retryable: true) }
        }
    }

    /// Every terminal path for the current reply ends here.
    private func finish(_ replyID: String) {
        guard replyID == activeReplyID else { return }
        let entry = entries.first { $0.id == replyID }
        switch entry?.turn?.phase {
        case .done: endLiveTurn(reply: PlainReply.from(entry?.message.markdown ?? ""), failed: false, messageID: entry?.message.id)
        case .failed(let message, _): endLiveTurn(reply: message, failed: true)
        default: endLiveTurn(reply: "Stopped.", failed: true)
        }
        finishedWithTodoCard = entry?.message.cards?.contains {
            switch $0 {
            case .reminder, .reminderUpdate: true
            default: false
            }
        } ?? false
        if case .done = entry?.turn?.phase { finishedWithReply = true } else { finishedWithReply = false }
        onTurnFinished?()
        if !hungUp { startWaiting() }
        if reloadAfterTurn {
            reloadAfterTurn = false
            looksAfterTurn = false
            Task { await reload(readable: isOnScreen) }
        } else if looksAfterTurn {
            looksAfterTurn = false
            Task { if loaded { await refreshLatest(readable: isOnScreen) } else { await reload(readable: isOnScreen) } }
        }
    }

    /// The next memo that waited for a reply, unless something else went first, then the next Try
    /// again. One whose row has gone starts nothing.
    func startWaiting() {
        if !isResponding, !waitingMemos.isEmpty { start(waitingMemos.removeFirst().request) }
        while !isResponding, !waitingRetries.isEmpty { retry(replyID: waitingRetries.removeFirst()) }
    }

    private func beginLiveTurn(_ question: String, clientID: String) {
        endLiveTurn(reply: "Stopped.", failed: true)
        let turn = TurnLiveActivity(question: question.isEmpty ? "A photo" : question, threadID: threadID,
                                    clientID: clientID, client: client)
        liveTurn = turn
        let time = ReplyTime()
        backgroundTime = time
        time.begin { [weak self] time in
            // A reply that finished and is still telling the island and the badge: its own time
            // ends now, and there's nothing to let go.
            guard let self, self.liveTurn === turn else { return time.end() }
            // Out of time before the answer: let the island go rather than leave a
            // frozen island there; the server pushes the reply as a notification.
            Task { @MainActor in
                await turn.letGo("Still working. The answer lands in the app.")
                // And hang up: an open stream told the server the app was watching, so it
                // dismissed the island at once and skipped the notification.
                if self.liveTurn === turn { self.hangUp() }
                time.end()
            }
        }
    }

    /// The last turn here ran out of background time: what waits goes when you're back in the app.
    /// Sent at once, from the background, each ran out too and went again, over and over.
    private(set) var hungUp = false

    /// Back in the app, or sending with time of its own: what waits may go.
    func resume() { hungUp = false }

    /// Out of background time mid-reply: the stream closes, the server pushes the answer, and
    /// the thread looks for it when you're back. The island was let go already, so the
    /// failure here doesn't end it over the server's own updates.
    func hangUp() {
        guard let replyID = activeReplyID, isResponding else { return }
        hungUp = true
        streamTask?.cancel()
        streamTask = nil
        liveTurn = nil
        let accepted = entries.first { $0.id == replyID }?.turn?.phase != .sending
        dropped(replyID, accepted: accepted, error: nil)
    }

    private func endLiveTurn(reply: String, failed: Bool, messageID: String? = nil) {
        let time = backgroundTime
        backgroundTime = nil
        guard let turn = liveTurn else {
            time?.end()
            return
        }
        liveTurn = nil
        let away = UIApplication.shared.applicationState != .active
        Task {
            await turn.finish(reply: reply.isEmpty ? "Done." : reply, failed: failed, lingering: away)
            // Landed while you were away: unread, and on the icon. The server counted it
            // seen, since the app was still connected.
            if away, !failed, let count = try? await client.markUnseen(threadID: threadID, message: messageID) {
                await AppBadge.set(count)
            }
            // Only now: the answer reaches the island before the app is suspended, unless its
            // time ran out first and its own expiry ended it.
            time?.end()
        }
    }

    private func update(_ replyID: String, _ change: (inout ChatEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == replyID }) else { return }
        let before = entries[index].turn?.phase
        change(&entries[index])
        let phase = entries[index].turn?.phase
        if phase != before, case .failed(let reason, _)? = phase {
            failure = Failure(reason: reason, count: (failure?.count ?? 0) + 1)
        }
    }
}

/// One reply's background time, its identifier kept with it for its own expiry to end: read
/// from the conversation, a reply already ending had taken it out of reach,
/// so nothing ended it and iOS ended the app for holding time it had run out of.
@MainActor
private final class ReplyTime {
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin(expired: @escaping @MainActor @Sendable (ReplyTime) -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: "Agent reply") { [self] in expired(self) }
    }

    /// Once: an expiry and the reply's own ending may both get here.
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
